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

export function incompatiblePetRosterResponse(req: Request, kinds: readonly string[]): Response | null {
  const collections = kinds.map(kind => COLLECTION[kind]);
  const required = collections.some(c => SECOND_EXPANSION_COLLECTIONS.has(c)) ? 303
    : collections.some(c => FIRST_EXPANSION_COLLECTIONS.has(c)) ? 253 : 0;
  if (!required) return null;
  const advertised = req.headers.get("x-client-info")?.match(/^aiusage-pet-roster=(\d+)$/);
  if (advertised && Number(advertised[1]) >= required) return null;
  return new Response("신규 펫이 포함된 전투입니다. AIUsage를 최신 버전으로 업데이트해 주세요.", {
    status: 426,
    headers: { ...corsHeaders, "Content-Type": "text/plain; charset=utf-8" },
  });
}
