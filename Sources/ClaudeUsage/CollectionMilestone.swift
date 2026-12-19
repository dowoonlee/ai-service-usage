import Foundation

struct CollectionMilestone: Identifiable {
    enum Metric {
        case species, collections, rainbow, mythic

        var sectionName: String {
            switch self {
            case .species: return "펫 수집"
            case .collections: return "컬렉션"
            case .rainbow: return "레인보우"
            case .mythic: return "Mythic"
            }
        }

        @MainActor
        func count(_ s: Settings) -> Int {
            switch self {
            case .species: return s.ownedPets.values.filter { $0.count > 0 }.count
            case .collections: return PetCollection.allCases.filter { s.completedCollections.contains($0.rawValue) }.count
            case .rainbow: return s.ownedPets.values.filter { $0.count > 0 && $0.unlockedVariants.contains(PetOwnership.prestigeVariant) }.count
            case .mythic: return s.ownedPets.filter { $0.value.count > 0 && PetKind.rarityFor($0.key) == .mythic }.count
            }
        }
    }

    let title: CardTitle
    let metric: Metric
    let target: Int
    var id: CardTitle { title }
    var condition: String {
        switch metric {
        case .species: return "서로 다른 펫 \(target)종 보유"
        case .collections: return "컬렉션 \(target)개 완성"
        case .rainbow: return "레인보우 펫 \(target)종 해금"
        case .mythic: return "Mythic 펫 \(target)종 보유"
        }
    }

    static let all: [CollectionMilestone] = [
        .init(title: .petCollector100, metric: .species, target: 100),
        .init(title: .petCollector150, metric: .species, target: 150),
        .init(title: .petCollector200, metric: .species, target: 200),
        .init(title: .petCollector250, metric: .species, target: 250),
        .init(title: .collectionCollector25, metric: .collections, target: 25),
        .init(title: .collectionCollector31, metric: .collections, target: 31),
        .init(title: .rainbowCollector5, metric: .rainbow, target: 5),
        .init(title: .rainbowCollector15, metric: .rainbow, target: 15),
        .init(title: .rainbowCollector30, metric: .rainbow, target: 30),
        .init(title: .mythicCollector7, metric: .mythic, target: 7),
        .init(title: .mythicCollector14, metric: .mythic, target: 14),
    ]

    static func forTitle(_ title: CardTitle) -> CollectionMilestone? { all.first { $0.title == title } }
}
