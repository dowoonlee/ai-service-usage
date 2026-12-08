-- 수동 랭크전 정산(제로섬·일일 판수 합산·만료 패배·멱등)과 시즌 완전 초기화 회귀 테스트.
DO $$ BEGIN
    ASSERT NOT has_function_privilege('anon', 'public.manual_arena_rate(uuid,numeric)', 'EXECUTE');
    ASSERT NOT has_function_privilege('authenticated', 'public.manual_arena_settle_expired(uuid)', 'EXECUTE');
    ASSERT NOT has_function_privilege('anon',
        'public.manual_arena_start_ranked(uuid,uuid,text,uuid,text,jsonb,text[],uuid,integer,date,integer)', 'EXECUTE');
    ASSERT NOT has_function_privilege('anon', 'public.finalize_previous_month_pvp_if_needed()', 'EXECUTE');
END $$;
SET ROLE service_role;
DO $$
DECLARE me uuid := '00000000-0000-0000-0000-0000000000a1';
    foe uuid := '00000000-0000-0000-0000-0000000000a2';
    idle uuid := '00000000-0000-0000-0000-0000000000a3';
    battle uuid; request uuid; state jsonb; row_json jsonb; total_before integer; today date := '2026-12-08';
    teams jsonb := jsonb_build_array(
        jsonb_build_object('fighters', jsonb_build_array(jsonb_build_object('pet', jsonb_build_object('kind', 'fox', 'variant', 0)))),
        jsonb_build_object('fighters', jsonb_build_array(jsonb_build_object('pet', jsonb_build_object('kind', 'wolf', 'variant', 0)))));
    r record;
BEGIN
    INSERT INTO public.pvp_ratings(device_id, tenant_id, rating, wins, losses) VALUES (me, 'public', 1000, 0, 0), (foe, 'public', 1000, 3, 1);
    INSERT INTO public.pvp_teams(device_id, tenant_id, team_json, power, rating) VALUES (me, 'public', '[]', 1, 1000), (foe, 'public', '[]', 1, 1000);
    total_before := (SELECT sum(rating) FROM public.pvp_ratings);

    -- 1) 승리: 동일 레이팅 K=24 → +12 / -12, 일일 판수 1 소모, 전적 1건.
    battle := gen_random_uuid(); request := gen_random_uuid();
    state := jsonb_build_object('id', battle, 'rulesVersion', 1, 'revision', 0, 'teams', teams);
    row_json := public.manual_arena_start_ranked(battle, me, 'public', request, 'fp', state, '{}', foe, 24, today, 10);
    ASSERT (row_json->>'ranked')::boolean AND row_json->>'opponent_device' = foe::text;
    ASSERT (row_json->>'expires_at')::timestamptz < now() + interval '3 hours', 'ranked sessions are short-lived';
    ASSERT public.manual_arena_start_ranked(battle, me, 'public', request, 'fp', state, '{}', foe, 24, today, 10) = row_json, 'start is idempotent';
    ASSERT (SELECT count FROM public.pvp_daily_counts WHERE device_id = me AND kst_date = today) = 1, 'retry must not claim twice';
    state := state || jsonb_build_object('revision', 1, 'outcome', jsonb_build_object('winner', 0, 'reason', 'knockout'));
    PERFORM public.manual_arena_commit(battle, me, 'public', gen_random_uuid(), 'c1', 0, state, '{"ok":true}');
    SELECT * INTO r FROM public.manual_arena_sessions WHERE id = battle;
    ASSERT r.status = 'finished' AND r.rated_at IS NOT NULL AND r.rating_delta = 12 AND r.rating_before = 1000 AND r.rating_after = 1012;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = me) = 1012;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = foe) = 988;
    ASSERT (SELECT wins FROM public.pvp_ratings WHERE device_id = me) = 1 AND (SELECT losses FROM public.pvp_ratings WHERE device_id = foe) = 2;
    ASSERT (SELECT rating FROM public.pvp_teams WHERE device_id = me) = 1012 AND (SELECT rating FROM public.pvp_teams WHERE device_id = foe) = 988;
    ASSERT (SELECT sum(rating) FROM public.pvp_ratings) = total_before, 'zero-sum';
    SELECT * INTO r FROM public.pvp_matches WHERE challenger = me;
    ASSERT r.winner = me AND r.challenger_delta = 12 AND r.defender_delta = -12 AND (r.log_json->>'manual')::boolean
        AND r.log_json#>>'{teamA,0,kind}' = 'fox' AND r.log_json#>>'{teamB,0,kind}' = 'wolf';
    -- 재정산은 아무것도 바꾸지 않는다.
    ASSERT public.manual_arena_rate(battle, 0) = 12;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = me) = 1012 AND (SELECT count(*) FROM public.pvp_matches) = 1;

    -- 2) 항복 = 패배. 1012 vs 988 에서 패배: 기대승률 ≈ 0.5345 → round(24 × -0.5345) = -13.
    battle := gen_random_uuid();
    state := jsonb_build_object('id', battle, 'rulesVersion', 1, 'revision', 0, 'teams', teams);
    PERFORM public.manual_arena_start_ranked(battle, me, 'public', gen_random_uuid(), 'fp', state, '{}', foe, 24, today, 10);
    state := state || jsonb_build_object('revision', 1, 'outcome', jsonb_build_object('winner', 1, 'reason', 'surrender'));
    PERFORM public.manual_arena_commit(battle, me, 'public', gen_random_uuid(), 'c1', 0, state, '{}');
    ASSERT (SELECT rating_delta FROM public.manual_arena_sessions WHERE id = battle) = -13;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = me) = 999 AND (SELECT rating FROM public.pvp_ratings WHERE device_id = foe) = 1001;

    -- 3) 무승부(턴 제한): 승패 수는 그대로.
    battle := gen_random_uuid();
    state := jsonb_build_object('id', battle, 'rulesVersion', 1, 'revision', 0, 'teams', teams);
    PERFORM public.manual_arena_start_ranked(battle, me, 'public', gen_random_uuid(), 'fp', state, '{}', foe, 24, today, 10);
    state := state || jsonb_build_object('revision', 1, 'outcome', jsonb_build_object('winner', NULL, 'reason', 'turnLimit'));
    PERFORM public.manual_arena_commit(battle, me, 'public', gen_random_uuid(), 'c1', 0, state, '{}');
    ASSERT (SELECT rating_delta FROM public.manual_arena_sessions WHERE id = battle) = 0;
    ASSERT (SELECT wins + losses FROM public.pvp_ratings WHERE device_id = me) = 2;
    ASSERT (SELECT count(*) FROM public.pvp_matches WHERE winner IS NULL AND challenger_delta = 0) = 1;

    -- 4) 방치 → 만료 정산은 패배, 그리고 한 번만.
    battle := gen_random_uuid();
    state := jsonb_build_object('id', battle, 'rulesVersion', 1, 'revision', 0, 'teams', teams);
    PERFORM public.manual_arena_start_ranked(battle, me, 'public', gen_random_uuid(), 'fp', state, '{}', foe, 24, today, 10);
    ASSERT public.manual_arena_settle_expired(me) = 0, 'a live battle is not settled';
    UPDATE public.manual_arena_sessions SET expires_at = now() - interval '1 minute' WHERE id = battle;
    ASSERT public.manual_arena_settle_expired(me) = 1;
    ASSERT public.manual_arena_settle_expired(me) = 0;
    SELECT * INTO r FROM public.manual_arena_sessions WHERE id = battle;
    ASSERT r.status = 'expired' AND r.rating_delta < 0;
    ASSERT (SELECT sum(rating) FROM public.pvp_ratings) = total_before, 'still zero-sum';

    -- 5) 일일 판수는 자동 랭크전과 같은 카운터: 이미 4판 썼으니 한도 4면 거절되고, 판수·세션이 늘지 않는다.
    ASSERT (SELECT count FROM public.pvp_daily_counts WHERE device_id = me AND kst_date = today) = 4;
    BEGIN
        PERFORM public.manual_arena_start_ranked(gen_random_uuid(), me, 'public', gen_random_uuid(), 'fp',
            jsonb_build_object('rulesVersion', 1, 'revision', 0), '{}', foe, 24, today, 4);
        RAISE EXCEPTION 'missing daily limit';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'daily_limit', SQLERRM; END;
    ASSERT (SELECT count FROM public.pvp_daily_counts WHERE device_id = me AND kst_date = today) = 4;
    ASSERT (SELECT count(*) FROM public.manual_arena_sessions WHERE device_id = me) = 4;
    -- 진행 중 경기가 있으면 판수를 쓰지 않고 거절한다.
    battle := gen_random_uuid();
    PERFORM public.manual_arena_start_ranked(battle, me, 'public', gen_random_uuid(), 'fp',
        jsonb_build_object('id', battle, 'rulesVersion', 1, 'revision', 0, 'teams', teams), '{}', foe, 24, today, 10);
    BEGIN
        PERFORM public.manual_arena_start_ranked(gen_random_uuid(), me, 'public', gen_random_uuid(), 'fp', '{}', '{}', foe, 24, today, 10);
        RAISE EXCEPTION 'missing active guard';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'active_battle', SQLERRM; END;
    ASSERT (SELECT count FROM public.pvp_daily_counts WHERE device_id = me AND kst_date = today) = 5;
    -- 자기 자신을 상대로 지정할 수 없다.
    BEGIN
        PERFORM public.manual_arena_start_ranked(gen_random_uuid(), foe, 'public', gen_random_uuid(), 'fp', '{}', '{}', foe, 24, today, 10);
        RAISE EXCEPTION 'missing self guard';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'invalid_ranked_start', SQLERRM; END;
    -- 랭크 세션은 비랭크 수동 도전의 하루 10회 집계에 들어가지 않는다.
    UPDATE public.manual_arena_sessions SET status = 'finished', rated_at = now() WHERE id = battle;
    FOR i IN 1..10 LOOP
        battle := gen_random_uuid();
        PERFORM public.manual_arena_start(battle, me, 'public', gen_random_uuid(), 'fp', jsonb_build_object('id', battle), '{}');
        UPDATE public.manual_arena_sessions SET status = 'finished' WHERE id = battle;
    END LOOP;
    BEGIN
        PERFORM public.manual_arena_start(gen_random_uuid(), me, 'public', gen_random_uuid(), 'fp', '{}', '{}');
        RAISE EXCEPTION 'missing unranked daily limit';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM = 'daily_limit', SQLERRM; END;

    -- 6) 0 바닥: 패자가 가진 만큼만 이동한다.
    UPDATE public.pvp_ratings SET rating = 5 WHERE device_id = foe;
    UPDATE public.pvp_ratings SET rating = 5 WHERE device_id = me;
    battle := gen_random_uuid();
    state := jsonb_build_object('id', battle, 'rulesVersion', 1, 'revision', 0, 'teams', teams);
    PERFORM public.manual_arena_start_ranked(battle, me, 'public', gen_random_uuid(), 'fp', state, '{}', foe, 24, today, 10);
    state := state || jsonb_build_object('revision', 1, 'outcome', jsonb_build_object('winner', 0, 'reason', 'knockout'));
    PERFORM public.manual_arena_commit(battle, me, 'public', gen_random_uuid(), 'c1', 0, state, '{}');
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = me) = 10 AND (SELECT rating FROM public.pvp_ratings WHERE device_id = foe) = 0;

    -- 7) 시즌 완전 초기화: 보상은 초기화 전 순위로, 그 뒤 전원 1000 · 0승 0패. 한 판도 안 한 계정은 보상 없음.
    INSERT INTO public.pvp_ratings(device_id, tenant_id, rating, wins, losses) VALUES (idle, 'public', 1000, 0, 0);
    PERFORM public.finalize_previous_month_pvp_if_needed();
    ASSERT (SELECT count(*) FROM public.reward_grants) = 2, 'only accounts that fought are rewarded';
    ASSERT (SELECT amount FROM public.reward_grants WHERE device_id = me) = 400, 'champion decided before the reset';
    ASSERT NOT EXISTS (SELECT 1 FROM public.reward_grants WHERE device_id = idle);
    ASSERT NOT EXISTS (SELECT 1 FROM public.pvp_ratings WHERE rating <> 1000 OR wins <> 0 OR losses <> 0);
    ASSERT NOT EXISTS (SELECT 1 FROM public.pvp_teams WHERE rating <> 1000);
    ASSERT (SELECT count(*) FROM public.pvp_seasons) = 1;
    -- 같은 시즌 재호출은 멱등, 그리고 초기화 뒤에는 아무도 '참여자'가 아니다.
    UPDATE public.pvp_ratings SET rating = 1100 WHERE device_id = foe;
    PERFORM public.finalize_previous_month_pvp_if_needed();
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = foe) = 1100;
    ASSERT (SELECT count(*) FROM public.reward_grants) = 2;
END $$;
RESET ROLE;
\echo 'pvp ranked tests passed'
