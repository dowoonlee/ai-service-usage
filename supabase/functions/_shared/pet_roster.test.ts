import { historyReplay, incompatiblePetRosterResponse } from "./pet_roster.ts";
import { COLLECTION } from "./pet_meta_gen.ts";

Deno.test("battle client roster compatibility follows the newest pet in a match", () => {
  const legacy = new Request("https://example.invalid");
  const first = new Request("https://example.invalid", {
    headers: { "x-client-info": "aiusage-pet-roster=253" },
  });
  const current = new Request("https://example.invalid", {
    headers: { "x-client-info": "aiusage-pet-roster=303" },
  });
  if (incompatiblePetRosterResponse(legacy, ["fox", "warrior"]) !== null) throw new Error("legacy team rejected");
  if (incompatiblePetRosterResponse(legacy, ["fox", "lynxCipher"])?.status !== 426) throw new Error("first expansion decoded by legacy client");
  if (incompatiblePetRosterResponse(first, ["fox", "lynxCipher"]) !== null) throw new Error("first expansion rejected");
  if (incompatiblePetRosterResponse(first, ["lynxCipher", "pondFrogKing"])?.status !== 426) throw new Error("second expansion decoded by first client");
  if (incompatiblePetRosterResponse(current, Object.keys(COLLECTION)) !== null) throw new Error("expanded roster rejected");
});

Deno.test("history keeps compatible replays and safely projects or omits unsupported ones", () => {
  const legacy = new Request("https://example.invalid");
  const first = new Request("https://example.invalid", { headers: { "x-client-info": "aiusage-pet-roster=253" } });
  const summary = new Request("https://example.invalid", { headers: { "x-client-info": "aiusage-pet-roster=253;history-summary=1" } });
  const current = new Request("https://example.invalid", { headers: { "x-client-info": "aiusage-pet-roster=303;history-summary=1" } });
  const log = { teamA: [{ kind: "fox" }], teamB: [{ kind: "pondFrogKing" }],
    events: [{ attackerKind: "fox", defenderKind: "pondFrogKing" }], maxHpA: [10], maxHpB: [20] };
  if (!historyReplay(legacy, { teamA: [{ kind: "fox" }] })) throw new Error("legacy replay omitted");
  if (historyReplay(legacy, log) !== null || historyReplay(first, log) !== null) throw new Error("incompatible replay leaked");
  const projected = historyReplay(summary, log);
  if (!projected || !("replayUnavailable" in projected) || !projected.replayUnavailable || JSON.stringify(projected.events) !== "[]"
    || JSON.stringify(projected.teamA) !== "[]" || JSON.stringify(projected.teamB) !== "[]") throw new Error("unsafe summary projection");
  const supported = historyReplay(current, log);
  if (!supported || JSON.stringify(supported) !== JSON.stringify(log)) throw new Error("supported replay modified");
  if (historyReplay(legacy, { events: [{ attackerKind: "lynxCipher", defenderKind: "fox" }] }) !== null) throw new Error("kind in event leaked");
  if (JSON.stringify(historyReplay(current, { teamA: [{ kind: "futurePet" }] })?.teamA) !== "[]") throw new Error("unknown future kind leaked");
});
