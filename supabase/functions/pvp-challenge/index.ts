// POST /pvp-challenge
// 랭크전 도전 (기획 §2-2 / §2-7 / §4). 서버가 authoritative로 승패를 확정한다 — 클라는 로그 재생만.
//
// 흐름: 일일 제한 검사 → 내 등록 팀 로드 → 유사 레이팅 상대 무작위 추출 → battle_engine 서버 시뮬
//   → 단일 정산 RPC(Elo·로그·일일 카운트) → 승리 코인(로컬 경제)·로그 반환.
// 승패 위조 불가(서버 시뮬), 상대 지정 불가(무작위 추출)라 부계정 펌핑 방지.
//
// HMAC: flat payload {action, deviceId, ts} canonicalize.

import { jsonResponse, errorResponse, handleOptions } from "../_shared/cors.ts";
import { getDb } from "../_shared/db.ts";
import { verifyHmac } from "../_shared/hmac.ts";
import { isValidUUID } from "../_shared/validation.ts";
import { RATING_K, DAILY_RANK_LIMIT, WIN_COIN_BASE, RANKED_TEAM_SIZE } from "../_shared/pvp_policy.ts";
import { simulate, finalStats, BattleTeam } from "../_shared/battle_engine.ts";
import { autoImpacts, teamMvp } from "../_shared/arena_career.ts";
import { incompatiblePetRosterResponse } from "../_shared/pet_roster.ts";

interface ChallengePayload { action: string; deviceId: string; ts: number; }

const MAX_CLOCK_SKEW_SEC = 3600;
const RATING_WINDOW = 200;
/// 한 번에 받아올 후보 상한. 레이팅 윈도우로 좁힌 뒤 적용되므로 실력대 안에서 고르게 뽑힌다.
const POOL_LIMIT = 100;

function cryptoU63(): bigint {
  const b = crypto.getRandomValues(new Uint8Array(8));
  let v = 0n;
  for (const x of b) v = (v << 8n) | BigInt(x);
  return v >> 1n;   // 63비트 — 부호있는 BIGINT 범위에 안전.
}
function todayKst(): string {
  return new Date(Date.now() + 9 * 3600 * 1000).toISOString().slice(0, 10);
}

Deno.serve(async (req: Request) => {
  const preflight = handleOptions(req);
  if (preflight) return preflight;
  if (req.method !== "POST") return errorResponse(405, "method_not_allowed");

  let body: { payload: ChallengePayload; signature: string };
  try { body = await req.json(); } catch { return errorResponse(400, "invalid_json"); }
  const p = body.payload;
  if (!p || typeof p !== "object") return errorResponse(400, "missing_payload");
  if (p.action !== "challenge") return errorResponse(400, "invalid_action");
  if (!isValidUUID(p.deviceId)) return errorResponse(400, "invalid_device_id");
  if (typeof p.ts !== "number") return errorResponse(400, "invalid_payload_types");
  if (typeof body.signature !== "string" || body.signature.length !== 64) return errorResponse(400, "invalid_signature");
  if (Math.abs(Math.floor(Date.now() / 1000) - p.ts) > MAX_CLOCK_SKEW_SEC) return errorResponse(400, "clock_skew");

  const db = getDb();
  const me = p.deviceId;

  const { data: user, error: userErr } = await db
    .from("users").select("device_id, hmac_key_b64, status, tenant_id").eq("device_id", me).single();
  if (userErr || !user) return errorResponse(404, "device_not_registered");
  if (user.status === "banned") return errorResponse(403, "banned");
  const ok = await verifyHmac({ action: p.action, deviceId: me, ts: p.ts }, body.signature, user.hmac_key_b64);
  if (!ok) return errorResponse(401, "bad_signature");
  const tenant = (user.tenant_id as string) ?? "public";

  // 0) 방치된 수동 랭크전을 패배로 정산 — 지는 수동전을 버려 두고 자동전만 돌려 패배를 피하지 못하게.
  //    대상이 없으면 인덱스 조회 한 번. 실패해도 도전은 계속한다(다음 요청에서 다시 시도).
  const { error: settleErr } = await db.rpc("manual_arena_settle_expired", { p_device: me });
  if (settleErr) console.error("manual_arena_settle_expired failed", settleErr.code ?? "unknown");

  // 1) 일일 제한 — 빠른 실패용 사전 조회. 실제 소진 확정은 정산 RPC 안에서 처리한다.
  const today = todayKst();
  const { data: dc } = await db
    .from("pvp_daily_counts").select("count").eq("device_id", me).eq("kst_date", today).maybeSingle();
  if ((dc ? Number(dc.count) : 0) >= DAILY_RANK_LIMIT) return errorResponse(409, "daily_limit");

  // 2) 내 등록 팀.
  const { data: myTeamRow } = await db
    .from("pvp_teams").select("team_json").eq("device_id", me).maybeSingle();
  if (!myTeamRow) return errorResponse(409, "no_team");
  const myTeam = myTeamRow.team_json as BattleTeam;
  // 랭크전은 5v5 대칭 — 도전자도 5마리 풀팀 강제(클라 rankedReady==5 재확인, 서버 authoritative).
  if (!Array.isArray(myTeam) || myTeam.length !== RANKED_TEAM_SIZE) return errorResponse(409, "team_not_full");

  // 3) 상대 추출 — 같은 테넌트, 본인 아님, 유사 레이팅 우선(없으면 전체로 확장).
  //    레이팅 윈도우를 **DB에서** 좁힌다(인덱스 pvp_teams_tenant_rating). 예전엔 정렬도
  //    윈도우도 없이 100행을 받아 JS에서 걸렀는데, 참가자가 POOL_LIMIT을 넘으면 Postgres가
  //    돌려주는 임의의 100행에만 매칭이 갇혀 상대가 사실상 고정됐다.
  type PoolRow = { device_id: string; team_json: unknown; rating: number };
  const loadPool = async (lo: number | null): Promise<PoolRow[]> => {
    let q = db.from("pvp_teams").select("device_id, team_json, rating")
      .eq("tenant_id", tenant).neq("device_id", me);
    if (lo !== null) q = q.gte("rating", lo).lte("rating", lo + 2 * RATING_WINDOW);
    const { data } = await q.limit(POOL_LIMIT);
    // 5v5 대칭 강제 — 레거시 <5 등록 팀은 매칭 후보에서 제외(3v5 거저주기 방지). 재등록 시 재편입.
    return ((data ?? []) as PoolRow[])
      .filter((o) => Array.isArray(o.team_json) && (o.team_json as unknown[]).length === RANKED_TEAM_SIZE);
  };
  const myRatingRow = await db.from("pvp_ratings").select("rating").eq("device_id", me).maybeSingle();
  const myRating = myRatingRow.data ? Number(myRatingRow.data.rating) : 1000;
  let pool = await loadPool(myRating - RATING_WINDOW);
  if (pool.length === 0) pool = await loadPool(null);   // 윈도우가 비면 전체 확장(기존 폴백 유지)
  if (pool.length === 0) return errorResponse(409, "no_opponent");
  const opp = pool[Math.floor(Math.random() * pool.length)];
  const oppTeam = opp.team_json as BattleTeam;
  const rosterError = incompatiblePetRosterResponse(req, [...myTeam, ...oppTeam].map(pet => pet.kind));
  if (rosterError) return rosterError;

  // 4) 서버 시뮬. 실패 시 아직 일일 판수나 레이팅은 변경되지 않았다.
  const seed = cryptoU63();
  const result = simulate(myTeam, oppTeam, seed);
  const maxHpA = myTeam.map((m) => finalStats(m, myTeam).hp);
  const maxHpB = oppTeam.map((m) => finalStats(m, oppTeam).hp);
  const winSide = result.winner;
  const winnerDevice = winSide === "a" ? me : (winSide === "b" ? opp.device_id : null);

  // 5) 잠긴 최신 레이팅으로 Elo를 계산하고 판수·양측 레이팅·전적·캐시를 함께 확정한다.
  const settlementArgs = {
    p_id: crypto.randomUUID(), p_device: me, p_opponent: opp.device_id, p_tenant: tenant,
    p_winner: winnerDevice, p_seed: seed.toString(), p_k: RATING_K, p_date: today, p_limit: DAILY_RANK_LIMIT,
    p_log: { events: result.log, effectEvents: result.effectEvents ?? [], teamA: myTeam, teamB: oppTeam, maxHpA, maxHpB },
  };
  let { data: settlement, error: settleMatchErr } = await db.rpc("pvp_settle_match", settlementArgs);
  // A deadlock/serialization failure rolls back the transaction. A transport failure may have
  // lost only the response, so retry once with the same match ID and receive the stored settlement.
  if (settleMatchErr && ["", "40P01", "40001"].includes(settleMatchErr.code)) {
    ({ data: settlement, error: settleMatchErr } = await db.rpc("pvp_settle_match", settlementArgs));
  }
  if (settleMatchErr || !settlement) {
    if (settleMatchErr?.message === "daily_limit") return errorResponse(409, "daily_limit");
    if (settleMatchErr?.message === "opponent_unavailable") return errorResponse(409, "no_opponent");
    console.error("pvp_settle_match failed", settleMatchErr?.code ?? "missing_result");
    return errorResponse(500, "match_settlement_failed");
  }
  const { ratingDelta: deltaMe, newRating: myNew, myRatingBefore: before, opponentRatingBefore: oppRating, dailyUsed } = settlement;

  // 6) 승리 코인(로컬 경제 — 서버는 금액만 반환, 클라가 CoinLedger로 크레딧).
  let coinReward = winSide === "a" ? WIN_COIN_BASE : (winSide === null ? 10 : 5);
  if (winSide === "a" && oppRating > before) coinReward += Math.min(30, Math.floor((oppRating - before) / 20));

  const oppUser = await db.from("users").select("nickname").eq("device_id", opp.device_id).maybeSingle();

  return jsonResponse({
    winner: winSide === "a" ? "me" : (winSide === "b" ? "opp" : "draw"),
    ratingDelta: deltaMe,
    newRating: myNew,
    coinReward,
    opponentNickname: (oppUser.data?.nickname as string) ?? "상대",
    myTeam, oppTeam, maxHpA, maxHpB,
    matchId: settlementArgs.p_id,
    highlight: teamMvp(autoImpacts(myTeam, oppTeam, result.log, result.effectEvents ?? [])[0]) ?? null,
    effectEvents: result.effectEvents ?? [],
    log: result.log,
    rounds: result.rounds,
    seed: seed.toString(),
    dailyUsed,
    dailyLimit: DAILY_RANK_LIMIT,
  });
});
