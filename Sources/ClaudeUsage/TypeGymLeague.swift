import Foundation

/// 기존 도장과 별도로 진행하는 6개 타입 관장. 멤버 순서는 선봉 이후 전투 순서다.
struct TypeGymLeader {
    let type: BattleType
    let kind: PetKind
    let name: String
    let title: String
    let supports: [PetKind]
    let dialogues: [String]

    static let all: [TypeGymLeader] = [
        .init(type: .beast, kind: .giantTanuki, name: "Queue Runner", title: "야생 워커의 관장",
              supports: [.forestBear, .direWolf, .savannaLion, .nightmareSteed],
              dialogues: ["큐가 막혔군. 달려볼 준비는 됐나?", "빠른 발만으로는 끝까지 갈 수 없다.",
                          "워커들의 순서를 읽었군. 다음은 실전이다.", "모든 경로를 돌파했군. 야생의 속도를 인정한다!"]),
        .init(type: .warrior, kind: .indigoSamurai, name: "Merge Arbiter", title: "리뷰와 검의 관장",
              supports: [.elvenSentinel, .royalEliteKnight, .azureNinja, .mountainKing],
              dialogues: ["검을 뽑기 전 테스트를 준비하라.", "작은 커밋으로 전열을 단단히 했군.",
                          "교체와 공격의 순서가 좋은 리뷰다.", "승인한다. 이제 네 검은 릴리스를 지킬 수 있다."]),
        .init(type: .machine, kind: .labMechaTitan, name: "Cluster Titan", title: "자동화 클러스터의 관장",
              supports: [.rocketDroid, .shieldDisk, .goldGuardian, .treadDroid],
              dialogues: ["인가 확인. 방어 프로토콜 온라인.", "부하 시험 통과. 다음 노드를 가동한다.",
                          "장갑의 약점을 찾았군. 이중화 회로를 활성화한다.", "최종 장애 복구 완료. 네 덱을 신뢰한다."]),
        .init(type: .arcane, kind: .stormTengu, name: "Context Oracle", title: "주문 캐시의 관장",
              supports: [.bambooOracle, .forestEnt, .highElfKing, .jadeDrake],
              dialogues: ["문맥을 읽지 못하면 주문은 흩어진다.", "토큰을 아끼고도 마법을 써냈군.",
                          "문맥을 넘어선 기술까지 보여라.", "폭풍이 가라앉았다. 네 주문은 마스터의 것이군."]),
        .init(type: .chaos, kind: .emeraldSquid, name: "Fault Injector", title: "심해 장애실험의 관장",
              supports: [.gothicWraith, .forestTroll, .demonOrb, .scarletCyclops],
              dialogues: ["촉수의 락을 풀지 못하면 여기서 멈춘다.", "장애 하나를 격리했군. 아직 일곱 촉수가 남았다.",
                          "예측하지 못한 실패에도 전열을 유지해라.", "모든 데드락을 해소했군. 복원력을 인정한다."]),
        .init(type: .mascot, kind: .pondFrogKing, name: "Recovery King", title: "회복과 연못의 관장",
              supports: [.azureGelKing, .royalQueen, .forestFairy, .pondKappa],
              dialogues: ["개굴, 팀을 지킬 줄 아는가?", "작은 회복이 끝까지 버티는 힘이지.",
                          "동료가 쓰러져도 다시 전열을 세워보게.", "개굴! 모두가 함께 이겼군. 연못 왕의 훈장을 받게."]),
    ]

    static func leader(for type: BattleType) -> TypeGymLeader {
        all.first { $0.type == type }!
    }

    func team(tier: BadgeTier) -> BattleTeam {
        let policy = TypeGymLeague.difficulty(tier)
        return GymLeader.team(lead: kind, supports: supports, tier: tier,
                              targetOverride: policy.ep, leadVariantOverride: policy.leadVariant,
                              supportVariant: policy.supportVariant)
    }

    func dialogue(stage: Int) -> String { dialogues[min(max(0, stage), dialogues.count - 1)] }
}

/// 지역 마스터 이후의 타입 리그. 뱃지와 지급 이력은 기존 원장에 고유 키로 저장해 복구·재도전 시 유지된다.
@MainActor
enum TypeGymLeague {
    static let championKey = "typeLeague.champion"
    static let badgeCount = BattleType.allCases.count * BadgeTier.allCases.count

    nonisolated static func key(_ type: BattleType, _ tier: BadgeTier) -> String {
        "typeLeague.\(type.rawValue).\(tier.rawValue)"
    }

    nonisolated static func requiredSpecies(_ tier: BadgeTier) -> Int {
        switch tier {
        case .localhost: return 5
        case .dev: return 10
        case .staging: return 15
        case .production: return 20
        }
    }

    nonisolated static func difficulty(_ tier: BadgeTier) -> (ep: Double, leadVariant: Int, supportVariant: Int) {
        switch tier {
        case .localhost: return (68, 1, 0)
        case .dev: return (88, 2, 1)
        case .staging: return (108, 3, 2)
        case .production: return (128, 4, 3)
        }
    }

    nonisolated static func coinReward(_ tier: BadgeTier) -> Int {
        switch tier {
        case .localhost: return 300
        case .dev: return 600
        case .staging: return 1200
        case .production: return 2500
        }
    }

    static let championCoins = 5000
    static let championTickets = 2

    static func isLeagueOpen(_ s: Settings) -> Bool {
        s.grandChampionAt != nil || BadgeRegion.allCases.contains {
            s.masteredRegions.contains($0.rawValue) || BadgeRegistry.isRegionMastered($0, s)
        }
    }

    static func ownedSpecies(_ type: BattleType, settings s: Settings) -> Int {
        s.ownedPets.filter { $0.key.battleType == type && $0.value.count > 0 }.count
    }

    static func isCleared(_ type: BattleType, _ tier: BadgeTier, settings s: Settings) -> Bool {
        s.clearedBadges.contains(key(type, tier))
    }

    static func nextTier(_ type: BattleType, settings s: Settings) -> BadgeTier? {
        BadgeTier.allCases.first { !isCleared(type, $0, settings: s) }
    }

    static func canChallenge(_ type: BattleType, _ tier: BadgeTier, settings s: Settings) -> Bool {
        if isCleared(type, tier, settings: s) { return true }
        return isLeagueOpen(s) && nextTier(type, settings: s) == tier
            && ownedSpecies(type, settings: s) >= requiredSpecies(tier)
    }

    nonisolated static func clearedCount(_ badges: Set<String>) -> Int {
        BattleType.allCases.reduce(0) { count, type in
            count + BadgeTier.allCases.filter { badges.contains(key(type, $0)) }.count
        }
    }

    nonisolated static func clearedTypes(_ badges: Set<String>) -> [BattleType] {
        BattleType.allCases.filter { type in BadgeTier.allCases.contains { badges.contains(key(type, $0)) } }
    }

    static func progress(_ s: Settings) -> (cleared: Int, total: Int) {
        (clearedCount(s.clearedBadges), badgeCount)
    }

    static func combinedProgress(_ s: Settings) -> (cleared: Int, total: Int) {
        let original = BadgeRegistry.totalProgress(s)
        return (original.cleared + clearedCount(s.clearedBadges), original.total + badgeCount)
    }

    static func isChampion(_ s: Settings) -> Bool { clearedCount(s.clearedBadges) == badgeCount }

    /// 도장전은 로컬 전투 기록이다. 공식 서버 아레나 업적에는 영향을 주지 않는다.
    static func recordWin(type: BattleType, tier: BadgeTier, playerTeam: [BattlePetSnapshot]) -> GymOpponent.WinOutcome {
        let s = Settings.shared
        let kinds = playerTeam.map(\.kind)
        guard kinds.count == 5, Set(kinds).count == 5,
              kinds.allSatisfy({ (s.ownedPets[$0]?.count ?? 0) > 0 }),
              canChallenge(type, tier, settings: s) else {
            return .init(coins: 0, premiumTickets: 0)
        }
        let badgeKey = key(type, tier)
        let wasChampion = isChampion(s)
        var coins = 0
        var tickets = 0
        if s.clearedBadges.insert(badgeKey).inserted {
            RecapLog.record(RecapEvent(at: Date(), kind: .gymBadge, detail: badgeKey))
            if !s.creditedBadgeRewards.contains(badgeKey) {
                let reward = coinReward(tier)
                CoinLedger.shared.creditBonus(reward, reason: "badge.\(badgeKey)")
                s.creditedBadgeRewards.insert(badgeKey)
                coins += reward
                if tier == .production {
                    s.premiumTickets += 1
                    tickets += 1
                }
            }
            // 마지막 뱃지를 최초 획득한 경우에만 지급한다. masteredRegions는 백업에 포함된다.
            if !wasChampion, isChampion(s), s.masteredRegions.insert(championKey).inserted {
                CoinLedger.shared.creditBonus(championCoins, reason: "badge.\(championKey)")
                s.premiumTickets += championTickets
                coins += championCoins
                tickets += championTickets
            }
        }
        var titles: [CardTitle] = []
        if !wasChampion, isChampion(s) { titles.append(.typeLeagueChampion) }
        for tactic in TypeLeagueTactic.allCases where tactic.qualifies(type: type, tier: tier, kinds: kinds) {
            if s.ownedTitles.insert(tactic.title.rawValue).inserted {
                titles.append(tactic.title)
            }
        }
        return .init(coins: coins, premiumTickets: tickets, newTitles: titles)
    }
}

enum TypeLeagueTactic: CaseIterable {
    case mixed, mono, underdog

    var title: CardTitle {
        switch self {
        case .mixed: return .leagueMixedDeck
        case .mono: return .leagueMonoDeck
        case .underdog: return .leagueUnderdog
        }
    }

    var condition: String {
        switch self {
        case .mixed: return "서로 다른 5개 타입으로 타입 리그 production 관장 격파"
        case .mono: return "관장과 같은 타입의 펫 5종으로 production 관장 격파"
        case .underdog: return "Common·Rare 펫 5종으로 타입 리그 staging 이상 관장 격파"
        }
    }

    func qualifies(type: BattleType, tier: BadgeTier, kinds: [PetKind]) -> Bool {
        guard kinds.count == 5, Set(kinds).count == 5 else { return false }
        switch self {
        case .mixed: return tier == .production && Set(kinds.map(\.battleType)).count == 5
        case .mono: return tier == .production && kinds.allSatisfy { $0.battleType == type }
        case .underdog:
            return tier >= .staging && kinds.allSatisfy {
                guard let rarity = PetKind.rarityFor($0) else { return false }
                return rarity == .common || rarity == .rare
            }
        }
    }
}
