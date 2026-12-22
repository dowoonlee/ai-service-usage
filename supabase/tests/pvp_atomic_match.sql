-- The automatic settlement must either commit the entire match or leave every counter unchanged.
DO $$ BEGIN
    ASSERT NOT has_function_privilege('anon', 'public.pvp_settle_match(uuid,uuid,uuid,text,uuid,bigint,jsonb,integer,date,integer)', 'EXECUTE');
    ASSERT NOT has_function_privilege('authenticated', 'public.pvp_store_team(uuid,text,jsonb,integer)', 'EXECUTE');
END $$;
INSERT INTO public.users(device_id, tenant_id) VALUES
    ('00000000-0000-0000-0000-0000000000b1', 'public'),
    ('00000000-0000-0000-0000-0000000000b2', 'public');

-- Fail at the last write, after both ratings, their caches and the daily count have been changed.
CREATE FUNCTION public.test_pvp_log_failure() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.seed = -1 THEN RAISE EXCEPTION 'test_log_failure'; END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER test_pvp_log_failure BEFORE INSERT ON public.pvp_matches
    FOR EACH ROW EXECUTE FUNCTION public.test_pvp_log_failure();

SET ROLE service_role;
DO $$
DECLARE me uuid := '00000000-0000-0000-0000-0000000000b1';
    foe uuid := '00000000-0000-0000-0000-0000000000b2';
    match_id uuid := gen_random_uuid();
    result jsonb;
    test_date date := '2026-12-22';
    replay jsonb := '{"events":[],"teamA":[],"teamB":[],"maxHpA":[],"maxHpB":[]}'::jsonb;
BEGIN
    ASSERT public.pvp_store_team(me, 'public', '[]', 1) = 1000;
    ASSERT public.pvp_store_team(foe, 'public', '[]', 1) = 1000;
    result := public.pvp_settle_match(match_id, me, foe, 'public', me, 123, replay, 24, test_date, 10);
    ASSERT (result->>'ratingDelta')::integer = 12 AND (result->>'newRating')::integer = 1012 AND (result->>'dailyUsed')::integer = 1;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = me) = 1012;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = foe) = 988;
    ASSERT (SELECT wins FROM public.pvp_ratings WHERE device_id = me) = 1;
    ASSERT (SELECT losses FROM public.pvp_ratings WHERE device_id = foe) = 1;
    ASSERT (SELECT rating FROM public.pvp_teams WHERE device_id = me) = 1012;
    ASSERT (SELECT rating FROM public.pvp_teams WHERE device_id = foe) = 988;
    ASSERT (SELECT log_json - 'settlement' FROM public.pvp_matches WHERE id = match_id) = replay;
    ASSERT (SELECT challenger_delta + defender_delta FROM public.pvp_matches WHERE id = match_id) = 0;
    ASSERT public.pvp_settle_match(match_id, me, foe, 'public', me, 123, replay, 24, test_date, 10) = result;
    ASSERT (SELECT count FROM public.pvp_daily_counts WHERE device_id = me AND kst_date = test_date) = 1;
    ASSERT (SELECT wins FROM public.pvp_ratings WHERE device_id = me) = 1;
    -- Re-registration preserves the current rating (including the team cache).
    ASSERT public.pvp_store_team(me, 'public', '[]', 2) = 1012;
    ASSERT (SELECT rating FROM public.pvp_teams WHERE device_id = me) = 1012;

    BEGIN
        PERFORM public.pvp_settle_match(gen_random_uuid(), me, foe, 'public', foe, -1, replay, 24, test_date, 10);
        RAISE EXCEPTION 'missing log failure';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'test_log_failure'; END;
    ASSERT (SELECT count FROM public.pvp_daily_counts WHERE device_id = me AND kst_date = test_date) = 1;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = me) = 1012;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = foe) = 988;
    ASSERT (SELECT wins + losses FROM public.pvp_ratings WHERE device_id = me) = 1;
    ASSERT (SELECT wins + losses FROM public.pvp_ratings WHERE device_id = foe) = 1;
    ASSERT (SELECT rating FROM public.pvp_teams WHERE device_id = me) = 1012;
    ASSERT (SELECT rating FROM public.pvp_teams WHERE device_id = foe) = 988;
    ASSERT (SELECT count(*) FROM public.pvp_matches WHERE challenger = me) = 1;

    BEGIN
        PERFORM public.pvp_settle_match(gen_random_uuid(), me, foe, 'public', me, 124, replay, 24, test_date, 1);
        RAISE EXCEPTION 'missing daily limit';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'daily_limit'; END;
    -- Both modes share exactly the same daily counter.
    BEGIN
        PERFORM public.manual_arena_start_ranked(gen_random_uuid(), me, 'public', gen_random_uuid(), 'fp', '{}', '{}', foe, 24, test_date, 1);
        RAISE EXCEPTION 'missing manual daily limit';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'daily_limit'; END;
    ASSERT (SELECT count(*) FROM public.pvp_matches WHERE challenger = me) = 1;

    result := public.pvp_settle_match(gen_random_uuid(), me, foe, 'public', foe, 125, replay, 24, test_date, 10);
    ASSERT (result->>'ratingDelta')::integer = -13 AND (result->>'dailyUsed')::integer = 2;
    result := public.pvp_settle_match(gen_random_uuid(), me, foe, 'public', NULL, 126, replay, 24, test_date, 10);
    ASSERT (result->>'ratingDelta')::integer = 0 AND (result->>'dailyUsed')::integer = 3;
    ASSERT (SELECT sum(rating) FROM public.pvp_ratings WHERE device_id IN (me, foe)) = 2000;
    ASSERT (SELECT wins + losses FROM public.pvp_ratings WHERE device_id = me) = 2;
END $$;
RESET ROLE;
DROP TRIGGER test_pvp_log_failure ON public.pvp_matches;
DROP FUNCTION public.test_pvp_log_failure();
\echo 'atomic automatic match tests passed'
