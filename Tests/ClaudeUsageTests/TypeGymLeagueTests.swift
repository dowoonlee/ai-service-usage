import XCTest
@testable import ClaudeUsage

@MainActor
final class TypeGymLeagueTests: SandboxedTestCase {
    private func own(_ kinds: [PetKind], in s: Settings) {
        for kind in kinds { s.ownedPets[kind] = .initial() }
    }

    private func team(_ kinds: [PetKind]) -> [BattlePetSnapshot] {
        kinds.map { BattlePetSnapshot(kind: $0) }
    }

    func testAllTwentyFourLineupsAreValidAndGrowAcrossTiers() throws {
        XCTAssertEqual(TypeGymLeader.all.count, 6)
        XCTAssertEqual(Set(TypeGymLeader.all.map(\.type)), Set(BattleType.allCases))
        let original = Set(BadgeRegistry.allBadges.map(\.key))
        var keys = Set<String>()
        for leader in TypeGymLeader.all {
            var lastPower = 0
            for tier in BadgeTier.allCases {
                let opponent = GymOpponent.typeLeague(leader.type, tier)
                let roster = opponent.team()
                let kinds = roster.members.map(\.kind)
                XCTAssertEqual(kinds.count, 5)
                XCTAssertEqual(Set(kinds).count, 5)
                XCTAssertTrue(kinds.allSatisfy { $0.battleType == leader.type })
                XCTAssertEqual(kinds.first, leader.kind)
                XCTAssertTrue(roster.members.allSatisfy { (0...15).contains($0.enhanceLevel) })
                let power = roster.members.reduce(0) { $0 + BattleEngine.finalStats(for: $1, in: roster).total }
                XCTAssertGreaterThan(power, lastPower, "\(leader.type) \(tier)")
                lastPower = power
                let key = TypeGymLeague.key(leader.type, tier)
                XCTAssertFalse(original.contains(key))
                XCTAssertTrue(keys.insert(key).inserted)
                XCTAssertNoThrow(try ManualBattleEngine.make(teamA: team([.fox, .wolf, .bear, .boar, .deer]),
                                                             teamB: roster.members, seed: 1))
            }
        }
        XCTAssertEqual(keys.count, 24)
        XCTAssertEqual(original.count + keys.count, 100)
    }

    func testGateSequenceRewardsAndReplay() {
        let s = Settings.shared
        s.ownedPets = [:]
        s.clearedBadges = []
        s.creditedBadgeRewards = []
        s.masteredRegions = []
        s.grandChampionAt = nil
        let beasts = Array(PetKind.allCases.filter { $0.battleType == .beast }.prefix(20))
        own(Array(beasts.prefix(5)), in: s)
        let player = team(Array(beasts.prefix(5)))
        XCTAssertFalse(TypeGymLeague.canChallenge(.beast, .localhost, settings: s))
        s.masteredRegions.insert(BadgeRegion.coffee.rawValue)
        XCTAssertTrue(TypeGymLeague.canChallenge(.beast, .localhost, settings: s))
        XCTAssertFalse(TypeGymLeague.canChallenge(.beast, .dev, settings: s))
        let before = s.coins
        let tickets = s.premiumTickets
        XCTAssertEqual(TypeGymLeague.recordWin(type: .beast, tier: .production, playerTeam: player).coins, 0)
        XCTAssertEqual(TypeGymLeague.recordWin(type: .beast, tier: .localhost, playerTeam: Array(player.prefix(4))).coins, 0)
        let first = TypeGymLeague.recordWin(type: .beast, tier: .localhost, playerTeam: player)
        XCTAssertEqual(first.coins, 300)
        XCTAssertEqual(s.coins, before + 300)
        XCTAssertEqual(TypeGymLeague.recordWin(type: .beast, tier: .localhost, playerTeam: player).coins, 0)
        XCTAssertFalse(TypeGymLeague.canChallenge(.beast, .dev, settings: s))
        own(beasts, in: s)
        for tier in [BadgeTier.dev, .staging, .production] {
            XCTAssertTrue(TypeGymLeague.canChallenge(.beast, tier, settings: s))
            let outcome = TypeGymLeague.recordWin(type: .beast, tier: tier, playerTeam: player)
            XCTAssertEqual(outcome.coins, TypeGymLeague.coinReward(tier))
        }
        XCTAssertEqual(s.premiumTickets, tickets + 1)
        XCTAssertEqual(TypeGymLeague.progress(s).cleared, 4)
        XCTAssertTrue(s.ownedTitles.contains(CardTitle.leagueMonoDeck.rawValue))
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.leagueMonoDeck))
        XCTAssertNil(s.grandChampionAt)
        XCTAssertEqual(TypeGymLeague.recordWin(type: .beast, tier: .production, playerTeam: player).premiumTickets, 0)
        XCTAssertEqual(s.premiumTickets, tickets + 1)
    }

    func testChampionAndTacticsAreOneTimeAndBackupCompatible() {
        let s = Settings.shared
        s.ownedPets = Dictionary(uniqueKeysWithValues: PetKind.allCases.map { ($0, .initial()) })
        s.clearedBadges = []
        s.creditedBadgeRewards = []
        s.masteredRegions = [BadgeRegion.coffee.rawValue]
        let mixed = team([.fox, .warrior, .scrapBot, .wizardM, .mrMochi])
        let before = s.coins
        let tickets = s.premiumTickets
        for type in BattleType.allCases {
            for tier in BadgeTier.allCases {
                _ = TypeGymLeague.recordWin(type: type, tier: tier, playerTeam: mixed)
            }
        }
        XCTAssertEqual(TypeGymLeague.progress(s).cleared, 24)
        XCTAssertTrue(TypeGymLeague.isChampion(s))
        XCTAssertEqual(s.coins, before + 6 * (300 + 600 + 1200 + 2500) + TypeGymLeague.championCoins)
        XCTAssertEqual(s.premiumTickets, tickets + 6 + TypeGymLeague.championTickets)
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.typeLeagueChampion))
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.leagueMixedDeck))
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.petCollector250))
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.mythicCollector14))
        XCTAssertFalse(CardTitle.unlocked(in: s).contains(.rainbowCollector5))
        let backup = ProfileState.BackupPayload.current(from: s)
        XCTAssertTrue(backup.clearedBadges?.contains(TypeGymLeague.key(.mascot, .production)) == true)
        XCTAssertTrue(backup.masteredRegions?.contains(TypeGymLeague.championKey) == true)
        XCTAssertTrue(backup.ownedTitles?.contains(CardTitle.leagueMixedDeck.rawValue) == true)
        XCTAssertEqual(TypeGymLeague.recordWin(type: .mascot, tier: .production, playerTeam: mixed).coins, 0)
    }

    func testCollectionMilestonesUseRealCountsNotDuplicates() {
        let s = Settings.shared
        s.ownedPets = [:]
        s.completedCollections = []
        let kinds = Array(PetKind.allCases.prefix(100))
        own(kinds, in: s)
        var one = s.ownedPets[kinds[0]]!
        one.count = 10_000
        s.ownedPets[kinds[0]] = one
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.petCollector100))
        XCTAssertFalse(CardTitle.unlocked(in: s).contains(.petCollector150))
        for kind in kinds.prefix(5) {
            s.ownedPets[kind]?.unlockedVariants.insert(PetOwnership.prestigeVariant)
        }
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.rainbowCollector5))
        XCTAssertFalse(CardTitle.unlocked(in: s).contains(.rainbowCollector15))
        s.completedCollections = Set(PetCollection.allCases.prefix(25).map(\.rawValue))
        XCTAssertTrue(CardTitle.unlocked(in: s).contains(.collectionCollector25))
        XCTAssertFalse(CardTitle.unlocked(in: s).contains(.collectionCollector31))
    }

    // Counter-type endgame decks can defeat every production leader in both engines.
    func testProductionOpponentsAreBeatableWithTrainedCounterDecks() throws {
        for leader in TypeGymLeader.all {
            let counter = try XCTUnwrap(BattleType.allCases.first { $0.beats == leader.type })
            let kinds = PetKind.allCases.filter { $0.battleType == counter }.sorted {
                let a = PetBattleStats.rarityBase(PetKind.rarityFor($0) ?? .common)
                let b = PetBattleStats.rarityBase(PetKind.rarityFor($1) ?? .common)
                return a == b ? $0.rawValue < $1.rawValue : a > b
            }
            let player = Array(kinds.prefix(5)).map {
                BattlePetSnapshot(kind: $0, variant: 4, enhanceLevel: 15, progressUnits: 8)
            }
            let enemy = leader.team(tier: .production)
            let seeds: [UInt64] = [7, 24, 55]
            let autoWins = seeds.filter {
                BattleEngine.simulate(teamA: BattleTeam(player), teamB: enemy, seed: $0).winner == .a
            }.count
            XCTAssertGreaterThan(autoWins, 0, "\(leader.type) auto")
            var manualWins = 0
            for seed in seeds {
                var state = try ManualBattleEngine.make(teamA: player, teamB: enemy.members, seed: seed)
                var steps = 0
                while !state.finished && steps < 200 {
                    let command = try XCTUnwrap(ManualBattleEngine.chooseAI(state, side: 0))
                    state = try ManualBattleEngine.submit(state, command: command)
                    steps += 1
                }
                if state.outcome?.winner == 0 { manualWins += 1 }
            }
            print("TYPE_LEAGUE_BALANCE \(leader.type.rawValue) AUTO \(autoWins)/3 MANUAL \(manualWins)/3")
            XCTAssertGreaterThan(manualWins, 0, "\(leader.type) manual")
        }
    }
    func testUnderdogStagingTacticHasAnAchievableCounterDeck() throws {
        for leader in TypeGymLeader.all {
            let counter = try XCTUnwrap(BattleType.allCases.first { $0.beats == leader.type })
            let affordable = PetKind.allCases.filter {
                $0.battleType == counter && PetKind.rarityFor($0) == .rare
            }
            let kinds = Array(affordable.prefix(5))
            XCTAssertEqual(kinds.count, 5)
            XCTAssertTrue(TypeLeagueTactic.underdog.qualifies(type: leader.type, tier: .staging, kinds: kinds))
            let player = kinds.map { BattlePetSnapshot(kind: $0, variant: 3, enhanceLevel: 12, progressUnits: 8) }
            let enemy = leader.team(tier: .staging)
            let wins = [UInt64(7), 24, 55].filter {
                BattleEngine.simulate(teamA: BattleTeam(player), teamB: enemy, seed: $0).winner == .a
            }.count
            print("TYPE_LEAGUE_UNDERDOG \(leader.type.rawValue) \(wins)/3")
            XCTAssertGreaterThan(wins, 0, "\(leader.type) underdog staging")
        }
    }

}
