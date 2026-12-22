-- Transfer Elo, store the replay and consume the daily attempt in one transaction.
-- The Edge Function supplies a server-simulated result. Its caller is service_role only.
CREATE FUNCTION public.pvp_settle_match(p_id uuid, p_device uuid, p_opponent uuid, p_tenant text,
    p_winner uuid, p_seed bigint, p_log jsonb, p_k integer, p_date date, p_limit integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE
    previous public.pvp_matches%ROWTYPE;
    participants integer;
    daily_used integer;
    my_rating integer;
    opp_rating integer;
    nominal integer;
    delta integer;
    my_after integer;
    opp_after integer;
    score numeric;
    settlement jsonb;
BEGIN
    IF p_device = p_opponent OR p_id IS NULL OR p_seed IS NULL OR p_k IS NULL OR p_k <= 0
        OR (p_winner IS NOT NULL AND p_winner NOT IN (p_device, p_opponent))
        OR jsonb_typeof(p_log) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'invalid_match';
    END IF;

    -- Lock the accounts before ratings, keeping deletion/tenant changes out of the transaction.
    PERFORM 1 FROM public.users WHERE device_id IN (p_device, p_opponent)
        AND tenant_id = p_tenant AND status <> 'banned' ORDER BY device_id FOR SHARE;
    GET DIAGNOSTICS participants = ROW_COUNT;
    IF participants <> 2 THEN RAISE EXCEPTION 'opponent_unavailable'; END IF;

    -- Registration normally creates both ratings. Handle legacy records with a missing row as well.
    INSERT INTO public.pvp_ratings(device_id, tenant_id)
        SELECT device_id, p_tenant FROM public.users WHERE device_id IN (p_device, p_opponent)
        ORDER BY device_id ON CONFLICT (device_id) DO NOTHING;
    -- The manual settlement takes the same ordered row locks. Compute Elo only after locking both
    -- rows so simultaneous matches cannot transfer points the losing account no longer has.
    PERFORM 1 FROM public.pvp_ratings WHERE device_id IN (p_device, p_opponent) ORDER BY device_id FOR UPDATE;

    SELECT * INTO previous FROM public.pvp_matches WHERE id = p_id;
    IF FOUND THEN
        IF previous.challenger <> p_device OR previous.defender <> p_opponent OR previous.tenant_id <> p_tenant
            OR previous.winner IS DISTINCT FROM p_winner OR previous.seed <> p_seed
            OR (previous.log_json - 'settlement') IS DISTINCT FROM p_log OR previous.log_json->'settlement' IS NULL THEN
            RAISE EXCEPTION 'match_conflict';
        END IF;
        RETURN previous.log_json->'settlement';
    END IF;

    daily_used := public.pvp_claim_daily(p_device, p_date, p_limit);
    IF daily_used IS NULL THEN RAISE EXCEPTION 'daily_limit'; END IF;
    SELECT rating INTO STRICT my_rating FROM public.pvp_ratings WHERE device_id = p_device;
    SELECT rating INTO STRICT opp_rating FROM public.pvp_ratings WHERE device_id = p_opponent;
    score := CASE WHEN p_winner = p_device THEN 1 WHEN p_winner IS NULL THEN 0.5 ELSE 0 END;
    -- Preserve the automatic engine's Math.round semantics, including negative half-ties.
    nominal := floor(p_k * (score - 1.0 / (1.0 + power(10.0, (opp_rating - my_rating) / 400.0))) + 0.5)::integer;
    delta := CASE WHEN nominal >= 0 THEN least(nominal, opp_rating) ELSE -least(-nominal, my_rating) END;

    my_after := public.pvp_apply_rating(p_device, p_tenant, delta,
        CASE WHEN score = 1 THEN 1 ELSE 0 END, CASE WHEN score = 0 THEN 1 ELSE 0 END);
    opp_after := public.pvp_apply_rating(p_opponent, p_tenant, -delta,
        CASE WHEN score = 0 THEN 1 ELSE 0 END, CASE WHEN score = 1 THEN 1 ELSE 0 END);
    UPDATE public.pvp_teams SET rating = my_after WHERE device_id = p_device;
    UPDATE public.pvp_teams SET rating = opp_after WHERE device_id = p_opponent;

    settlement := jsonb_build_object('ratingDelta', delta, 'newRating', my_after,
        'myRatingBefore', my_rating, 'opponentRatingBefore', opp_rating, 'dailyUsed', daily_used);
    INSERT INTO public.pvp_matches(id, tenant_id, challenger, defender, seed, winner, challenger_delta, defender_delta, log_json)
        VALUES (p_id, p_tenant, p_device, p_opponent, p_seed, p_winner, delta, -delta,
            p_log || jsonb_build_object('settlement', settlement));
    RETURN settlement;
END $$;

-- Registration must use the same rating-row lock before updating the team cache. Otherwise a
-- concurrent registration can write its stale rating back after a successful settlement.
CREATE FUNCTION public.pvp_store_team(p_device uuid, p_tenant text, p_team jsonb, p_power integer)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE current_rating integer;
BEGIN
    PERFORM 1 FROM public.users WHERE device_id = p_device AND tenant_id = p_tenant AND status <> 'banned' FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_authorized'; END IF;
    INSERT INTO public.pvp_ratings(device_id, tenant_id) VALUES (p_device, p_tenant)
        ON CONFLICT (device_id) DO NOTHING;
    SELECT rating INTO STRICT current_rating FROM public.pvp_ratings WHERE device_id = p_device FOR UPDATE;
    INSERT INTO public.pvp_teams(device_id, tenant_id, team_json, power, rating)
        VALUES (p_device, p_tenant, p_team, p_power, current_rating)
        ON CONFLICT (device_id) DO UPDATE SET tenant_id = EXCLUDED.tenant_id, team_json = EXCLUDED.team_json,
            power = EXCLUDED.power, rating = EXCLUDED.rating, updated_at = now();
    RETURN current_rating;
END $$;

REVOKE ALL ON FUNCTION public.pvp_settle_match(uuid, uuid, uuid, text, uuid, bigint, jsonb, integer, date, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.pvp_store_team(uuid, text, jsonb, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pvp_settle_match(uuid, uuid, uuid, text, uuid, bigint, jsonb, integer, date, integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.pvp_store_team(uuid, text, jsonb, integer) TO service_role;
