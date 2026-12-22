import { COLLECTION } from "./pet_meta_gen.ts";
import { corsHeaders } from "./cors.ts";

// Earlier clients decode battle team kinds into a closed Swift enum. A replay
// containing a newly introduced kind would fail after the daily match was charged.
const FIRST_EXPANSION_COLLECTIONS = new Set([
  "wildThreads", "reviewGuard", "edgeNodes", "forestRuntime", "redTeam", "buildGuild",
]);
const SECOND_EXPANSION_COLLECTIONS = new Set([
  "packetSafari", "stealthOps", "serviceDroids", "spellCache", "faultDomain", "comfortQueue",
]);

function rosterSize(req: Request): number {
  const advertised = req.headers.get("x-client-info")?.match(/^aiusage-pet-roster=(\d+)(?:;history-summary=1)?$/);
  return advertised ? Number(advertised[1]) : 0;
}

export function isPetRosterCompatible(req: Request, kinds: readonly string[]): boolean {
  if (kinds.some(kind => !Object.hasOwn(COLLECTION, kind))) return false;
  const collections = kinds.map(kind => COLLECTION[kind]);
  const required = collections.some(c => SECOND_EXPANSION_COLLECTIONS.has(c)) ? 303
    : collections.some(c => FIRST_EXPANSION_COLLECTIONS.has(c)) ? 253 : 0;
  return rosterSize(req) >= required;
}

export function incompatiblePetRosterResponse(req: Request, kinds: readonly string[]): Response | null {
  if (isPetRosterCompatible(req, kinds)) return null;
  return new Response("신규 펫이 포함된 전투입니다. AIUsage를 최신 버전으로 업데이트해 주세요.", {
    status: 426,
    headers: { ...corsHeaders, "Content-Type": "text/plain; charset=utf-8" },
  });
}

// Old clients decode the entire matches array using the closed PetKind enum.
// Return only supported replays for these clients. Clients that opt into summary
// rows can keep the result and rating delta even without the replay payload.
export function historyReplay(req: Request, log: Record<string, unknown>) {
  const teamA = log.teamA ?? [], teamB = log.teamB ?? [], events = log.events ?? [];
  const kinds: string[] = [];
  const readKinds = (rows: unknown, fields: string[]): boolean => {
    if (!Array.isArray(rows)) return false;
    for (const row of rows) {
      for (const field of fields) {
        if (typeof row?.[field] !== "string") return false;
        kinds.push(row[field]);
      }
    }
    return true;
  };
  const compatible = readKinds(teamA, ["kind"]) && readKinds(teamB, ["kind"])
    && readKinds(events, ["attackerKind", "defenderKind"]) && isPetRosterCompatible(req, kinds);
  if (compatible) return { teamA, teamB, events, maxHpA: log.maxHpA ?? null, maxHpB: log.maxHpB ?? null };
  if (req.headers.get("x-client-info")?.endsWith(";history-summary=1")) {
    return { teamA: [], teamB: [], events: [], maxHpA: null, maxHpB: null, replayUnavailable: true };
  }
  return null;
}
