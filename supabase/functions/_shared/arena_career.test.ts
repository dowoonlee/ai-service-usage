import {
  accumulateCareer,
  ArenaMatchRow,
  autoImpacts,
  careerAccumulator,
  finishCareer,
  manualImpacts,
  matchHighlight,
  teamMvp,
} from "./arena_career.ts";
import { BattleEvent, BattlePetSnapshot } from "./battle_engine.ts";
import { makeBattle } from "./manual_battle.ts";
const pet = (kind: string, variant = 0): BattlePetSnapshot => ({
  kind,
  variant,
  enhanceLevel: 0,
  progressUnits: 0,
});
const attack = (
  round: number,
  attacker: "a" | "b",
  attackerKind: string,
  defenderKind: string,
  damage: number,
  defenderFainted = false,
  move = "hotfix",
): BattleEvent => ({
  round,
  attacker,
  attackerKind,
  defenderKind,
  damage,
  defenderFainted,
  move,
  effectiveness: 1,
  collectionMult: 1,
  quip: null,
  parried: false,
  crit: false,
});
function equal(actual: unknown, expected: unknown) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(
      `expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`,
    );
  }
}
Deno.test("ATB highlights and career keep both sides, draw streaks, and partner win rates", () => {
  const a = [pet("fox", 4), pet("wolf")], b = [pet("goblin"), pet("bat")];
  const events = [
    attack(1, "a", "fox", "goblin", 32, true, "kernel_panic"),
    attack(2, "b", "bat", "fox", 15),
    attack(3, "a", "wolf", "bat", 18),
  ];
  const results = autoImpacts(a, b, events, [{
    at: 1,
    side: "b",
    petKind: "bat",
    kind: "splash",
    effectId: null,
    hpDelta: -8,
    fainted: false,
  }, {
    at: 3,
    side: "a",
    petKind: "wolf",
    kind: "heal",
    effectId: null,
    hpDelta: 4,
    fainted: null,
  }]);
  equal(teamMvp(results[0])?.kind, "fox");
  equal(teamMvp(results[1])?.kind, "bat");
  equal(results[0][0].damage, 40);
  equal(results[0][0].kills, 1);
  equal(results[0][0].ultimates, 1);
  equal(results[0][1].healing, 4);
  const entries = careerAccumulator();
  const row = (id: string, winner: string | null): ArenaMatchRow => ({
    id,
    challenger: "me",
    defender: "them",
    winner,
    log_json: { teamA: a, teamB: b, events },
  });
  for (
    const [id, winner] of [["1", "me"], ["2", "me"], ["3", "me"], ["4", null], [
      "5",
      "them",
    ]] as const
  ) accumulateCareer(entries, row(id, winner), "me");
  const fox = finishCareer(entries).find((p) => p.kind === "fox")!;
  equal([
    fox.games,
    fox.wins,
    fox.losses,
    fox.draws,
    fox.bestStreak,
    fox.mvp,
    fox.kills,
  ], [5, 3, 1, 1, 3, 5, 5]);
  equal(fox.partner?.kind, "wolf");
  equal(fox.partner?.games, 5);
  equal(fox.partner?.wins, 3);
  equal(fox.milestone?.metric, "streak");
  equal(fox.milestone?.matchId, "3");
  equal(matchHighlight(row("6", "them"), "them")?.kind, "bat");
});
Deno.test("manual records attribute direct damage and team healing, excluding residual KO and surrender MVP", () => {
  const a = [pet("fox", 4), pet("wolf")], b = [pet("goblin"), pet("bat")];
  const s = makeBattle(a, b, 1n, "manual");
  const move = s.teams[0].fighters[0].moves.find((m) => m.ultimate)!;
  let n = 0;
  const event = (
    side: number,
    slot: number,
    kind: string,
    turn: number,
    extra: Record<string, unknown> = {},
  ) => ({ id: n++, side, slot, turn, kind, text: "", ...extra });
  s.events = [
    event(0, 0, "skillUsed", 1, { moveID: move.id }),
    event(1, 0, "damage", 1, { amount: 25, hp: 0 }),
    event(1, 0, "fainted", 1),
    event(1, 1, "residual", 1, { amount: -9, hp: 0 }),
    event(1, 1, "fainted", 1),
    event(0, 1, "healed", 1, { amount: 7, hp: 18 }),
    event(0, 1, "guarded", 2),
  ];
  const own = manualImpacts(s)[0];
  equal([
    own[0].damage,
    own[0].kills,
    own[0].ultimates,
    own[0].healing,
    own[1].guards,
  ], [25, 1, 1, 7, 1]);
  s.outcome = { winner: 1, reason: "surrender" };
  const row = {
    id: "m",
    challenger: "me",
    defender: "them",
    winner: "them",
    log_json: { manual: true, battleId: s.id, teamA: a, teamB: b },
  };
  equal(matchHighlight(row, "me", s), undefined);
  const entries = careerAccumulator();
  accumulateCareer(entries, row, "me", s);
  equal(finishCareer(entries)[0].losses, 1);
  equal(finishCareer(entries)[0].mvp, 0);
});
