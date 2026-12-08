-- 아레나 시즌 정산: 소프트 리셋(편차 절반 압축) → **완전 초기화**로 변경 (사용자 결정 2026-12-08).
--
-- 기존(20260819030000): rating' = 1000 + (rating - 1000)/2, wins/losses 는 평생 누적.
--   * 상위권의 누적 우위가 시즌을 넘어 절반씩 남았다.
--   * wins/losses 가 초기화되지 않아 "참여자 = wins + losses > 0" 이 "한 번이라도 싸운 계정"을
--     뜻했고, 그 달에 한 판도 안 한 계정이 시즌 RP(최소 15)를 매달 받았다.
--
-- 변경: 정산 직후 rating = 1000, wins = losses = 0. 이제 wins + losses > 0 은 "이번 시즌에 실제로
--   싸운 계정"이므로 다음 정산부터 보상 대상이 자동으로 그 달 참여자로 좁혀진다.
--   ⚠ 이 함수가 처음 도는 정산(배포 직후의 직전 달)은 아직 평생 누적 wins/losses 를 보므로
--     한 번은 기존과 같은 대상에게 지급된다. 그 뒤부터 시즌 단위다.
--
-- 보상 산정(RP·확정 강화권)은 그대로이고 반드시 초기화 **이전**에 실행된다.
--
-- 20260819030000 의 주의사항 그대로:
--   * safeupdate 가드 때문에 모든 UPDATE 에 WHERE 가 있어야 한다(없으면 SQLSTATE 21000 으로
--     함수 전체가 롤백 — 19일간 정산이 멈췄던 원인).
--   * CREATE OR REPLACE 는 proconfig 를 갈아치우므로 search_path 를 인라인으로 다시 명시한다.
CREATE OR REPLACE FUNCTION finalize_previous_month_pvp_if_needed() RETURNS VOID AS $$
DECLARE
    prev_period TEXT;
BEGIN
    prev_period := to_char(
        date_trunc('month', (NOW() AT TIME ZONE 'Asia/Seoul')) - interval '1 month', 'YYYY-MM');

    -- 이미 정산됨 → skip (멱등).
    IF EXISTS (SELECT 1 FROM pvp_seasons WHERE period = prev_period) THEN RETURN; END IF;

    -- 티어별 RP를 reward_grants 에 삽입 (테넌트별 백분위 랭킹, 참여자 = 1판 이상).
    -- grant_key 는 콜론 불가(CHECK) → 하이픈. UNIQUE(device_id, grant_key)로 이중지급 방지.
    INSERT INTO reward_grants (device_id, currency, amount, reason, grant_key)
    SELECT r.device_id, 'rp',
        CASE WHEN r.rk = 1 THEN 400
             WHEN r.rk <= GREATEST(1, CEIL(r.cnt * 0.1)) THEN 150
             WHEN r.rk <= CEIL(r.cnt * 0.5) THEN 40
             ELSE 15 END,
        'pvp season ' || prev_period || ' rank ' || r.rk,
        'pvp-season-' || prev_period || '-' || r.device_id::text
    FROM (
        SELECT device_id, tenant_id,
            ROW_NUMBER() OVER (PARTITION BY tenant_id ORDER BY rating DESC, updated_at ASC) AS rk,
            COUNT(*)     OVER (PARTITION BY tenant_id) AS cnt
        FROM pvp_ratings
        WHERE wins + losses > 0
    ) r
    ON CONFLICT (device_id, grant_key) DO NOTHING;

    -- 챔피언(테넌트 1위)에게 확정 강화권 1장.
    INSERT INTO enhance_items (device_id, guarantee_count)
    SELECT device_id, 1 FROM (
        SELECT device_id,
            ROW_NUMBER() OVER (PARTITION BY tenant_id ORDER BY rating DESC, updated_at ASC) AS rk
        FROM pvp_ratings WHERE wins + losses > 0
    ) c WHERE c.rk = 1
    ON CONFLICT (device_id) DO UPDATE
        SET guarantee_count = enhance_items.guarantee_count + 1, updated_at = NOW();

    -- 시즌 완전 초기화: 전원 1000 · 0승 0패. 반드시 위 grant 산정 이후.
    -- WHERE 는 safeupdate 가드 통과용이자 실제로 값이 바뀌는 행 집합과 정확히 일치한다.
    UPDATE pvp_ratings
        SET rating = 1000, wins = 0, losses = 0, updated_at = NOW()
      WHERE rating <> 1000 OR wins <> 0 OR losses <> 0;
    -- 매칭 후보·랭킹에 쓰이는 캐시 미러 동기화 (진실은 pvp_ratings).
    UPDATE pvp_teams SET rating = 1000 WHERE rating <> 1000;

    INSERT INTO pvp_seasons (period) VALUES (prev_period) ON CONFLICT DO NOTHING;
END;
$$ LANGUAGE plpgsql SET search_path = public;

REVOKE ALL ON FUNCTION finalize_previous_month_pvp_if_needed() FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION finalize_previous_month_pvp_if_needed() TO service_role;
