import XCTest
import WebKit
@testable import ClaudeUsage

@MainActor
final class ArenaCareerTests: XCTestCase {
    private let a = [BattlePetSnapshot(kind: .fox, variant: 4), BattlePetSnapshot(kind: .wolf)]
    private let b = [BattlePetSnapshot(kind: .goblin), BattlePetSnapshot(kind: .bat)]

    private func attack(_ round: Int, _ side: BattleSide, _ from: PetKind, _ to: PetKind,
                        _ damage: Int, knockout: Bool = false, move: String = "hotfix") -> BattleEvent {
        BattleEvent(round: round, attacker: side, attackerKind: from, defenderKind: to, move: move,
                    damage: damage, effectiveness: 1, collectionMult: 1, quip: nil, parried: false,
                    defenderFainted: knockout)
    }

    func testAutomaticMvpUsesActualEventsForBothSides() throws {
        let result = BattleResult(winner: .a, rounds: 3, log: [
            attack(1, .a, .fox, .goblin, 32, knockout: true, move: "kernel_panic"),
            attack(2, .b, .bat, .fox, 15), attack(3, .a, .wolf, .bat, 18)
        ], effectEvents: [
            EffectEvent(at: 1, side: .b, petKind: .bat, kind: "splash", effectId: nil, hpDelta: -8, fainted: false),
            EffectEvent(at: 3, side: .a, petKind: .wolf, kind: "heal", effectId: nil, hpDelta: 4, fainted: nil)
        ])
        let highlight = try XCTUnwrap(ArenaHighlights.automatic(team: a, opponent: b, result: result))
        XCTAssertEqual(highlight.kind, "fox")
        XCTAssertEqual(highlight.damage, 40)
        XCTAssertEqual(highlight.kills, 1)
        XCTAssertEqual(highlight.ultimates, 1)
        XCTAssertEqual(highlight.bestPlay?.defenderKind, "goblin")
        XCTAssertEqual(highlight.bestPlay?.damage, 32)
        XCTAssertEqual(ArenaHighlights.automatic(team: b, opponent: a, result: result, side: .b)?.kind, "bat")
    }

    func testManualMvpAttributesHealingAndDirectDamageWithoutResidualKOs() throws {
        var state = try ManualBattleEngine.make(teamA: a, teamB: b, seed: 7)
        let move = try XCTUnwrap(state.teams[0].fighters[0].moves.first(where: \.ultimate))
        state.events = [
            ManualEvent(id: 0, turn: 1, side: 0, slot: 0, kind: "skillUsed", text: "", moveID: move.id),
            ManualEvent(id: 1, turn: 1, side: 1, slot: 0, kind: "damage", text: "", hp: 0, amount: 25),
            ManualEvent(id: 2, turn: 1, side: 1, slot: 0, kind: "fainted", text: ""),
            ManualEvent(id: 3, turn: 1, side: 1, slot: 1, kind: "residual", text: "", hp: 0, amount: -9),
            ManualEvent(id: 4, turn: 1, side: 0, slot: 1, kind: "healed", text: "", hp: 18, amount: 7),
        ]
        state.outcome = ManualOutcome(winner: 0, reason: "knockout")
        let highlight = try XCTUnwrap(ArenaHighlights.manual(state))
        XCTAssertEqual(highlight.damage, 25)
        XCTAssertEqual(highlight.kills, 1)
        XCTAssertEqual(highlight.ultimates, 1)
        XCTAssertEqual(highlight.healing, 7)
        state.outcome = ManualOutcome(winner: 1, reason: "surrender")
        XCTAssertNil(ArenaHighlights.manual(state))
    }

    func testRealDocumentUsesActualCareerDataAndOtherPetMilestone() throws {
        let play = ArenaPlay(attackerKind: "warrior", attackerVariant: 4, defenderKind: "goblin", defenderVariant: 0,
                            moveID: "rm_rf", damage: 137, knockout: true, ultimate: true)
        let row = ArenaCareer(kind: "warrior", variant: 4, games: 28, wins: 19, losses: 8, draws: 1,
            bestStreak: 7, mvp: 9, damage: 1370, kills: 38, ultimates: 14, healing: 0, guards: 3,
            bestPlay: play, partner: ArenaPartner(kind: "wolf", variant: 1, games: 12, wins: 9),
            milestone: ArenaMilestone(metric: "streak", value: 7, matchId: "older", battleId: nil))
        let other = ArenaCareer(kind: "lynxCipher", variant: 4, games: 12, wins: 10, losses: 2, draws: 0,
            bestStreak: 4, mvp: 2, damage: 89, kills: 3, ultimates: 1, healing: 0, guards: 0,
            bestPlay: nil, partner: nil, milestone: ArenaMilestone(metric: "wins", value: 10, matchId: "new", battleId: nil))
        var payload = ArenaCinematicPayload(impact: row.impact, result: "me", ratingDelta: 12)
        payload.attachMilestone(from: ArenaCareerResponse(pets: [row, other]), matchId: "new")
        XCTAssertEqual(payload.recordImpact?.kind, "lynxCipher")
        XCTAssertEqual(payload.milestone?.title, "통산 10승")
        let mvp = try ArenaCinematicDocument.html(payload)
        let career = try ArenaCinematicDocument.html(ArenaCinematicPayload(impact: row.impact, career: row, mode: "career"))
        XCTAssertFalse(mvp.contains("__ARENA_ASSETS__"))
        XCTAssertFalse(career.contains("__ARENA_PETS__"))
        XCTAssertTrue(mvp.contains("통산 10승"))
        XCTAssertTrue(career.contains("\"wins\":19"))
        XCTAssertTrue(career.contains("data:image/png;base64,"))
        if let directory = ProcessInfo.processInfo.environment["ARENA_CINEMATIC_OUT"] {
            let dir = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try mvp.write(to: dir.appendingPathComponent("mvp.html"), atomically: true, encoding: .utf8)
            try career.write(to: dir.appendingPathComponent("career.html"), atomically: true, encoding: .utf8)
        }
    }
}
