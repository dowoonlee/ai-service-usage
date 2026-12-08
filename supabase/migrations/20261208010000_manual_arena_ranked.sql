-- 수동 랭크전 — 수동 서버 대전(manual_arena_sessions)에 Elo 를 건다 (사용자 결정 2026-12-08).
--
--   * 일일 판수는 자동 랭크전과 **합산**: 시작할 때 pvp_claim_daily 로 같은 pvp_daily_counts 를 선점.
--   * 레이팅은 자동 랭크전과 **동일한 제로섬**: 도전자가 얻은 만큼 방어자(고스트 소유자)가 잃는다.
--   * 정산 시점은 경기 종료(승·패·무·항복) 또는 만료. 만료·방치는 패배.
--
-- 기존 비랭크 수동 도전(manual_arena_start)은 그대로 동작한다. 랭크전은 새 RPC
-- manual_arena_start_ranked 로만 시작하므로, 함수 배포 전에 마이그레이션이 먼저 들어가도 안전하다.
--
-- ⚠ safeupdate: 모든 UPDATE 에 WHERE 필수(없으면 SQLSTATE 21000 으로 함수 전체 롤백).

ALTER TABLE public.manual_arena_sessions
    ADD COLUMN ranked boolean NOT NULL DEFAULT false,
    ADD COLUMN opponent_device uuid,             -- 고스트 소유자. FK 없음(pvp_matches 선례 — 탈퇴해도 기록 보존)
    ADD COLUMN rating_k integer,                 -- 시작 시점의 K(pvp_policy.ts RATING_K). 만료 정산이 SQL 단독으로 돌 수 있게 행에 동결
    ADD COLUMN rated_at timestamptz,             -- NULL = 아직 정산 전. 정산은 세션당 정확히 1회
    ADD COLUMN rating_delta integer,             -- 도전자 실제 변동(방어자는 -delta)
    ADD COLUMN rating_before integer,
    ADD COLUMN rating_after integer,
    ADD COLUMN opponent_rating_before integer,
    ADD CONSTRAINT manual_arena_ranked_shape CHECK (NOT ranked OR (opponent_device IS NOT NULL AND rating_k > 0));
-- 만료 정산 대상 조회용(계정별 미정산 랭크 세션).
CREATE INDEX manual_arena_unrated ON public.manual_arena_sessions(device_id) WHERE ranked AND rated_at IS NULL;

-- 세션 하나를 정산한다. p_score: 도전자 기준 1(승) / 0.5(무) / 0(패).
-- 멱등 — 이미 정산됐으면 아무것도 하지 않고 기존 delta 를 돌려준다.
CREATE FUNCTION public.manual_arena_rate(p_id uuid, p_score numeric)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE s public.manual_arena_sessions%ROWTYPE;
    my_rating integer; opp_rating integer; nominal integer; delta integer; my_after integer; opp_after integer;
    opponent_exists boolean; winner uuid;
BEGIN
    SELECT * INTO s FROM public.manual_arena_sessions WHERE id = p_id FOR UPDATE;
    IF NOT FOUND OR NOT s.ranked THEN RETURN NULL; END IF;
    IF s.rated_at IS NOT NULL THEN RETURN s.rating_delta; END IF;

    -- 양쪽 레이팅 행을 device_id 순서로 잠근다(서로를 동시에 정산하는 두 세션의 교착 방지).
    PERFORM 1 FROM public.pvp_ratings WHERE device_id IN (s.device_id, s.opponent_device) ORDER BY device_id FOR UPDATE;
    SELECT rating INTO my_rating FROM public.pvp_ratings WHERE device_id = s.device_id;
    SELECT rating INTO opp_rating FROM public.pvp_ratings WHERE device_id = s.opponent_device;
    my_rating := coalesce(my_rating, 1000); opp_rating := coalesce(opp_rating, 1000);

    nominal := round(s.rating_k * (p_score - 1.0 / (1.0 + power(10.0, (opp_rating - my_rating) / 400.0))))::integer;
    -- 제로섬: 실제 이동량은 패자가 0 바닥까지 내놓을 수 있는 만큼(pvp-challenge 와 동일 규칙).
    delta := CASE WHEN nominal >= 0 THEN least(nominal, opp_rating) ELSE -least(-nominal, my_rating) END;

    -- 방어자가 탈퇴했으면 pvp_ratings FK 때문에 upsert 가 실패한다 — 그 경우 도전자만 반영.
    opponent_exists := EXISTS (SELECT 1 FROM public.users WHERE device_id = s.opponent_device);
    my_after := public.pvp_apply_rating(s.device_id, s.tenant_id, delta,
        CASE WHEN p_score = 1 THEN 1 ELSE 0 END, CASE WHEN p_score = 0 THEN 1 ELSE 0 END);
    UPDATE public.pvp_teams SET rating = my_after WHERE device_id = s.device_id;
    IF opponent_exists THEN
        opp_after := public.pvp_apply_rating(s.opponent_device, s.tenant_id, -delta,
            CASE WHEN p_score = 0 THEN 1 ELSE 0 END, CASE WHEN p_score = 1 THEN 1 ELSE 0 END);
        UPDATE public.pvp_teams SET rating = opp_after WHERE device_id = s.opponent_device;
    END IF;

    -- 전적(pvp-history)에 남긴다. 수동전 로그는 자동전 재생 포맷과 달라 events 는 비우고 manual 표시만 한다.
    -- seed 는 u64 라 BIGINT 에 안 들어가므로 0 — 원본은 세션 state_json 에 있다.
    winner := CASE WHEN p_score = 1 THEN s.device_id WHEN p_score = 0 THEN s.opponent_device ELSE NULL END;
    INSERT INTO public.pvp_matches(tenant_id, challenger, defender, seed, winner, challenger_delta, defender_delta, log_json)
        VALUES (s.tenant_id, s.device_id, s.opponent_device, 0, winner, delta, -delta,
            jsonb_build_object('manual', true, 'battleId', s.id, 'events', '[]'::jsonb,
                'teamA', coalesce((SELECT jsonb_agg(f->'pet') FROM jsonb_array_elements(s.state_json#>'{teams,0,fighters}') f), '[]'::jsonb),
                'teamB', coalesce((SELECT jsonb_agg(f->'pet') FROM jsonb_array_elements(s.state_json#>'{teams,1,fighters}') f), '[]'::jsonb)));

    UPDATE public.manual_arena_sessions SET rated_at = now(), rating_delta = delta, rating_before = my_rating,
        rating_after = my_after, opponent_rating_before = opp_rating WHERE id = p_id;
    RETURN delta;
END $$;

-- 만료됐거나 버려진 랭크 세션을 패배로 정산한다. 방치로 패배를 피하지 못하게, 이 계정의
-- 수동전·랭크전 요청이 들어올 때마다 호출된다(대상이 없으면 인덱스 조회 한 번으로 끝).
CREATE FUNCTION public.manual_arena_settle_expired(p_device uuid)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE sid uuid; settled integer := 0;
BEGIN
    FOR sid IN SELECT id FROM public.manual_arena_sessions
        WHERE device_id = p_device AND ranked AND rated_at IS NULL
            AND (status = 'expired' OR (status = 'active' AND expires_at <= now()))
        ORDER BY created_at LOOP
        UPDATE public.manual_arena_sessions SET status = 'expired' WHERE id = sid AND status = 'active';
        PERFORM public.manual_arena_rate(sid, 0);
        settled := settled + 1;
    END LOOP;
    RETURN settled;
END $$;

-- 비랭크 시작: 하루 10회 집계에서 랭크 세션을 뺀다(랭크는 pvp_daily_counts 가 따로 센다).
-- 만료 처리 전에 미정산 랭크 세션을 먼저 패배 정산한다.
CREATE OR REPLACE FUNCTION public.manual_arena_start(p_id uuid, p_device uuid, p_tenant text,
    p_request uuid, p_fingerprint text, p_state jsonb, p_eligible text[])
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE prior public.manual_arena_sessions%ROWTYPE; active_session uuid;
BEGIN
    PERFORM 1 FROM public.users WHERE device_id = p_device AND tenant_id = p_tenant AND status <> 'banned' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_authorized'; END IF;
    SELECT * INTO prior FROM public.manual_arena_sessions WHERE device_id = p_device AND start_request_id = p_request;
    IF FOUND THEN
        IF prior.start_fingerprint <> p_fingerprint THEN RAISE EXCEPTION 'request_conflict'; END IF;
        RETURN to_jsonb(prior);
    END IF;
    UPDATE public.manual_arena_sessions SET status = 'expired' WHERE device_id = p_device AND status = 'active'
        AND (expires_at <= now() OR tenant_id <> p_tenant);
    PERFORM public.manual_arena_settle_expired(p_device);
    SELECT id INTO active_session FROM public.manual_arena_sessions WHERE device_id = p_device AND status = 'active';
    IF FOUND THEN RAISE EXCEPTION 'active_battle'; END IF;
    IF (SELECT count(*) FROM public.manual_arena_sessions WHERE device_id = p_device AND NOT ranked
        AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul')) >= 10 THEN
        RAISE EXCEPTION 'daily_limit';
    END IF;
    INSERT INTO public.manual_arena_sessions(id, device_id, tenant_id, start_request_id, start_fingerprint, state_json, eligible_kinds)
        VALUES (p_id, p_device, p_tenant, p_request, p_fingerprint, p_state, p_eligible)
        RETURNING * INTO prior;
    RETURN to_jsonb(prior);
END $$;

-- 랭크 시작: 일일 판수를 같은 트랜잭션에서 선점한다. 뒤에서 실패하면 선점도 함께 롤백되므로
-- 판수만 소모되고 경기가 안 열리는 일이 없다. 수명은 2시간(비랭크 24시간) — 지는 경기를
-- 방치해 패배 반영을 미루는 창을 줄인다.
CREATE FUNCTION public.manual_arena_start_ranked(p_id uuid, p_device uuid, p_tenant text,
    p_request uuid, p_fingerprint text, p_state jsonb, p_eligible text[],
    p_opponent uuid, p_k integer, p_date date, p_limit integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE prior public.manual_arena_sessions%ROWTYPE; active_session uuid;
BEGIN
    PERFORM 1 FROM public.users WHERE device_id = p_device AND tenant_id = p_tenant AND status <> 'banned' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'not_authorized'; END IF;
    SELECT * INTO prior FROM public.manual_arena_sessions WHERE device_id = p_device AND start_request_id = p_request;
    IF FOUND THEN
        IF prior.start_fingerprint <> p_fingerprint THEN RAISE EXCEPTION 'request_conflict'; END IF;
        RETURN to_jsonb(prior);
    END IF;
    IF p_opponent IS NULL OR p_opponent = p_device OR p_k IS NULL OR p_k <= 0 THEN RAISE EXCEPTION 'invalid_ranked_start'; END IF;
    UPDATE public.manual_arena_sessions SET status = 'expired' WHERE device_id = p_device AND status = 'active'
        AND (expires_at <= now() OR tenant_id <> p_tenant);
    PERFORM public.manual_arena_settle_expired(p_device);
    SELECT id INTO active_session FROM public.manual_arena_sessions WHERE device_id = p_device AND status = 'active';
    IF FOUND THEN RAISE EXCEPTION 'active_battle'; END IF;
    IF public.pvp_claim_daily(p_device, p_date, p_limit) IS NULL THEN RAISE EXCEPTION 'daily_limit'; END IF;
    INSERT INTO public.manual_arena_sessions(id, device_id, tenant_id, start_request_id, start_fingerprint, state_json,
            eligible_kinds, ranked, opponent_device, rating_k, expires_at)
        VALUES (p_id, p_device, p_tenant, p_request, p_fingerprint, p_state, p_eligible, true, p_opponent, p_k,
            now() + interval '2 hours')
        RETURNING * INTO prior;
    RETURN to_jsonb(prior);
END $$;

-- 명령 반영: 본문은 20261025073446 과 같고, 경기가 끝난 랭크 세션을 같은 트랜잭션에서 정산한다.
CREATE OR REPLACE FUNCTION public.manual_arena_commit(p_id uuid, p_device uuid, p_tenant text,
    p_request uuid, p_fingerprint text, p_revision integer, p_state jsonb, p_response jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE session public.manual_arena_sessions%ROWTYPE; cached public.manual_arena_requests%ROWTYPE;
    fighter jsonb; pet_kind text; chosen_branch text; finished boolean;
BEGIN
    SELECT * INTO session FROM public.manual_arena_sessions WHERE id = p_id AND device_id = p_device AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'battle_not_found'; END IF;
    SELECT * INTO cached FROM public.manual_arena_requests WHERE battle_id = p_id AND request_id = p_request;
    IF FOUND THEN
        IF cached.fingerprint <> p_fingerprint THEN RAISE EXCEPTION 'request_conflict'; END IF;
        RETURN cached.response;
    END IF;
    IF session.status <> 'active' OR session.expires_at <= now() THEN RAISE EXCEPTION 'battle_closed'; END IF;
    IF session.revision <> p_revision THEN RAISE EXCEPTION 'revision_conflict'; END IF;
    IF (p_state->>'revision')::integer <> p_revision + 1 OR p_state->>'id' <> p_id::text
        OR (p_state->>'rulesVersion')::integer <> 1 THEN RAISE EXCEPTION 'invalid_state'; END IF;
    finished := p_state->'outcome' IS NOT NULL AND p_state->'outcome' <> 'null'::jsonb;
    UPDATE public.manual_arena_sessions SET state_json = p_state, revision = p_revision + 1,
        status = CASE WHEN finished THEN 'finished' ELSE 'active' END
        WHERE id = p_id;
    IF p_state#>>'{outcome,winner}' = '0' AND p_state#>>'{outcome,reason}' = 'knockout' THEN
        FOR fighter IN SELECT value FROM jsonb_array_elements(p_state#>'{teams,0,fighters}') LOOP
            pet_kind := fighter#>>'{pet,kind}';
            IF pet_kind = ANY(session.eligible_kinds) AND (fighter#>>'{pet,variant}')::integer = 4
                AND (fighter->>'participated')::boolean THEN
                chosen_branch := CASE WHEN (fighter->>'ultimateUsed')::boolean THEN fighter->>'branch' ELSE NULL END;
                INSERT INTO public.manual_mastery_awards(battle_id, device_id, kind, branch)
                    VALUES(p_id, p_device, pet_kind, chosen_branch) ON CONFLICT DO NOTHING;
                IF FOUND THEN
                    INSERT INTO public.manual_pet_mastery(device_id, kind, wins, original_wins, alternate_wins)
                        VALUES(p_device, pet_kind, 1, CASE WHEN chosen_branch = 'original' THEN 1 ELSE 0 END,
                            CASE WHEN chosen_branch = 'alternate' THEN 1 ELSE 0 END)
                        ON CONFLICT(device_id, kind) DO UPDATE SET wins = public.manual_pet_mastery.wins + 1,
                            original_wins = public.manual_pet_mastery.original_wins + EXCLUDED.original_wins,
                            alternate_wins = public.manual_pet_mastery.alternate_wins + EXCLUDED.alternate_wins, updated_at = now();
                END IF;
            END IF;
        END LOOP;
    END IF;
    -- 랭크 정산: 승 1 / 무(턴 제한·동시 기절) 0.5 / 패·항복 0.
    IF finished AND session.ranked THEN
        PERFORM public.manual_arena_rate(p_id, CASE
            WHEN p_state#>>'{outcome,winner}' = '0' THEN 1
            WHEN p_state#>>'{outcome,winner}' = '1' THEN 0
            ELSE 0.5 END);
    END IF;
    INSERT INTO public.manual_arena_requests(battle_id, request_id, fingerprint, response)
        VALUES(p_id, p_request, p_fingerprint, p_response);
    RETURN p_response;
END $$;

REVOKE ALL ON FUNCTION public.manual_arena_rate(uuid, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.manual_arena_settle_expired(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.manual_arena_start_ranked(uuid, uuid, text, uuid, text, jsonb, text[], uuid, integer, date, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.manual_arena_start(uuid, uuid, text, uuid, text, jsonb, text[]) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.manual_arena_commit(uuid, uuid, text, uuid, text, integer, jsonb, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.manual_arena_rate(uuid, numeric) TO service_role;
GRANT EXECUTE ON FUNCTION public.manual_arena_settle_expired(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.manual_arena_start_ranked(uuid, uuid, text, uuid, text, jsonb, text[], uuid, integer, date, integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.manual_arena_start(uuid, uuid, text, uuid, text, jsonb, text[]) TO service_role;
GRANT EXECUTE ON FUNCTION public.manual_arena_commit(uuid, uuid, text, uuid, text, integer, jsonb, jsonb) TO service_role;
