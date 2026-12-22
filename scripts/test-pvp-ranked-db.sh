#!/usr/bin/env bash
# 수동 랭크전 정산 + 아레나 시즌 완전 초기화 SQL 테스트.
# Disposable, Unix-socket-only PostgreSQL cluster. Never touches the linked Supabase project.
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d /tmp/aiusage-pvp-db.XXXXXX)
test_container=""
cleanup() {
    if [ -n "$test_container" ]; then docker rm -fv "$test_container" >/dev/null 2>&1 || true
    else pg_ctl -D "$test_dir/data" -m immediate stop >/dev/null 2>&1 || true; fi
    rm -rf "$test_dir"
}
trap cleanup EXIT
if command -v postgres >/dev/null 2>&1; then
    initdb -D "$test_dir/data" -U manual_test -A trust --no-locale >/dev/null
    pg_ctl -D "$test_dir/data" -l "$test_dir/server.log" -o "-k $test_dir -h '' -p 55491" -w start >/dev/null
    db_psql() { psql -X -h "$test_dir" -p 55491 -U manual_test -d postgres -v ON_ERROR_STOP=1 "$@"; }
else
    test_container="aiusage-pvp-test-$$"
    docker run -d --pull=never --name "$test_container" --network none -e POSTGRES_HOST_AUTH_METHOD=trust \
        -v "$(pwd)/supabase/migrations:/workspace/supabase/migrations:ro" \
        -v "$(pwd)/supabase/tests:/workspace/supabase/tests:ro" postgres:17.6-alpine >/dev/null
    test_ready=false
    for _ in {1..60}; do
        # The entrypoint briefly runs a temporary server during init; wait for its final exec too.
        if docker exec "$test_container" sh -c 'test "$(cat /proc/1/comm)" = postgres && pg_isready -U postgres' >/dev/null 2>&1; then test_ready=true; break; fi
        sleep 0.5
    done
    if [ "$test_ready" != true ]; then docker logs "$test_container"; exit 1; fi
    db_psql() { docker exec -i -w /workspace "$test_container" psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"; }
fi
# 운영 스키마 중 이 테스트가 건드리는 테이블만 같은 컬럼·제약으로 세운다(원본: 20260720000000_pvp_arena.sql 등).
db_psql >/dev/null <<'SQL'
CREATE ROLE anon;
CREATE ROLE authenticated;
CREATE ROLE service_role BYPASSRLS;
CREATE TABLE public.tenants(slug text PRIMARY KEY);
CREATE TABLE public.users(device_id uuid PRIMARY KEY, tenant_id text REFERENCES public.tenants(slug), status text DEFAULT 'active', nickname text);
CREATE TABLE public.pvp_teams(device_id uuid PRIMARY KEY REFERENCES public.users(device_id) ON DELETE CASCADE,
    tenant_id text NOT NULL DEFAULT 'public', team_json jsonb NOT NULL, power integer NOT NULL,
    rating integer NOT NULL DEFAULT 1000, updated_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.pvp_ratings(device_id uuid PRIMARY KEY REFERENCES public.users(device_id) ON DELETE CASCADE,
    tenant_id text NOT NULL DEFAULT 'public', rating integer NOT NULL DEFAULT 1000,
    wins integer NOT NULL DEFAULT 0 CHECK (wins >= 0), losses integer NOT NULL DEFAULT 0 CHECK (losses >= 0),
    updated_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.pvp_matches(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id text NOT NULL DEFAULT 'public',
    challenger uuid NOT NULL, defender uuid NOT NULL, seed bigint NOT NULL, winner uuid,
    challenger_delta integer, defender_delta integer, log_json jsonb, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.pvp_daily_counts(device_id uuid NOT NULL REFERENCES public.users(device_id) ON DELETE CASCADE,
    kst_date date NOT NULL, count integer NOT NULL DEFAULT 0 CHECK (count >= 0), PRIMARY KEY (device_id, kst_date));
CREATE TABLE public.pvp_seasons(period text PRIMARY KEY, finalized_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.reward_grants(id bigserial PRIMARY KEY, device_id uuid NOT NULL REFERENCES public.users(device_id) ON DELETE CASCADE,
    currency text NOT NULL CHECK (currency IN ('rp', 'coin')), amount bigint NOT NULL CHECK (amount > 0),
    reason text NOT NULL DEFAULT '', grant_key text NOT NULL CHECK (grant_key ~ '^[A-Za-z0-9._-]{1,64}$'),
    created_at timestamptz NOT NULL DEFAULT now(), UNIQUE (device_id, grant_key));
CREATE TABLE public.enhance_items(device_id uuid PRIMARY KEY REFERENCES public.users(device_id) ON DELETE CASCADE,
    protect_count smallint NOT NULL DEFAULT 0, guarantee_count smallint NOT NULL DEFAULT 0,
    spent_vp bigint NOT NULL DEFAULT 0, updated_at timestamptz NOT NULL DEFAULT now());
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO service_role;
INSERT INTO public.tenants VALUES ('public');
INSERT INTO public.users(device_id, tenant_id) VALUES ('00000000-0000-0000-0000-0000000000a1', 'public'),
    ('00000000-0000-0000-0000-0000000000a2', 'public'), ('00000000-0000-0000-0000-0000000000a3', 'public');
SQL
db_psql -f supabase/migrations/20260812000000_pvp_atomic_counters.sql >/dev/null
db_psql -f supabase/migrations/20261025073446_manual_arena_sessions.sql >/dev/null
db_psql -f supabase/migrations/20261025084647_manual_arena_achievements.sql >/dev/null
db_psql -f supabase/migrations/20261208000000_pvp_season_full_reset.sql >/dev/null
db_psql -f supabase/migrations/20261208010000_manual_arena_ranked.sql >/dev/null
db_psql -f supabase/migrations/20261222061012_pvp_atomic_match_settlement.sql >/dev/null
db_psql -f supabase/tests/pvp_ranked.sql
db_psql -f supabase/tests/pvp_atomic_match.sql
# 기존 수동전 회귀 — 재정의한 start/commit 이 원래 계약을 그대로 지키는지.
db_psql -c "INSERT INTO public.users(device_id, tenant_id) VALUES ('00000000-0000-0000-0000-000000000001', 'public')" >/dev/null
db_psql -f supabase/tests/manual_arena.sql
db_psql -f supabase/tests/manual_achievements.sql
# Two simultaneous wins against an opponent with only 5 rating must transfer exactly 5 total.
# Register the opponent team during settlement to check that the cached rating cannot go stale.
db_psql >/dev/null <<'SQL'
INSERT INTO public.users(device_id, tenant_id) VALUES ('00000000-0000-0000-0000-0000000000c1', 'public'),
    ('00000000-0000-0000-0000-0000000000c2', 'public'), ('00000000-0000-0000-0000-0000000000c3', 'public');
INSERT INTO public.pvp_ratings(device_id, tenant_id, rating)
    SELECT device_id, 'public', 5 FROM public.users WHERE device_id::text LIKE '00000000-0000-0000-0000-0000000000c%';
INSERT INTO public.pvp_teams(device_id, tenant_id, team_json, power, rating)
    SELECT device_id, 'public', '[]', 1, 5 FROM public.users WHERE device_id::text LIKE '00000000-0000-0000-0000-0000000000c%';
SQL
for challenger in 1 2; do
    db_psql -c "SET ROLE service_role; SELECT public.pvp_settle_match(gen_random_uuid(), '00000000-0000-0000-0000-0000000000c${challenger}', '00000000-0000-0000-0000-0000000000c3', 'public', '00000000-0000-0000-0000-0000000000c${challenger}', ${challenger}, '{}', 24, '2026-12-22', 10)" >"$test_dir/concurrent${challenger}.log" 2>&1 &
    if [ "$challenger" = 1 ]; then first_match_pid=$!; else second_match_pid=$!; fi
done
db_psql -c "SET ROLE service_role; SELECT public.pvp_store_team('00000000-0000-0000-0000-0000000000c3', 'public', '[]', 2)" >"$test_dir/concurrent-team.log" 2>&1 &
team_pid=$!
wait "$first_match_pid" || { cat "$test_dir/concurrent1.log"; exit 1; }
wait "$second_match_pid" || { cat "$test_dir/concurrent2.log"; exit 1; }
wait "$team_pid" || { cat "$test_dir/concurrent-team.log"; exit 1; }
db_psql <<'SQL'
DO $$ BEGIN
    ASSERT (SELECT sum(rating) FROM public.pvp_ratings WHERE device_id::text LIKE '00000000-0000-0000-0000-0000000000c%') = 15;
    ASSERT (SELECT rating FROM public.pvp_ratings WHERE device_id = '00000000-0000-0000-0000-0000000000c3') = 0;
    ASSERT (SELECT sum(challenger_delta) FROM public.pvp_matches WHERE defender = '00000000-0000-0000-0000-0000000000c3') = 5;
    ASSERT (SELECT count(*) FROM public.pvp_matches WHERE defender = '00000000-0000-0000-0000-0000000000c3') = 2;
    ASSERT (SELECT power FROM public.pvp_teams WHERE device_id = '00000000-0000-0000-0000-0000000000c3') = 2;
    ASSERT NOT EXISTS (SELECT 1 FROM public.pvp_teams t JOIN public.pvp_ratings r USING(device_id)
        WHERE t.device_id::text LIKE '00000000-0000-0000-0000-0000000000c%' AND t.rating <> r.rating);
END $$;
SQL
echo 'concurrent automatic settlement test passed'
