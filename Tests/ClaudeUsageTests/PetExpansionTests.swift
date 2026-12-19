import XCTest
@testable import ClaudeUsage

@MainActor
final class PetExpansionTests: SandboxedTestCase {
    func testOriginalCollectionAndDexAwardsRemainEarned() {
        let settings = Settings.shared
        let originalKinds = PetCollection.legacyCollections.flatMap(\.members)
        XCTAssertEqual(originalKinds.count, 195)
        settings.ownedPets = Dictionary(uniqueKeysWithValues: originalKinds.map { ($0, .initial()) })
        settings.completedCollections = Set(PetCollection.legacyCollections.map(\.rawValue))

        let unlocked = CardTitle.unlocked(in: settings)
        XCTAssertTrue(unlocked.contains(.petDexMaster))
        XCTAssertTrue(unlocked.contains(.collectorAll))
        XCTAssertTrue(CardFrame.unlocked(in: settings).contains(.sparkle))
        XCTAssertFalse(unlocked.contains(.expansionScout))
        XCTAssertFalse(unlocked.contains(.expansionCollector))
        XCTAssertFalse(unlocked.contains(.expandedDexMaster))
        XCTAssertFalse(unlocked.contains(.sixTypeElite))
    }

    func testExpansionCollectionBonusAndNewTitles() {
        let settings = Settings.shared
        settings.ownedPets = [:]
        settings.completedCollections = []
        let collection = PetCollection.wildThreads
        for kind in collection.members { settings.ownedPets[kind] = .initial() }
        let before = settings.coins
        PetCollectionRegistry.evaluate(silent: true)
        XCTAssertTrue(settings.completedCollections.contains(collection.rawValue))
        XCTAssertEqual(settings.coins, before + collection.bonusCoins)
        PetCollectionRegistry.evaluate(silent: true)
        XCTAssertEqual(settings.coins, before + collection.bonusCoins)

        let expanded = PetCollection.expansionCollections.flatMap(\.members)
        XCTAssertEqual(Set(expanded).count, 58)
        XCTAssertEqual(Set(expanded.map(\.battleType)), Set(BattleType.allCases))
        settings.ownedPets = Dictionary(uniqueKeysWithValues: expanded.map { ($0, .initial()) })
        PetCollectionRegistry.evaluate(silent: true)
        let newTitles = CardTitle.unlocked(in: settings)
        XCTAssertTrue(newTitles.contains(.expansionScout))
        XCTAssertTrue(newTitles.contains(.expansionCollector))
        XCTAssertFalse(newTitles.contains(.expandedDexMaster))
        XCTAssertFalse(newTitles.contains(.sixTypeElite)) // Warrior's top-tier choices belong to the original roster.

        settings.ownedPets[.warrior] = .initial()
        XCTAssertTrue(CardTitle.unlocked(in: settings).contains(.sixTypeElite))
        settings.ownedPets = Dictionary(uniqueKeysWithValues: PetKind.allCases.map { ($0, .initial()) })
        XCTAssertTrue(CardTitle.unlocked(in: settings).contains(.expandedDexMaster))
    }
    func testSecondExpansionPreservesFirstWaveAwardsAndRewardsNewSets() {
        let settings = Settings.shared
        let firstCollections = PetCollection.legacyCollections + Array(PetCollection.expansionCollections)
        let firstKinds = firstCollections.flatMap(\.members)
        XCTAssertEqual(Set(firstKinds).count, 253)
        settings.ownedPets = Dictionary(uniqueKeysWithValues: firstKinds.map { ($0, .initial()) })
        settings.completedCollections = Set(firstCollections.map(\.rawValue))

        let before = CardTitle.unlocked(in: settings)
        XCTAssertTrue(before.contains(.expandedDexMaster))
        XCTAssertTrue(before.contains(.expansionCollector))
        XCTAssertFalse(before.contains(.secondWaveScout))
        XCTAssertFalse(before.contains(.secondWaveCollector))
        XCTAssertFalse(before.contains(.universalDexMaster))
        XCTAssertFalse(before.contains(.sixTypeMythic))

        let newKinds = PetCollection.secondExpansionCollections.flatMap(\.members)
        XCTAssertEqual(Set(newKinds).count, 50)
        XCTAssertTrue(Set(firstKinds).isDisjoint(with: newKinds))
        XCTAssertEqual(Set(newKinds.map(\.battleType)), Set(BattleType.allCases))
        let coinsBefore = settings.coins
        for kind in newKinds { settings.ownedPets[kind] = .initial() }
        PetCollectionRegistry.evaluate(silent: true)
        let unlocked = CardTitle.unlocked(in: settings)
        XCTAssertTrue(unlocked.contains(.expandedDexMaster))
        XCTAssertTrue(unlocked.contains(.secondWaveScout))
        XCTAssertTrue(unlocked.contains(.secondWaveCollector))
        XCTAssertTrue(unlocked.contains(.universalDexMaster))
        XCTAssertTrue(unlocked.contains(.sixTypeMythic))
        let reward = PetCollection.secondExpansionCollections.reduce(0) { $0 + $1.bonusCoins }
        XCTAssertEqual(settings.coins, coinsBefore + reward)
        PetCollectionRegistry.evaluate(silent: true)
        XCTAssertEqual(settings.coins, coinsBefore + reward)
    }

}
