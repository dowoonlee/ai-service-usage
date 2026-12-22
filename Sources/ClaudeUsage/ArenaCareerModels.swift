import Foundation

struct ArenaPlay: Codable, Equatable, Sendable {
    let attackerKind: String
    let attackerVariant: Int
    let defenderKind: String
    let defenderVariant: Int
    let moveID: String
    let damage: Int
    let knockout: Bool
    let ultimate: Bool

    var score: Int { damage + (knockout ? 30 : 0) + (ultimate ? 10 : 0) }
}

struct ArenaImpact: Codable, Equatable, Sendable {
    let kind: String
    let variant: Int
    var damage = 0
    var kills = 0
    var ultimates = 0
    var healing = 0
    var guards = 0
    var bestPlay: ArenaPlay?

    init(kind: String, variant: Int) {
        self.kind = kind
        self.variant = variant
    }

    var score: Int { damage + kills * 30 + healing + ultimates * 10 + guards * 5 }

    mutating func record(_ play: ArenaPlay) {
        guard play.damage > 0 else { return }
        damage += play.damage
        if play.knockout { kills += 1 }
        if bestPlay.map({ play.score > $0.score }) ?? true { bestPlay = play }
    }
}

struct ArenaPartner: Codable, Equatable, Sendable {
    let kind: String
    let variant: Int
    let games: Int
    let wins: Int
}

struct ArenaMilestone: Codable, Equatable, Sendable {
    let metric: String
    let value: Int
    let matchId: String
    let battleId: String?

    var title: String {
        switch metric {
        case "streak": return "최장 \(value)연승"
        case "mvp": return "첫 MVP"
        default: return "통산 \(value)승"
        }
    }
}

struct ArenaCareer: Codable, Equatable, Sendable {
    let kind: String
    let variant: Int
    let games: Int
    let wins: Int
    let losses: Int
    let draws: Int
    let bestStreak: Int
    let mvp: Int
    let damage: Int
    let kills: Int
    let ultimates: Int
    let healing: Int
    let guards: Int
    let bestPlay: ArenaPlay?
    let partner: ArenaPartner?
    let milestone: ArenaMilestone?

    var impact: ArenaImpact {
        var result = ArenaImpact(kind: kind, variant: variant)
        result.damage = damage; result.kills = kills; result.ultimates = ultimates
        result.healing = healing; result.guards = guards; result.bestPlay = bestPlay
        return result
    }
}

struct ArenaCareerResponse: Decodable, Sendable {
    let pets: [ArenaCareer]
}

/// Local practice uses the same scoring and event attribution as the server's official career aggregation.
@MainActor
enum ArenaHighlights {
    static func automatic(team: [BattlePetSnapshot], opponent: [BattlePetSnapshot], result: BattleResult,
                          side: BattleSide = .a) -> ArenaImpact? {
        var impacts = team.map { ArenaImpact(kind: $0.kind.rawValue, variant: $0.variant) }
        let indices = Dictionary(team.enumerated().map { ($0.element.kind, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let opponents = Dictionary(opponent.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        let attacks = Dictionary(result.log.map { ($0.round, $0) }, uniquingKeysWith: { first, _ in first })
        for event in result.log {
            if event.attacker == side, let i = indices[event.attackerKind], let victim = opponents[event.defenderKind] {
                let ultimate = SkillCatalog.isUltimate(event.move)
                if ultimate { impacts[i].ultimates += 1 }
                impacts[i].record(ArenaPlay(attackerKind: impacts[i].kind, attackerVariant: impacts[i].variant,
                    defenderKind: victim.kind.rawValue, defenderVariant: victim.variant, moveID: event.move,
                    damage: event.damage, knockout: event.defenderFainted, ultimate: ultimate))
            } else if event.attacker != side, event.parried, let i = indices[event.defenderKind] {
                impacts[i].guards += 1
            }
        }
        for effect in result.effectEvents ?? [] {
            if effect.side == side, let i = indices[effect.petKind],
               effect.kind == "heal" || (effect.kind == "tick" && (effect.hpDelta ?? 0) > 0) {
                impacts[i].healing += max(0, effect.hpDelta ?? 0)
            } else if effect.side != side, effect.kind == "splash", let attack = attacks[effect.at],
                      let i = indices[attack.attackerKind], let victim = opponents[effect.petKind] {
                impacts[i].record(ArenaPlay(attackerKind: impacts[i].kind, attackerVariant: impacts[i].variant,
                    defenderKind: victim.kind.rawValue, defenderVariant: victim.variant, moveID: attack.move,
                    damage: -(effect.hpDelta ?? 0), knockout: effect.fainted == true, ultimate: true))
            }
        }
        return mvp(impacts)
    }

    static func manual(_ state: ManualBattleState) -> ArenaImpact? {
        guard state.teams.count == 2, let outcome = state.outcome,
              !["surrender", "expired"].contains(outcome.reason), !state.tutorial else { return nil }
        let team = state.teams[0].fighters, opponent = state.teams[1].fighters
        var impacts = team.map { ArenaImpact(kind: $0.pet.kind.rawValue, variant: $0.pet.variant) }
        var skill: (slot: Int, turn: Int, id: String, ultimate: Bool)?
        for event in state.events {
            if event.kind == "skillUsed" {
                guard event.side == 0, team.indices.contains(event.slot), let moveID = event.moveID else {
                    skill = nil; continue
                }
                let ultimate = team[event.slot].moves.contains { $0.id == moveID && $0.ultimate }
                if ultimate { impacts[event.slot].ultimates += 1 }
                skill = (event.slot, event.turn, moveID, ultimate)
            } else if event.side == 0, ["guarded", "parried"].contains(event.kind), impacts.indices.contains(event.slot) {
                impacts[event.slot].guards += 1
            } else if let skill, skill.turn == event.turn {
                if event.kind == "damage", event.side == 1, opponent.indices.contains(event.slot) {
                    let victim = opponent[event.slot].pet
                    impacts[skill.slot].record(ArenaPlay(attackerKind: impacts[skill.slot].kind,
                        attackerVariant: impacts[skill.slot].variant, defenderKind: victim.kind.rawValue,
                        defenderVariant: victim.variant, moveID: skill.id, damage: event.amount ?? 0,
                        knockout: event.hp == 0, ultimate: skill.ultimate))
                } else if event.kind == "healed", event.side == 0 {
                    impacts[skill.slot].healing += max(0, event.amount ?? 0)
                }
            }
        }
        return mvp(impacts)
    }

    private static func mvp(_ impacts: [ArenaImpact]) -> ArenaImpact? {
        var best: ArenaImpact?
        for pet in impacts where pet.score > (best?.score ?? 0) { best = pet }
        return best
    }
}
