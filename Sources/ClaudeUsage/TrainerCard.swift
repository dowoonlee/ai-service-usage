import Foundation
import SwiftUI

/// 트레이너 카드 customization 상태. Report 탭의 메인 데이터 모델.
///
/// 4 레이어로 구성:
///   1. **Avatar** — 보유 펫 + variant
///   2. **Background** — PetTheme 또는 컴플리트한 컬렉션 색
///   3. **Frame** — 외곽 장식 (도장 진척 자동 unlock)
///   4. **Title** — 칭호 (코인/도장/컬렉션 자동 + 일부 코인 구매)
/// + **Accessory** — 펫 sprite 위 layer (가챠/구매 인벤토리)
/// + **Layout** — 정렬 옵션 (avatar 위치, 표시 토글)
struct TrainerCard: Codable, Hashable {
    var avatar: PetSelection
    var background: TrainerBackground
    var frame: CardFrame
    var title: CardTitle
    /// nil이면 액세서리 미착용.
    var accessory: CardAccessory?
    /// 액세서리 위치·크기 transform. drag/slider로 사용자가 직접 조정. nil이면 `.default`.
    /// Codable 호환성을 위해 Optional — 기존(v0.7.0/v0.7.1) 영속화 카드에 이 필드가
    /// 없어도 누락(nil)로 decode 가능. 호출 측은 `?? .default`로 fallback.
    var accessoryTransform: AccessoryTransform?
    var layout: CardLayout

    /// 사용자 의도에 따른 effective transform — nil이면 default.
    var effectiveAccessoryTransform: AccessoryTransform {
        accessoryTransform ?? .default
    }

    static let `default` = TrainerCard(
        avatar: PetSelection(kind: .fox, variant: 0),
        background: .theme(.grassland),
        frame: .none,
        title: .newcomer,
        accessory: nil,
        accessoryTransform: nil,
        layout: CardLayout()
    )
}

/// 액세서리 transform — 펫 sprite 기준 상대 offset + scale.
/// 기본값(0, -32, 1.0)은 펫 머리 위 중앙 + 50px 사이즈에 해당 (이전 hardcoded와 동일).
/// `Codable` decoding 시 누락 필드는 default로 fallback (Swift 기본 동작 X — 모든 필드
/// 명시적 default value로 처리).
struct AccessoryTransform: Codable, Hashable {
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = -32
    var scale: CGFloat = 1.0

    static let `default` = AccessoryTransform()

    /// drag/scale 한계 — 펫(110px) 영역을 너무 벗어나지 않도록 clamp용.
    static let offsetLimit: CGFloat = 80
    static let scaleRange: ClosedRange<CGFloat> = 0.4...2.5
}

/// 카드 배경 — PetTheme 4개 + 컴플리트한 컬렉션 11색까지 unlock 가능.
enum TrainerBackground: Codable, Hashable {
    case theme(PetTheme)
    case collection(String)  // PetCollection.rawValue

    /// 자동 unlock — 컴플리트한 컬렉션의 색은 즉시 사용 가능.
    /// PetTheme 4개는 기본 unlock, collection 색은 컬렉션 컴플리트로 unlock.
    @MainActor
    static func unlocked(in s: Settings) -> [TrainerBackground] {
        // 시즌 한정 테마는 시즌 중이거나 구매했을 때만 — 카드 배경으로 1년 내내 새면 "한정"이 아니다.
        var out: [TrainerBackground] = PetTheme.allCases
            .filter { s.shopVisible($0, owned: s.ownedThemes.contains($0.rawValue)) }
            .map { .theme($0) }
        for c in PetCollection.allCases where s.completedCollections.contains(c.rawValue) {
            out.append(.collection(c.rawValue))
        }
        return out
    }

    var displayName: String {
        switch self {
        case .theme(let t):       return t.displayName
        case .collection(let r):  return PetCollection(rawValue: r)?.displayName ?? r
        }
    }

    @MainActor
    var fillTopColor: Color {
        switch self {
        case .theme(let t):       return t.topColor
        case .collection(let r):  return PetCollection(rawValue: r)?.accentColor ?? .gray
        }
    }

    @MainActor
    var fillBottomColor: Color {
        switch self {
        case .theme(let t):       return t.bottomColor
        case .collection(let r):  return (PetCollection(rawValue: r)?.accentColor ?? .gray).opacity(0.6)
        }
    }
}

/// 카드 외곽 프레임 — 4단계 자동 unlock. 도장·컬렉션 진척에 비례.
enum CardFrame: String, CaseIterable, Codable, Hashable {
    case none
    case bronze       // 도장 4뱃지
    case silver       // 도장 8뱃지
    case gold         // 본토 챔피언 뱃지
    case sparkle      // 모든 컬렉션 컴플리트
    case grandmaster  // 그랜드 챔피언 (본토+클라우드 전 대륙 정복)

    var displayName: String {
        switch self {
        case .none:        return "기본"
        case .bronze:      return "Bronze"
        case .silver:      return "Silver"
        case .gold:        return "Gold"
        case .sparkle:     return "Sparkle"
        case .grandmaster: return "Grandmaster"
        }
    }

    var color: Color {
        switch self {
        case .none:        return .secondary.opacity(0.5)
        case .bronze:      return Color(red: 0.72, green: 0.45, blue: 0.20)
        case .silver:      return Color(red: 0.75, green: 0.75, blue: 0.78)
        case .gold:        return Color(red: 1.00, green: 0.78, blue: 0.00)
        case .sparkle:     return Color(red: 0.85, green: 0.30, blue: 0.85)
        case .grandmaster: return Color(red: 0.25, green: 0.85, blue: 1.00)   // 프리즘 아쿠아 — 최상위
        }
    }

    /// 외곽선 두께. tier 올라갈수록 두꺼움.
    var lineWidth: CGFloat {
        switch self {
        case .none: return 1
        case .bronze: return 2
        case .silver: return 2.5
        case .gold: return 3
        case .sparkle: return 3.5
        case .grandmaster: return 4
        }
    }

    /// 최상위 프레임 — 카드 렌더에서 glow 추가(sparkle과 동급 연출).
    var hasGlow: Bool { self == .sparkle || self == .grandmaster }

    /// 호버 popover에 노출할 unlock 조건.
    var unlockDescription: String {
        switch self {
        case .none:        return "기본 프레임 — 별도 조건 없음"
        case .bronze:      return "도장 4뱃지 클리어 시 unlock"
        case .silver:      return "도장 8뱃지 클리어 시 unlock"
        case .gold:        return "본토 챔피언 뱃지 획득 시 unlock"
        case .sparkle:     return "기존 19개 컬렉션 모두 완성 시 unlock"
        case .grandmaster: return "그랜드 챔피언 — 본토·클라우드 전 도장 정복 시 unlock"
        }
    }

    @MainActor
    static func unlocked(in s: Settings) -> Set<CardFrame> {
        var set: Set<CardFrame> = [.none]
        let cleared = BadgeRegistry.allBadges.filter { s.clearedBadges.contains($0.key) }.count
        if cleared >= 4  { set.insert(.bronze) }
        if cleared >= 8  { set.insert(.silver) }
        if s.championBadgeEarnedAt != nil { set.insert(.gold) }
        if PetCollection.legacyCollections.allSatisfy({ s.completedCollections.contains($0.rawValue) }) {
            set.insert(.sparkle)
        }
        if s.grandChampionAt != nil { set.insert(.grandmaster) }
        return set
    }
}

/// 칭호 — 텍스트만. 진행도 자동 unlock 25개 + 코인 구매 13개 = 총 38개.
/// dev 자조 밈 + 게임 진행도 호칭이 섞인 톤. 사용자가 카드에 자랑하고 싶은 정체성 표현.
enum CardTitle: String, CaseIterable, Codable, Hashable {
    // ── 자동 unlock — 시작/기본 ──
    case newcomer                  // 시작 칭호 (항상 unlock)

    // ── 자동 unlock — 가챠 진행 ──
    case firstPull                 // 가챠 1회
    case pullAddict                // 가챠 100회
    case pullMaster                // 가챠 500회

    // ── 자동 unlock — 코인 누적 ──
    case coiner100                 // 누적 100
    case coiner1k                  // 누적 1,000
    case coiner10k                 // 누적 10,000
    case coiner100k                // 누적 100,000

    // ── 자동 unlock — 펫 도감 ──
    case petFriend15               // 15종 보유
    case petCollector40            // 40종 보유
    case petDexMaster              // 기존 195종 보유
    case expansionScout            // 신규 확장 펫 15종 보유
    case expansionCollector        // 신규 6개 컬렉션 완성
    case expandedDexMaster         // 1차 확장까지 253종 보유
    case secondWaveScout           // 2차 확장 펫 15종 보유
    case secondWaveCollector       // 2차 확장 6개 컬렉션 완성
    case universalDexMaster        // 전체 도감 완성
    case sixTypeMythic              // 6타입의 Mythic 1종 이상 보유
    case sixTypeElite              // 6타입의 Legendary+ 펫 보유
    case petCollector100, petCollector150, petCollector200, petCollector250
    case collectionCollector25, collectionCollector31
    case rainbowCollector5, rainbowCollector15, rainbowCollector30
    case mythicCollector7, mythicCollector14
    case typeLeagueChampion, leagueMixedDeck, leagueMonoDeck, leagueUnderdog
    case variantHunter             // 이로치 1+ 보유한 종 1개 이상
    case variantMaster             // 이로치 모두(3종) 보유한 종 1개 이상

    // ── 자동 unlock — 컬렉션 셋 ──
    case collector1                // 셋 1개
    case collector5                // 셋 5개
    case collectorAll              // 11 셋 전부

    // ── 자동 unlock — 도장 ──
    case fourBadges                // 도장 4뱃지
    case eightBadges               // 도장 8뱃지
    case champion                  // 본토 챔피언 뱃지
    case cloudChampion             // 클라우드 제도 챔피언
    case grandChampion             // 본토+클라우드 전 대륙 정복
    case stagingLead               // production tier 4개 클리어
    case prodOwner                 // 모든(가능한) production tier 클리어

    // ── 자동 unlock — Wellness ──
    case wellnessGuru              // 응답 50
    case wellnessLegend            // 응답 200

    // ── 자동 unlock — 사용 기간 ──
    case dayOneBeliever            // 첫 적립 7일+
    case veteran                   // 30일+
    case longHauler                // 90일+

    // ── 자동 unlock — 아레나 ──
    // 기획의 "10연승" 칭호는 레이팅·랭킹 칭호로 대체 확정(#166) — 연승 트래킹은 서버 pvp_matches
    // 히스토리 계산이 필요해 저우선 명명 정리 범위를 넘고, 아래 3개가 실력 지표를 이미 커버한다.
    case arenaRookie               // 아레나 첫 승리
    case arenaChallenger           // 레이팅 1200 도달
    case arenaChampion             // 아레나 랭킹 1위 도달
    case manualCommander, manualTypeExpert, manualSwitcher, manualPlanner
    case manualReserve, manualDual, manualComeback, manualSupport

    // ── 자동 unlock — Vibe / OSS ──
    case vibeCoder                 // Claude+Cursor 5,000
    case vibeMaster                // Claude+Cursor 25,000
    case openSourceContributor     // PR 1+
    case openSourceVeteran         // PR 5+

    // ── 코인 구매 (dev 자조 밈) ──
    case worksOnMyMachine          // 1,000
    case fourOhFour                // 800
    case caffeineAddict            // 1,500
    case midnightHacker            // 1,500
    case rubberDuck                // 1,500
    case forcePusher               // 2,000
    case tabsNotSpaces             // 800
    case spacesNotTabs             // 800
    case vimConvert                // 1,000
    case stackOverflowHero         // 1,500
    case shippedItToProd           // 2,500
    case tenXEngineer              // 5,000
    case ceoOfVibes                // 10,000

    // ── 12월 시즌 (season: .xmas) — case 삭제 금지 ──
    case codedOnChristmas          // 자동: 12/25 사용 이벤트 1건 (seasonalFlags "codedOn:<yyyy>-12-25")
    case freezeViolator            // 코인 1,500 (12월 한정 노출)
    case decemberFinisher          // 자동: 12월 일일 보상 20/24 수령 (claimedGrants "advent-<yyyy>-12-DD" ≥ 20)
    case snowDeployer              // 자동: 겨울 관장 production 격파 (seasonalFlags "boss:xmas-<yyyy>:production")
    // ── 연말연시 시즌 (season: .newYear) — case 삭제 금지 ──
    case newYearFirstDay           // 자동: 1/1 사용 이벤트 1건 (seasonalFlags "codedOn:<yyyy>-01-01")

    var displayName: String {
        switch self {
        // 자동 unlock
        case .newcomer:              return "신입 트레이너"
        case .firstPull:             return "첫 뽑기"
        case .pullAddict:            return "가챠 중독자"
        case .pullMaster:            return "가챠 마스터"
        case .coiner100:             return "동전 수집가"
        case .coiner1k:              return "코인 마스터"
        case .coiner10k:             return "코인 갑부"
        case .coiner100k:            return "코인 재벌"
        case .petFriend15:           return "펫 친구"
        case .petCollector40:        return "펫 수집가"
        case .petDexMaster:          return "펫 도감 마스터"
        case .expansionScout:        return "신규 월드 탐험가"
        case .expansionCollector:    return "확장 컬렉션 마스터"
        case .expandedDexMaster:     return "대도감 그랜드 마스터"
        case .secondWaveScout:       return "두 번째 항해자"
        case .secondWaveCollector:   return "새로운 영역의 수집가"
        case .universalDexMaster:    return "전종 도감 정복자"
        case .sixTypeMythic:          return "육각형 신화 수집가"
        case .sixTypeElite:          return "육각형 덱 설계자"
        case .petCollector100:       return "백종 수집가"
        case .petCollector150:       return "도감 탐험대장"
        case .petCollector200:       return "이백의 동료"
        case .petCollector250:       return "도감 연구소장"
        case .collectionCollector25: return "컬렉션 아카이비스트"
        case .collectionCollector31: return "컬렉션 올클리어"
        case .rainbowCollector5:     return "레인보우 파티"
        case .rainbowCollector15:    return "프리즘 트레이너"
        case .rainbowCollector30:    return "무지개 수집 거장"
        case .mythicCollector7:      return "신화 수집가"
        case .mythicCollector14:     return "열네 신화의 수호자"
        case .typeLeagueChampion:    return "타입 리그 챔피언"
        case .leagueMixedDeck:       return "오색 전술가"
        case .leagueMonoDeck:        return "타입의 정점"
        case .leagueUnderdog:        return "언더독 지휘관"
        case .variantHunter:         return "이로치 헌터"
        case .variantMaster:         return "이로치 마스터"
        case .collector1:            return "셋 헌터"
        case .collector5:            return "수집가"
        case .collectorAll:          return "도감 마스터"
        case .fourBadges:            return "4뱃지 도전자"
        case .eightBadges:           return "8뱃지 트레이너"
        case .champion:              return "본토 챔피언"
        case .cloudChampion:         return "클라우드 챔피언"
        case .grandChampion:         return "그랜드 챔피언"
        case .stagingLead:           return "Staging Lead"
        case .prodOwner:             return "Prod Owner"
        case .wellnessGuru:          return "Wellness Guru"
        case .wellnessLegend:        return "Wellness Legend"
        case .dayOneBeliever:        return "Day One"
        case .veteran:               return "Veteran"
        case .longHauler:            return "Long Hauler"
        case .arenaRookie:           return "아레나 루키"
        case .arenaChallenger:       return "아레나 도전자"
        case .arenaChampion:         return "아레나 챔피언"
        case .manualCommander:       return ManualAchievement.firstCommand.rewardName
        case .manualTypeExpert:      return ManualAchievement.typeExpert.rewardName
        case .manualSwitcher:        return ManualAchievement.switchCounter.rewardName
        case .manualPlanner:         return ManualAchievement.speedPlanner.rewardName
        case .manualReserve:         return ManualAchievement.ultimateReserve.rewardName
        case .manualDual:            return ManualAchievement.dualUltimate.rewardName
        case .manualComeback:        return ManualAchievement.lastStand.rewardName
        case .manualSupport:         return ManualAchievement.teamRecovery.rewardName
        case .vibeCoder:             return "Vibe Coder"
        case .vibeMaster:            return "Vibe Master"
        case .openSourceContributor: return "Open Source"
        case .openSourceVeteran:     return "OSS Veteran"
        // 구매 (dev 자조 밈)
        case .worksOnMyMachine:      return "Works On My Machine"
        case .fourOhFour:            return "404 Not Found"
        case .caffeineAddict:        return "Caffeine Addict"
        case .midnightHacker:        return "Midnight Hacker"
        case .rubberDuck:            return "Rubber Duck Whisperer"
        case .forcePusher:           return "Force Pusher"
        case .tabsNotSpaces:         return "Tabs Not Spaces"
        case .spacesNotTabs:         return "Spaces Not Tabs"
        case .vimConvert:            return "Vim Convert"
        case .stackOverflowHero:     return "Stack Overflow Hero"
        case .shippedItToProd:       return "Shipped It To Prod"
        case .tenXEngineer:          return "10x Engineer"
        case .ceoOfVibes:            return "CEO of Vibes"
        case .codedOnChristmas:      return "크리스마스에도 코딩함"
        case .freezeViolator:        return "연말 배포 freeze 위반"
        case .decemberFinisher:      return "12월 완주"
        case .snowDeployer:          return "눈길 배포 성공"
        case .newYearFirstDay:       return "새해 첫날에도 출근함"
        }
    }

    /// 호버 popover에 노출할 unlock 조건 문구.
    var unlockDescription: String {
        switch self {
        case .newcomer:              return "기본 칭호"
        case .firstPull:             return "가챠 1회 성공"
        case .pullAddict:            return "가챠 100회"
        case .pullMaster:            return "가챠 500회"
        case .coiner100:             return "누적 적립 100 coin"
        case .coiner1k:              return "누적 적립 1,000 coin"
        case .coiner10k:             return "누적 적립 10,000 coin"
        case .coiner100k:            return "누적 적립 100,000 coin"
        case .petFriend15:           return "펫 15종 보유"
        case .petCollector40:        return "펫 40종 보유"
        case .petDexMaster:          return "기존 195종 펫 모두 보유"
        case .expansionScout:        return "신규 컬렉션 펫 15종 보유"
        case .expansionCollector:    return "신규 6개 컬렉션 모두 완성"
        case .expandedDexMaster:     return "1차 확장까지 253종 모두 보유"
        case .secondWaveScout:       return "2차 확장 펫 15종 보유"
        case .secondWaveCollector:   return "2차 확장 컬렉션 6개 모두 완성"
        case .universalDexMaster:    return "전체 펫 \(PetKind.allCases.count)종 모두 보유"
        case .sixTypeMythic:          return "6가지 배틀 타입마다 Mythic 펫 1종 이상 보유"
        case .sixTypeElite:          return "6가지 배틀 타입마다 Legendary 이상 펫 1종 보유"
        case .petCollector100, .petCollector150, .petCollector200, .petCollector250,
             .collectionCollector25, .collectionCollector31,
             .rainbowCollector5, .rainbowCollector15, .rainbowCollector30,
             .mythicCollector7, .mythicCollector14:
            return CollectionMilestone.forTitle(self)?.condition ?? ""
        case .typeLeagueChampion:    return "6타입 도장 리그 24개 뱃지 모두 획득"
        case .leagueMixedDeck:       return TypeLeagueTactic.mixed.condition
        case .leagueMonoDeck:        return TypeLeagueTactic.mono.condition
        case .leagueUnderdog:        return TypeLeagueTactic.underdog.condition
        case .variantHunter:         return "이로치 1마리 이상 unlock"
        case .variantMaster:         return "한 종의 이로치 풀세트 (variant 0/1/2/3)"
        case .collector1:            return "컬렉션 셋 1개 컴플리트"
        case .collector5:            return "컬렉션 셋 5개 컴플리트"
        case .collectorAll:          return "기존 19개 컬렉션 모두 완성"
        case .fourBadges:            return "도장 4뱃지 클리어"
        case .eightBadges:           return "도장 8뱃지 클리어"
        case .champion:              return "본토 챔피언 뱃지 획득 (본토 전 도장 정복)"
        case .cloudChampion:         return "클라우드 제도 전 도장 정복"
        case .grandChampion:         return "본토·클라우드 전 도장 정복 (그랜드 마스터)"
        case .stagingLead:           return "production tier 도장 4개 클리어"
        case .prodOwner:             return "가능한 모든 production tier 도장 클리어"
        case .wellnessGuru:          return "Wellness 응답 50회"
        case .wellnessLegend:        return "Wellness 응답 200회"
        case .dayOneBeliever:        return "첫 적립 후 7일 경과"
        case .veteran:               return "첫 적립 후 30일 경과"
        case .longHauler:            return "첫 적립 후 90일 경과"
        case .arenaRookie:           return "아레나 첫 승리"
        case .arenaChallenger:       return "아레나 레이팅 1200 도달"
        case .arenaChampion:         return "아레나 랭킹 1위 도달"
        case .manualCommander, .manualTypeExpert, .manualSwitcher, .manualPlanner,
             .manualReserve, .manualDual, .manualComeback, .manualSupport:
            return "공식 전투 업적 · \(ManualAchievement.forTitle(self)?.condition ?? "")"
        case .vibeCoder:             return "Claude+Cursor 누적 코인 5,000"
        case .vibeMaster:            return "Claude+Cursor 누적 코인 25,000"
        case .openSourceContributor: return "GitHub 머지 PR 1개 이상"
        case .openSourceVeteran:     return "GitHub 머지 PR 5개 이상"
        // 구매 칭호
        case .worksOnMyMachine:      return "1,000 coin · \"내 컴퓨터선 됐어요\""
        case .fourOhFour:            return "800 coin · 칭호를 찾을 수 없습니다"
        case .caffeineAddict:        return "1,500 coin · 카페인이 곧 코드"
        case .midnightHacker:        return "1,500 coin · 새벽 3시의 영감"
        case .rubberDuck:            return "1,500 coin · 러버덕에게 설명하면 풀림"
        case .forcePusher:           return "2,000 coin · git push -f origin main"
        case .tabsNotSpaces:         return "800 coin · 탭이 정의이며 진리"
        case .spacesNotTabs:         return "800 coin · 스페이스가 옳다"
        case .vimConvert:            return "1,000 coin · :wq로 살아나가는 법"
        case .stackOverflowHero:     return "1,500 coin · 답변 reputation 10k+"
        case .shippedItToProd:       return "2,500 coin · 금요일 오후 5시"
        case .tenXEngineer:          return "5,000 coin · 모두가 부르는 그 사람"
        case .ceoOfVibes:            return "10,000 coin · 회사를 차렸다"
        case .codedOnChristmas:      return "12월 25일에 AI 사용 기록이 있으면"
        case .freezeViolator:        return "1,500 coin · 겨울 한정 · 그래도 배포함"
        case .decemberFinisher:      return "12월 1~24일 중 20일 이상 보상 수령"
        case .snowDeployer:          return "겨울 관장 production 격파"
        case .newYearFirstDay:       return "1월 1일에 AI 사용 기록이 있으면"
        }
    }

    /// 코인 구매 가격. nil이면 자동 unlock 전용.
    var purchasePrice: Int? {
        switch self {
        case .fourOhFour, .tabsNotSpaces, .spacesNotTabs:                  return 800
        case .worksOnMyMachine, .vimConvert:                               return 1000
        case .caffeineAddict, .midnightHacker, .rubberDuck,
             .stackOverflowHero:                                           return 1500
        case .forcePusher:                                                 return 2000
        case .shippedItToProd:                                             return 2500
        case .tenXEngineer:                                                return 5000
        case .ceoOfVibes:                                                  return 10000
        case .freezeViolator:                                              return 1500
        default: return nil
        }
    }

    /// 시즌 한정 칭호 — 자동 해금이든 구매든 "12월에만 상점/목록에 보임". 해금된 뒤엔 영구.
    var season: Season.Kind? {
        switch self {
        case .codedOnChristmas, .freezeViolator, .decemberFinisher, .snowDeployer: return .xmas
        case .newYearFirstDay: return .newYear
        default: return nil
        }
    }

    /// 12월 완주 기준(일). 서버 `ADVENT.completeThreshold`와 같은 값 — 서버 complete grant와 독립적으로
    /// 로컬 판정해 전달 지연에 안전하다.
    static let decemberFinisherThreshold = 20

    /// `claimedGrants`에서 연도별 일일 보상 행을 세어 어느 해든 임계값 이상이면 true.
    nonisolated static func hasDecemberFinish(claimedGrants: Set<String>) -> Bool {
        var byYear: [String: Int] = [:]
        for key in claimedGrants where key.hasPrefix("advent-") {
            // advent-<yyyy>-12-<DD>
            let parts = key.split(separator: "-")
            guard parts.count == 4, parts[2] == "12", Int(parts[3]) != nil else { continue }
            byYear[String(parts[1]), default: 0] += 1
        }
        return byYear.values.contains { $0 >= decemberFinisherThreshold }
    }

    @MainActor
    static func unlocked(in s: Settings) -> Set<CardTitle> {
        var set: Set<CardTitle> = [.newcomer]

        // ── 가챠 진행 ──
        let pulls = s.ownedPets.values.reduce(0) { $0 + $1.count }
        if pulls >= 1   { set.insert(.firstPull) }
        if pulls >= 100 { set.insert(.pullAddict) }
        if pulls >= 500 { set.insert(.pullMaster) }

        // ── 코인 누적 ──
        if s.coinsTotalEarned >= 100     { set.insert(.coiner100) }
        if s.coinsTotalEarned >= 1000    { set.insert(.coiner1k) }
        if s.coinsTotalEarned >= 10000   { set.insert(.coiner10k) }
        if s.coinsTotalEarned >= 100000  { set.insert(.coiner100k) }

        // ── 펫 도감 ──
        let petKindsOwned = s.ownedPets.count
        if petKindsOwned >= 15 { set.insert(.petFriend15) }
        if petKindsOwned >= 40 { set.insert(.petCollector40) }
        let previousKinds = PetCollection.legacyCollections.flatMap(\.members)
        if previousKinds.allSatisfy({ s.ownedPets[$0] != nil }) { set.insert(.petDexMaster) }
        let expansionKinds = PetCollection.expansionCollections.flatMap(\.members)
        if expansionKinds.filter({ s.ownedPets[$0] != nil }).count >= 15 { set.insert(.expansionScout) }
        if PetCollection.expansionCollections.allSatisfy({ s.completedCollections.contains($0.rawValue) }) {
            set.insert(.expansionCollector)
        }
        if (previousKinds + expansionKinds).allSatisfy({ s.ownedPets[$0] != nil }) {
            set.insert(.expandedDexMaster)
        }
        let secondExpansionKinds = PetCollection.secondExpansionCollections.flatMap(\.members)
        if secondExpansionKinds.filter({ s.ownedPets[$0] != nil }).count >= 15 { set.insert(.secondWaveScout) }
        if PetCollection.secondExpansionCollections.allSatisfy({ s.completedCollections.contains($0.rawValue) }) {
            set.insert(.secondWaveCollector)
        }
        if PetKind.allCases.allSatisfy({ s.ownedPets[$0] != nil }) { set.insert(.universalDexMaster) }
        let mythicTypes = Set(s.ownedPets.keys.filter { PetKind.rarityFor($0) == .mythic }.map(\.battleType))
        if mythicTypes.count == BattleType.allCases.count { set.insert(.sixTypeMythic) }
        let eliteTypes = Set(s.ownedPets.keys.compactMap { kind -> BattleType? in
            guard let rarity = PetKind.rarityFor(kind), rarity == .legendary || rarity == .mythic else { return nil }
            return kind.battleType
        })
        if eliteTypes.count == BattleType.allCases.count { set.insert(.sixTypeElite) }
        let hasAnyVariant = s.ownedPets.values.contains { !$0.unlockedVariants.intersection([1, 2, 3]).isEmpty }
        if hasAnyVariant { set.insert(.variantHunter) }
        let hasAllVariants = s.ownedPets.values.contains { $0.unlockedVariants.isSuperset(of: [0, 1, 2, 3]) }
        if hasAllVariants { set.insert(.variantMaster) }

        // ── 컬렉션 셋 ──
        if s.completedCollections.count >= 1 { set.insert(.collector1) }
        if s.completedCollections.count >= 5 { set.insert(.collector5) }
        if PetCollection.legacyCollections.allSatisfy({ s.completedCollections.contains($0.rawValue) }) {
            set.insert(.collectorAll)
        }

        for milestone in CollectionMilestone.all where milestone.metric.count(s) >= milestone.target {
            set.insert(milestone.title)
        }
        if TypeGymLeague.isChampion(s) { set.insert(.typeLeagueChampion) }

        // ── 기존 도장 ──
        let cleared = BadgeRegistry.allBadges.filter { s.clearedBadges.contains($0.key) }.count
        if cleared >= 4 { set.insert(.fourBadges) }
        if cleared >= 8 { set.insert(.eightBadges) }
        if s.championBadgeEarnedAt != nil { set.insert(.champion) }
        if s.cloudChampionAt != nil { set.insert(.cloudChampion) }
        if s.grandChampionAt != nil { set.insert(.grandChampion) }
        // production tier 단계 칭호.
        let prodCleared = BadgeRegistry.allBadges.filter { $0.tier == .production && s.clearedBadges.contains($0.key) }.count
        if prodCleared >= 4 { set.insert(.stagingLead) }
        if BadgeCategory.allCases.filter({ $0.isAvailable(s) })
            .allSatisfy({ s.clearedBadges.contains("\($0.rawValue).production") }) {
            set.insert(.prodOwner)
        }

        // ── Wellness ──
        if s.wellnessRespondedCount >= 50  { set.insert(.wellnessGuru) }
        if s.wellnessRespondedCount >= 200 { set.insert(.wellnessLegend) }

        // ── 사용 기간 (firstCreditedAt 기준) ──
        if let first = s.firstCreditedAt {
            let days = Calendar.current.dateComponents([.day], from: first, to: Date()).day ?? 0
            if days >= 7  { set.insert(.dayOneBeliever) }
            if days >= 30 { set.insert(.veteran) }
            if days >= 90 { set.insert(.longHauler) }
        }

        // ── 아레나 ──
        if s.pvpWinsCache >= 1     { set.insert(.arenaRookie) }
        if s.pvpBestRating >= 1200 { set.insert(.arenaChallenger) }
        if s.pvpBestRank == 1      { set.insert(.arenaChampion) }
        let manual = ManualAchievementStore.shared.progress(owner: s.rankingDeviceID)
        for achievement in ManualAchievement.allCases where manual.contains(achievement) {
            set.insert(achievement.rewardTitle)
        }

        // ── Vibe / OSS ──
        let vibe = s.claudeCoinsEarned + s.cursorCoinsEarned
        if vibe >= 5000  { set.insert(.vibeCoder) }
        if vibe >= 25000 { set.insert(.vibeMaster) }
        if !s.creditedPRNumbers.isEmpty { set.insert(.openSourceContributor) }
        if s.creditedPRNumbers.count >= 5 { set.insert(.openSourceVeteran) }

        // ── 시즌 자동 칭호 (seasonalFlags — 연도 키라 어느 해든 한 번이면 됨) ──
        if s.seasonalFlags.contains(where: { $0.hasPrefix("codedOn:") && $0.hasSuffix("-12-25") }) {
            set.insert(.codedOnChristmas)
        }
        if s.seasonalFlags.contains(where: { $0.hasPrefix("codedOn:") && $0.hasSuffix("-01-01") }) {
            set.insert(.newYearFirstDay)
        }
        if hasDecemberFinish(claimedGrants: s.claimedGrants) { set.insert(.decemberFinisher) }
        if s.seasonalFlags.contains(where: { $0.hasPrefix("boss:xmas-") && $0.hasSuffix(":production") }) {
            set.insert(.snowDeployer)
        }

        // ── 코인 구매 칭호 (인벤토리에서 합산) ──
        for raw in s.ownedTitles {
            if let t = CardTitle(rawValue: raw) { set.insert(t) }
        }
        return set
    }
}

/// 액세서리 — 트레이너 카드의 펫 sprite 위 layer로 합성. 가챠/구매로 인벤토리에 추가.
///
/// `resourceName`이 가리키는 PNG가 `Resources/trainer-accessories/`에 있으면 그 sprite 사용,
/// 없으면 SF Symbol fallback (`fallbackSymbol`)으로 즉시 가시화. 추후 픽셀 sprite 자원이
/// 추가되면 자동 swap — 시스템 자체는 자원 유무와 무관하게 동작.
/// case 이름은 displayName/fallback symbol과 일관되도록 변경(`tshirt`, `gift`)했지만
/// rawValue는 v0.7.0/v0.7.1 사용자의 `ownedAccessories` 영속 데이터 호환을 위해 옛값
/// (`"scarf"`, `"ribbon"`) 그대로 유지. 결과: 코드 가독성 + 인벤토리 보존 둘 다 만족.
enum CardAccessory: String, CaseIterable, Codable, Hashable {
    case strawHat
    case glasses
    case crown
    case tshirt = "scarf"      // rawValue는 v0.7.0 호환
    case halo
    case mask
    case gift = "ribbon"        // rawValue는 v0.7.0 호환
    case headphones
    // ── 12월 한정 (season: .xmas) — 상점 노출만 시즌 중, 보유는 영구. case 삭제 금지.
    case santaHat
    case antlers
    case muffler                // "scarf"는 tshirt가 점유(v0.7.0 호환) — 쓰면 PNG 이름이 충돌한다

    var displayName: String {
        switch self {
        case .strawHat:   return "밀짚 모자"
        case .glasses:    return "안경"
        case .crown:      return "왕관"
        case .tshirt:     return "티셔츠"
        case .halo:       return "후광"
        case .mask:       return "마스크"
        case .gift:       return "선물"
        case .headphones: return "헤드폰"
        case .santaHat:   return "산타 모자"
        case .antlers:    return "사슴뿔"
        case .muffler:    return "목도리"
        }
    }

    /// PNG 파일명(확장자 제외). `Resources/trainer-accessories/<name>.png`.
    var resourceName: String { "accessory_\(rawValue)" }

    /// PNG 자원이 없을 때 fallback으로 표시할 SF Symbol.
    /// 시스템이 자원 유무와 무관하게 즉시 동작하도록 함 — 자원 추가는 incremental.
    var fallbackSymbol: String {
        switch self {
        case .strawHat:   return "graduationcap.fill"
        case .glasses:    return "eyeglasses"
        case .crown:      return "crown.fill"
        case .tshirt:     return "tshirt.fill"
        case .halo:       return "circle.dashed"
        case .mask:       return "theatermasks.fill"
        case .gift:       return "gift.fill"
        case .headphones: return "headphones"
        case .santaHat:   return "snowflake"
        case .antlers:    return "leaf.fill"
        case .muffler:    return "wind"
        }
    }

    /// 코인 직접 구매 가격. 가챠 풀과 별도 — 사용자가 원하는 것만 살 수 있게.
    var price: Int {
        switch self {
        case .strawHat, .glasses, .tshirt: return 800
        case .gift, .mask, .headphones:    return 1500
        case .crown, .halo:                return 3000
        // 한정은 같은 등급의 상시 아이템과 같은 가격 — 희소성은 시간이 만든다.
        case .santaHat, .antlers:          return 800
        case .muffler:                     return 1500
        }
    }
}

extension CardTitle: SeasonalItem {}

extension CardAccessory: SeasonalItem {
    var season: Season.Kind? {
        switch self {
        case .santaHat, .antlers, .muffler: return .xmas
        default: return nil
        }
    }
}

/// 카드 정렬 옵션 — 사용자가 자유롭게 조정.
struct CardLayout: Codable, Hashable {
    var avatarPosition: AvatarPosition = .left
    var showBadges: Bool = true
    var showCollections: Bool = true
    var showStats: Bool = true

    enum AvatarPosition: String, Codable, CaseIterable, Hashable {
        case left, center, right

        var displayName: String {
            switch self {
            case .left:   return "왼쪽"
            case .center: return "가운데"
            case .right:  return "오른쪽"
            }
        }
    }
}

extension TrainerCard {
    /// 첫 launch 시 5자리 랜덤 ID 생성. `00000` ~ `99999` 균등.
    static func generateTrainerID() -> String {
        String(format: "%05d", Int.random(in: 0...99999))
    }
}
