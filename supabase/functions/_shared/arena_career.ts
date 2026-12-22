import { BattleEvent, BattleTeam, EffectEvent } from "./battle_engine.ts";
import { State } from "./manual_battle.ts";
import { battleTypeOf, ultimateSkill } from "./pvp_policy.ts";

export interface ArenaPlay {
  attackerKind: string;
  attackerVariant: number;
  defenderKind: string;
  defenderVariant: number;
  moveID: string;
  damage: number;
  knockout: boolean;
  ultimate: boolean;
}
export interface ArenaImpact {
  kind: string;
  variant: number;
  damage: number;
  kills: number;
  ultimates: number;
  healing: number;
  guards: number;
  bestPlay?: ArenaPlay;
}
export interface ArenaPartner {
  kind: string;
  variant: number;
  games: number;
  wins: number;
}
export interface ArenaMilestone {
  metric: "wins" | "streak" | "mvp";
  value: number;
  matchId: string;
  battleId?: string;
}
export interface ArenaCareer extends ArenaImpact {
  games: number;
  wins: number;
  losses: number;
  draws: number;
  bestStreak: number;
  mvp: number;
  partner?: ArenaPartner;
  milestone?: ArenaMilestone;
}
export interface ArenaMatchRow {
  id: string;
  challenger: string;
  defender: string;
  winner: string | null;
  log_json: Record<string, unknown> | null;
}
type Sides = [ArenaImpact[], ArenaImpact[]];
const impact = (pet: { kind: string; variant: number }): ArenaImpact => ({
  kind: pet.kind,
  variant: pet.variant,
  damage: 0,
  kills: 0,
  ultimates: 0,
  healing: 0,
  guards: 0,
});
const value = (play: ArenaPlay) =>
  play.damage + (play.knockout ? 30 : 0) + (play.ultimate ? 10 : 0);
const find = (sides: Sides, side: number, kind: string) =>
  sides[side]?.find((p) => p.kind === kind);
function recordPlay(
  actor: ArenaImpact,
  victim: ArenaImpact,
  moveID: string,
  damage: number,
  knockout: boolean,
  ultimate: boolean,
) {
  if (damage <= 0) return;
  actor.damage += damage;
  if (knockout) actor.kills++;
  const play = {
    attackerKind: actor.kind,
    attackerVariant: actor.variant,
    defenderKind: victim.kind,
    defenderVariant: victim.variant,
    moveID,
    damage,
    knockout,
    ultimate,
  };
  if (!actor.bestPlay || value(play) > value(actor.bestPlay)) {
    actor.bestPlay = play;
  }
}

/** Stored ATB logs record direct attacks; newer logs also retain actual healing/effect events. */
export function autoImpacts(
  teamA: BattleTeam,
  teamB: BattleTeam,
  events: BattleEvent[],
  effects: EffectEvent[] = [],
): Sides {
  const sides: Sides = [teamA.map(impact), teamB.map(impact)];
  const attacks = new Map(events.map((event) => [event.round, event]));
  for (const e of events) {
    const side = e.attacker === "a" ? 0 : 1;
    const actor = find(sides, side, e.attackerKind),
      victim = find(sides, 1 - side, e.defenderKind);
    if (!actor || !victim) continue;
    const ultimate = e.move === ultimateSkill(battleTypeOf(actor.kind)).id;
    if (ultimate) actor.ultimates++;
    if (e.parried) victim.guards++;
    recordPlay(actor, victim, e.move, e.damage, e.defenderFainted, ultimate);
  }
  for (const effect of effects) {
    const side = effect.side === "a" ? 0 : 1;
    const actor = find(sides, side, effect.petKind);
    if (!actor) continue;
    if (
      effect.kind === "heal" ||
      (effect.kind === "tick" && (effect.hpDelta ?? 0) > 0)
    ) {
      actor.healing += Math.max(0, effect.hpDelta ?? 0);
    } else if (effect.kind === "splash") {
      const attack = attacks.get(effect.at);
      const dealer = attack && find(sides, 1 - side, attack.attackerKind);
      if (attack && dealer && (effect.hpDelta ?? 0) < 0) {
        recordPlay(
          dealer,
          actor,
          attack.move,
          -(effect.hpDelta ?? 0),
          effect.fainted === true,
          true,
        );
      }
    }
  }
  return sides;
}

/** Attribute actual damage/healing to the last skill in that turn; residual damage has no source in legacy logs. */
export function manualImpacts(state: State): Sides {
  const sides: Sides = [
    state.teams[0].fighters.map((f) => impact(f.pet)),
    state.teams[1].fighters.map((f) => impact(f.pet)),
  ];
  let skill: {
    side: number;
    slot: number;
    turn: number;
    moveID: string;
    ultimate: boolean;
  } | undefined;
  for (const e of state.events) {
    const recipient = sides[e.side]?.[e.slot];
    if (!recipient) continue;
    if (e.kind === "skillUsed" && e.moveID) {
      const ultimate = state.teams[e.side].fighters[e.slot].moves.some((m) =>
        m.id === e.moveID && m.ultimate
      );
      skill = {
        side: e.side,
        slot: e.slot,
        turn: e.turn,
        moveID: e.moveID,
        ultimate,
      };
      if (ultimate) recipient.ultimates++;
    } else if (e.kind === "guarded" || e.kind === "parried") {
      recipient.guards++;
    } else if (skill && skill.turn === e.turn) {
      const actor = sides[skill.side][skill.slot];
      if (e.kind === "damage" && e.side !== skill.side) {
        recordPlay(
          actor,
          recipient,
          skill.moveID,
          e.amount ?? 0,
          e.hp === 0,
          skill.ultimate,
        );
      }
      if (e.kind === "healed" && e.side === skill.side) {
        actor.healing += Math.max(0, e.amount ?? 0);
      }
    }
  }
  return sides;
}

export function teamMvp(team: ArenaImpact[]): ArenaImpact | undefined {
  const score = (p: ArenaImpact) =>
    p.damage + p.kills * 30 + p.healing + p.ultimates * 10 + p.guards * 5;
  const best = team.reduce<ArenaImpact | undefined>(
    (current, p) => !current || score(p) > score(current) ? p : current,
    undefined,
  );
  return best && score(best) > 0 ? best : undefined;
}

function readTeam(value: unknown): BattleTeam {
  return Array.isArray(value)
    ? value.filter((p) =>
      p && typeof p.kind === "string" && Number.isInteger(p.variant)
    )
    : [];
}
export function matchImpacts(row: ArenaMatchRow, manualState?: State): Sides {
  const log = row.log_json ?? {};
  if (log.manual === true && manualState) return manualImpacts(manualState);
  return autoImpacts(
    readTeam(log.teamA),
    readTeam(log.teamB),
    Array.isArray(log.events) ? log.events : [],
    Array.isArray(log.effectEvents) ? log.effectEvents : [],
  );
}
export function matchSide(row: ArenaMatchRow, me: string): number {
  return row.challenger.toLowerCase() === me.toLowerCase() ? 0 : 1;
}
export function matchOutcome(row: ArenaMatchRow, me: string): string {
  return row.winner === null
    ? "draw"
    : row.winner.toLowerCase() === me.toLowerCase()
    ? "me"
    : "opp";
}
export function matchHighlight(
  row: ArenaMatchRow,
  me: string,
  manualState?: State,
): ArenaImpact | undefined {
  if (
    row.log_json?.manual === true &&
    (!manualState?.outcome || manualState.outcome.reason === "surrender" ||
      manualState.outcome.reason === "expired")
  ) return undefined;
  return teamMvp(matchImpacts(row, manualState)[matchSide(row, me)]);
}

interface CareerAccumulator extends ArenaCareer {
  streak: number;
  partners: Map<string, ArenaPartner>;
}
/** Feed rows in chronological order, so streaks and record milestones use actual match order. */
export function accumulateCareer(
  entries: Map<string, CareerAccumulator>,
  row: ArenaMatchRow,
  me: string,
  manualState?: State,
) {
  const team = matchImpacts(row, manualState)[matchSide(row, me)];
  const winner = matchOutcome(row, me);
  const mvp = row.log_json?.manual === true &&
      (!manualState?.outcome ||
        ["surrender", "expired"].includes(manualState.outcome.reason))
    ? undefined
    : teamMvp(team);
  const battleId = typeof row.log_json?.battleId === "string"
    ? row.log_json.battleId
    : undefined;
  for (const p of team) {
    let entry = entries.get(p.kind);
    if (!entry) {
      entry = {
        ...impact(p),
        games: 0,
        wins: 0,
        losses: 0,
        draws: 0,
        bestStreak: 0,
        mvp: 0,
        streak: 0,
        partners: new Map(),
      };
      entries.set(p.kind, entry);
    }
    entry.variant = p.variant;
    entry.games++;
    entry.damage += p.damage;
    entry.kills += p.kills;
    entry.ultimates += p.ultimates;
    entry.healing += p.healing;
    entry.guards += p.guards;
    if (
      p.bestPlay &&
      (!entry.bestPlay || value(p.bestPlay) > value(entry.bestPlay))
    ) entry.bestPlay = p.bestPlay;
    if (winner === "me") {
      entry.wins++;
      entry.streak++;
    } else {
      if (winner === "draw") entry.draws++;
      else entry.losses++;
      entry.streak = 0;
    }
    if (mvp?.kind === p.kind) entry.mvp++;
    const newStreak = entry.streak > entry.bestStreak;
    if (newStreak) entry.bestStreak = entry.streak;
    if (winner === "me" && [1, 10, 30, 100, 200, 500].includes(entry.wins)) {
      entry.milestone = {
        metric: "wins",
        value: entry.wins,
        matchId: row.id,
        battleId,
      };
    } else if (mvp?.kind === p.kind && entry.mvp === 1) {
      entry.milestone = { metric: "mvp", value: 1, matchId: row.id, battleId };
    } else if (newStreak && entry.streak >= 3) {
      entry.milestone = {
        metric: "streak",
        value: entry.streak,
        matchId: row.id,
        battleId,
      };
    }
    for (const teammate of team.filter((x) => x.kind !== p.kind)) {
      const partner = entry.partners.get(teammate.kind) ??
        { kind: teammate.kind, variant: teammate.variant, games: 0, wins: 0 };
      partner.variant = teammate.variant;
      partner.games++;
      if (winner === "me") partner.wins++;
      entry.partners.set(teammate.kind, partner);
    }
  }
}
export function careerAccumulator(): Map<string, CareerAccumulator> {
  return new Map();
}
export function finishCareer(
  entries: Map<string, CareerAccumulator>,
): ArenaCareer[] {
  return [...entries.values()].map((
    { streak: _streak, partners, ...entry },
  ) => ({
    ...entry,
    partner:
      [...partners.values()].filter((p) => p.games >= 3).sort((a, b) =>
        (b.wins / b.games - a.wins / a.games) || b.games - a.games ||
        a.kind.localeCompare(b.kind)
      )[0],
  })).sort((a, b) => b.games - a.games || a.kind.localeCompare(b.kind));
}
