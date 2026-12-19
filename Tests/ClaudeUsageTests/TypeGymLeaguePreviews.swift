import XCTest
import SwiftUI
@testable import ClaudeUsage

@MainActor
final class TypeGymLeaguePreviews: SandboxedTestCase {
    func testRenderLeagueAndHonors() throws {
        _ = try PreviewRenderer.requireOutputDir()
        let s = Settings.shared
        s.ownedPets = Dictionary(uniqueKeysWithValues: PetKind.allCases.map { ($0, .initial()) })
        s.masteredRegions = [BadgeRegion.coffee.rawValue]
        s.clearedBadges = []
        for (index, type) in BattleType.allCases.enumerated() {
            for tier in BadgeTier.allCases.prefix(min(4, index)) {
                s.clearedBadges.insert(TypeGymLeague.key(type, tier))
            }
        }
        try PreviewRenderer.render(TypeGymLeagueView(settings: s, challenge: { _ in }).padding(16)
            .background(Color(red: 0.12, green: 0.14, blue: 0.17)).environment(\.colorScheme, .dark),
                                   section: "타입 리그", title: "6타입-관장",
                                   note: "신규 리그 6개 관장, 입장 조건, 단계별 뱃지와 도전 버튼.", width: 560)
        try PreviewRenderer.render(TypeLeagueHonorsView(settings: s).padding(16)
            .background(Color(red: 0.12, green: 0.14, blue: 0.17)).environment(\.colorScheme, .dark),
                                   section: "타입 리그", title: "도장-전술-훈장",
                                   note: "신규 뱃지 24개와 전술 훈장 3개.", width: 560)
        try PreviewRenderer.render(CollectionMilestoneShelf(settings: s).padding(16)
            .background(Color(red: 0.12, green: 0.14, blue: 0.17)).environment(\.colorScheme, .dark),
                                   section: "타입 리그", title: "상위-수집-훈장",
                                   note: "수집·컬렉션·레인보우·Mythic 마일스톤 11개.", width: 560)
    }
}
