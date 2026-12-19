import AppKit
import SwiftUI

// 도장 탭 — 가챠 윈도우 안 segmented picker로 진입.
// 상단 4 region 2x2 그리드(자유 진행), 하단 선택 region의 2 카테고리 × 4 tier 셀.
// 기본 화면에서 활동 의미·현재 기록·다음 기준을 안내하고, 호버로 집계 방식과 보상을 설명한다.

@MainActor
struct GymView: View {
    @ObservedObject var settings: Settings = .shared
    @State private var selectedRegion: BadgeRegion = .coffee
    private enum LeagueTab: String, CaseIterable { case regions = "기존 도장", types = "타입 리그" }
    @State private var leagueTab: LeagueTab = .regions
    /// 시즌 이벤트 섬을 골랐는지. 섬은 `BadgeRegion`이 아니라 따로 든다 — 고르면 관장·카테고리 자리에 보스 카드가 온다.
    @State private var eventSelected = false
    /// 진행 중인 관장 배틀(sheet 트리거). nil이면 배틀 창 닫힘.
    @State private var activeBattle: GymBattleRequest?

    /// 시즌 보스 판정의 "지금" — 프리뷰가 날짜를 고정할 때만 넣는다. 앱은 nil(실제 시각).
    private let eventNow: Date?

    init(settings: Settings? = nil, initialRegion: BadgeRegion = .coffee, initialEventSelected: Bool = false,
         eventNow: Date? = nil) {
        self.eventNow = eventNow
        self.settings = settings ?? .shared
        self._selectedRegion = State(initialValue: initialRegion)
        self._eventSelected = State(initialValue: initialEventSelected)
    }

    // 설명이 추가된 업적 카드도 최소 560×640 창에서 모두 접근할 수 있도록 전체 페이지를 스크롤한다.
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                header
                Picker("도장 종류", selection: $leagueTab) {
                    ForEach(LeagueTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if leagueTab == .types {
                    TypeGymLeagueView(settings: settings) { activeBattle = GymBattleRequest(opponent: $0) }
                } else {
                    // 시즌 보스의 진입점은 맵 위 하늘에 뜬 이벤트 섬이다. 섬이 있는 동안 월드가 위로 늘어나므로
                    // 맵 높이도 같은 비율로 키워 지상 지역이 평소와 같은 크기로 보이게 한다.
                    // 보스는 자기 창(`SeasonalBoss.window`)을 따른다. 맵 눈은 시즌 연출이 켜졌을 때.
                    let event = SeasonRegistry.activeBoss(now: eventNow ?? SeasonClock.now())
                    let season = event?.season
                    let boss = event?.boss
                    let onIsland = eventSelected && boss != nil
                    WorldMapView(selected: $selectedRegion, island: boss?.island,
                                 islandSelected: $eventSelected, islandAvatar: boss?.lead,
                                 snowing: SeasonRegistry.active()?.ambient != nil)
                        .frame(height: Self.mapHeight(hasIsland: boss != nil))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.lg)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 0.5)
                        )
                    if onIsland, let season, let boss {
                        seasonBossSection(season: season, boss: boss)
                    } else {
                        gymLeaderSection
                    }
                }
            }
            .padding(16)
        }
        .onAppear {
            if !settings.hasViewedGymPage {
                settings.hasViewedGymPage = true
            }
        }
        .sheet(item: $activeBattle) { req in
            GymBattleView(opponent: req.opponent)
        }
    }

    /// 맵 높이 — 평소 220. 이벤트 섬이 있으면 하늘 띠(`EventIsland.skyRows`)만큼 같은 비율로 늘린다.
    nonisolated static func mapHeight(hasIsland: Bool) -> CGFloat {
        let base: CGFloat = 220
        guard hasIsland else { return base }
        return (base * CGFloat(WorldMap.rows + EventIsland.skyRows) / CGFloat(WorldMap.rows)).rounded()
    }

    /// 맵과 카테고리 사이 — selected region의 관장 sprite + 진척도별 대사 + 도전 게이트.
    private var gymLeaderSection: some View {
        let leader = GymLeader.leader(for: selectedRegion)
        let progress = BadgeRegistry.progress(forRegion: selectedRegion, settings)
        let stage = GymLeader.stage(cleared: progress.cleared, total: progress.total)
        let action = leader.action(stage: stage)
        let defeated = stage == 3
        // metric이 다음 tier 임계를 넘어 "관장 도전 자격"이 열렸는지(게이트).
        let challengeable = BadgeRegistry.challengeableTier(selectedRegion, settings)

        // King Human(Repo)은 다른 펫보다 sprite 픽셀이 작아 시각적으로 묻힘 → scale up.
        let extraScale: CGFloat = (leader.kind == .kingHuman) ? 1.45 : 1.0

        return VStack(spacing: 8) {
        HStack(alignment: .center, spacing: 12) {
            // sprite — 상태별 다른 action.
            ZStack {
                if let img = PetSprite.image(for: leader.kind, action: action, frameIndex: 0) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(width: 48, height: 48)
                        .saturation(defeated ? 0.6 : 1.0)
                        .opacity(defeated ? 0.85 : 1.0)
                        .scaleEffect(x: leader.kind.defaultFacingLeft ? -extraScale : extraScale,
                                     y: extraScale)
                }
            }
            .frame(width: 64, height: 64)

            // 대사 bubble — 흰 배경 + 검정 텍스트로 가독성↑.
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(leader.name)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("\(progress.cleared)/\(progress.total)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if defeated {
                        Text("VICTORY")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.yellow)
                    }
                }
                Text(leader.dialogue(stage: stage))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.black)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)     // tail 폭 + body padding
                    .padding(.trailing, 10)
                    .padding(.vertical, 6)
                    .background(
                        SpeechBubble(tailWidth: 8, tailHeight: 6, cornerRadius: AppRadius.lg)
                            .fill(Color.white)
                    )
                    .overlay(
                        SpeechBubble(tailWidth: 8, tailHeight: 6, cornerRadius: AppRadius.lg)
                            .stroke(Color.black.opacity(0.4), lineWidth: 0.8)
                    )
            }
        }
        challengeBar(challengeable)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    /// 관장 도전 게이트 바 — 자격이 열렸으면 "도전" 버튼, 아니면 **무엇이 얼마나 모자란지** 보여준다.
    /// 예전엔 "다음 tier 기준을 채우면 열립니다"만 떠서, 지역의 어떤 지표가 병목인지 알 수 없었다.
    @ViewBuilder
    private func challengeBar(_ tier: BadgeTier?) -> some View {
        if let tier {
            Button {
                activeBattle = GymBattleRequest(region: selectedRegion, tier: tier)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill").font(.system(size: 10))
                    Text("\(tier.displayName) 관장에게 도전")
                        .font(.system(size: 11, weight: .bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Self.strokeColor(for: tier))
        } else if BadgeRegistry.isRegionMastered(selectedRegion, settings) {
            HStack(spacing: 5) {
                Image(systemName: "crown.fill").font(.system(size: 10)).foregroundStyle(.yellow)
                Text("이 지역 관장을 모두 정복했습니다")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        } else if let req = BadgeRegistry.nextChallenge(selectedRegion, settings), !req.unmet.isEmpty {
            requirementList(req)
        } else {
            Text("다음 tier 기준을 채우면 관장 도전이 열립니다")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
    }

    /// 도전까지 남은 지표 — 가장 모자란 것부터 최대 3개. 전부 나열하면 카드가 길어진다.
    /// 게이트는 합산이라 여기 있는 걸 다 채울 필요는 없고, 상단 퍼센트만 넘기면 열린다.
    private func requirementList(_ req: BadgeRegistry.ChallengeRequirement) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: "lock.fill").font(.system(size: 8))
                Text("\(req.tier.displayName) 관장 도전까지")
                    .font(.system(size: 9, weight: .semibold))
                Spacer()
                // 합산 진행률 — 전부 채울 필요는 없고 이 수치만 넘기면 열린다.
                Text("\(Int(req.progress * 100))% / \(Int(req.required * 100))%")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(Self.strokeColor(for: req.tier))
            }
            .foregroundStyle(.secondary)
            Text("항목별 진행률 평균이 \(Int(BadgeRegistry.challengeProgressRatio * 100))%면 도전할 수 있습니다.")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text("기준을 넘긴 진행도도 항목당 \(Int(BadgeRegistry.challengeCategoryCap * 100))%까지 인정합니다.")
                .font(.system(size: 9)).foregroundStyle(.secondary)
            ForEach(req.unmet.prefix(3), id: \.category) { item in
                let pct = item.threshold > 0
                    ? min(1.0, Double(item.current) / Double(item.threshold)) : 0
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.category.activityTitle).font(.system(size: 10))
                        Spacer(minLength: 6)
                        Text("\(item.current.formatted()) / \(item.threshold.formatted())\(item.category.metricUnit)")
                            .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.18))
                            Capsule().fill(Self.strokeColor(for: req.tier).opacity(0.85))
                                .frame(width: max(2, geo.size.width * pct))
                        }
                    }
                    .frame(height: 4)
                }.padding(.top, 3).help(item.category.countingGuide)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    // MARK: - Header

    private var header: some View {
        let progress = TypeGymLeague.combinedProgress(settings)
        return HStack(spacing: 8) {
            Image(systemName: "trophy.fill")
                .foregroundStyle(.yellow)
                .font(.system(size: 14))
            Text("도장")
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            Text("\(progress.cleared) / \(progress.total)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            championCrowns
        }
    }

    /// 대륙별 챔피언 표시 — 그랜드 챔피언(전 대륙 정복)이면 특별 라벨+glow, 아니면 대륙별 왕관.
    @ViewBuilder
    private var championCrowns: some View {
        if settings.grandChampionAt != nil {
            let aqua = Color(red: 0.25, green: 0.85, blue: 1.0)
            HStack(spacing: 3) {
                Image(systemName: "crown.fill").font(.system(size: 13))
                Text("그랜드 챔피언").font(.system(size: 10, weight: .heavy))
            }
            .foregroundStyle(aqua)
            .shadow(color: aqua.opacity(0.6), radius: 4)
            .help("그랜드 챔피언 — 본토·클라우드 전 도장 정복")
        } else {
            HStack(spacing: 4) {
                if settings.championBadgeEarnedAt != nil {
                    Image(systemName: "crown.fill").foregroundStyle(.yellow)
                        .font(.system(size: 13)).help("본토 챔피언 — 본토 전 도장 정복")
                }
                if settings.cloudChampionAt != nil {
                    Image(systemName: "crown.fill").foregroundStyle(.cyan)
                        .font(.system(size: 13)).help("클라우드 챔피언 — 클라우드 제도 전 도장 정복")
                }
            }
        }
    }

    // MARK: - Tier 색 / 굵기

    static func strokeColor(for tier: BadgeTier) -> Color {
        switch tier {
        case .localhost:  return Color(white: 0.50)
        case .dev:        return Color(red: 0.20, green: 0.50, blue: 0.95)
        case .staging:    return Color(red: 0.18, green: 0.62, blue: 0.55)
        case .production: return Color(red: 1.0,  green: 0.78, blue: 0.0)
        }
    }


}

struct GymBadgeShelf: View {
    @ObservedObject var settings = Settings.shared
    @State private var selectedRegion: BadgeRegion
    @State private var hoveredKey: String?

    init(initialRegion: BadgeRegion = .coffee) {
        _selectedRegion = State(initialValue: initialRegion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("지역", selection: $selectedRegion) {
                ForEach(BadgeRegion.allCases, id: \.self) { region in
                    Text("\(region.continent.displayName) · \(region.displayName)").tag(region)
                }
            }
            categorySection
        }
    }

    // MARK: - Category section

    /// tier 셀 고정 높이 — placeholder 행과 동기화해야 하므로 상수화 (tierCell의 frame과 동일 값).
    /// 아이콘(36×30)·게이지(3)는 그대로 두고 셀 내부 여백만 조여 56→44 로 축소 — vibe(3카테고리=12칸)
    /// 선택 시 categorySection이 3행이라 마지막 행(Codex)이 패널 밖으로 잘리던 문제 해소.
    /// 행당 12pt × 3행 = 36pt 회수. 빈 패딩 행도 같은 상수를 따라 자동 축소.
    private static let tierCellHeight: CGFloat = 44

    /// 모든 region 중 최대 카테고리 수 (현재 vibe=3, 나머지=2). region 추가/변경 시 자동 반영.
    private var categorySection: some View {
        let regionProgress = BadgeRegistry.progress(forRegion: selectedRegion, settings)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PixelIconView(icon: selectedRegion.pixelIcon, color: .secondary)
                    .frame(width: 14, height: 14)
                Text(selectedRegion.displayName)
                    .font(.system(size: 12, weight: .semibold))
                Text("— \(regionProgress.cleared)/\(regionProgress.total)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                if settings.masteredRegions.contains(selectedRegion.rawValue) { Label("지역 마스터", systemImage: "crown.fill") }
            }
            Text("활동 기록으로 관장 도전 자격을 얻고, 관장을 격파하면 뱃지와 코인을 받습니다.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            VStack(spacing: 10) {
                ForEach(selectedRegion.categories, id: \.self) { cat in
                    categoryRow(cat)
                }
            }
        }
    }

    /// 각 업적 카드의 보석 바로 위에 단계 이름을 표시한다.
    private var tierHeader: some View {
        HStack(spacing: 10) {
            ForEach(BadgeTier.allCases, id: \.self) { tier in
                Text(tier.displayName)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(GymView.strokeColor(for: tier))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func categoryRow(_ cat: BadgeCategory) -> some View {
        let value = cat.currentValue(settings)
        let available = cat.isAvailable(settings)
        let next = BadgeTier.allCases.first { !settings.clearedBadges.contains(BadgeID(category: cat, tier: $0).key) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(cat.activityTitle).font(.system(size: 12, weight: .semibold))
                Text(cat.displayName).font(.system(size: 9)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !available { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
            }
            Text(cat.activitySummary).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("현재 · \(cat.metricDescription(value))").font(.system(size: 10, weight: .medium)).monospacedDigit()
            if !available {
                Text(cat.lockReason).font(.system(size: 10)).foregroundStyle(.secondary)
            } else if let next, let threshold = cat.thresholds[next] {
                Text("\(next.displayName) 지표 기준 \(threshold.formatted())\(cat.metricUnit) · \(cat.remainingDescription(current: value, threshold: threshold))")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Label("이 업적의 뱃지를 모두 획득했습니다", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 10)).foregroundStyle(.green)
            }
            tierHeader
            HStack(spacing: 10) {
                ForEach(BadgeTier.allCases, id: \.self) { tier in
                    tierCell(category: cat, tier: tier, currentValue: value, available: available)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppRadius.md))
    }

    private func tierCell(category: BadgeCategory, tier: BadgeTier, currentValue: Int, available: Bool) -> some View {
        let id = BadgeID(category: category, tier: tier)
        let cleared = settings.clearedBadges.contains(id.key)
        let threshold = category.thresholds[tier] ?? 0
        let progress: Double = threshold > 0 ? min(1.0, Double(currentValue) / Double(threshold)) : 0
        let strokeColor = GymView.strokeColor(for: tier)
        let gemColor = Color(hex: category.gemColorHex)
        let isHovered = (hoveredKey == id.key)

        return ZStack {
            RoundedRectangle(cornerRadius: AppRadius.md)
                .fill(Color(NSColor.controlBackgroundColor).opacity(isHovered ? 0.55 : 0.30))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.md)
                        .stroke(strokeColor.opacity(cleared ? 0.85 : 0.4),
                                lineWidth: Self.strokeWidth(for: tier))
                )
                .shadow(color: (cleared && tier == .production) ? strokeColor.opacity(0.6) : .clear,
                        radius: 4)

            VStack(spacing: 2) {
                tierSprite(category: category, tier: tier, gemColor: gemColor,
                           cleared: cleared, available: available)
                    .frame(width: 36, height: 30)

                // 진행 바 자리는 항상 같은 높이 차지 — cell intrinsic height 안정.
                if !cleared && available && progress > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.2))
                            Capsule().fill(strokeColor.opacity(0.8))
                                .frame(width: geo.size.width * progress)
                        }
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 6)
                } else {
                    Color.clear.frame(height: 3)
                }
            }
            .padding(.vertical, 3)
        }
        // cell intrinsic size 고정 — hover 상태와 무관하게 column 폭 일정.
        .frame(maxWidth: .infinity, minHeight: Self.tierCellHeight, maxHeight: Self.tierCellHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(category.activityTitle), \(tier.displayName), 현재 \(category.metricDescription(currentValue)), 기준 \(threshold)\(category.metricUnit)\(cleared ? ", 뱃지 획득" : "")")
        .onHover { hovering in
            hoveredKey = hovering ? id.key : (hoveredKey == id.key ? nil : hoveredKey)
        }
        // 가챠 컬렉션 뱃지와 동일한 호버 패턴 — 시스템 popover로 풍부한 카드 노출.
        // (이전엔 검은 박스 .overlay tooltip이었음. ScrollView clip / hit-test 이슈 회피
        // 효과 + 페이드 애니메이션 자동 + 화면 가장자리 자동 배치 + 디자인 통일.)
        .popover(isPresented: Binding(
            get: { isHovered },
            set: { isPresented in
                if !isPresented, hoveredKey == id.key { hoveredKey = nil }
            }
        ), arrowEdge: .top) {
            BadgeTierTooltip(category: category, tier: tier,
                             currentValue: currentValue, threshold: threshold,
                             cleared: cleared, available: available,
                             strokeColor: strokeColor, countingContext: category.countingContext(settings))
        }
    }

    /// tier별 화려함 progression — 모든 tier가 카테고리 jewel sprite(풀컬러 픽셀)를 base로,
    /// tier 진행에 따라 deco가 추가됨:
    ///   localhost  : jewel만 (작게, opacity 살짝 낮음)
    ///   dev        : jewel (보통 크기, 풀컬러)
    ///   staging    : jewel + sparkle 좌상단
    ///   production : jewel + crown 위쪽 + sparkles 양옆
    /// 잠긴 셀은 jewel 위에 회색 overlay + lock 아이콘.
    @ViewBuilder
    private func tierSprite(category: BadgeCategory, tier: BadgeTier,
                            gemColor: Color, cleared: Bool, available: Bool) -> some View {
        ZStack {
            // production: crown 위쪽에 작게.
            if tier == .production && cleared {
                PixelIconView(icon: BadgePixelIcons.crown, color: .yellow)
                    .frame(width: 14, height: 10)
                    .offset(y: -14)
                    .shadow(color: .yellow.opacity(0.5), radius: 2)
            }

            // base jewel sprite.
            jewelImage(for: category, tier: tier, cleared: cleared, available: available)

            // 잠긴 카테고리(Cursor Pro/Free): 자물쇠.
            if !available {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.7), radius: 1)
            }

            // staging+: sparkle deco 좌상단.
            if cleared && (tier == .staging || tier == .production) {
                PixelIconView(icon: BadgePixelIcons.sparkle, color: .white)
                    .frame(width: 9, height: 9)
                    .offset(x: -13, y: -10)
                    .shadow(color: .white.opacity(0.6), radius: 1)
            }
            // production: 추가 sparkle 우하단.
            if cleared && tier == .production {
                PixelIconView(icon: BadgePixelIcons.sparkle, color: .white)
                    .frame(width: 8, height: 8)
                    .offset(x: 13, y: 8)
                    .shadow(color: .white.opacity(0.6), radius: 1)
            }
        }
    }

    /// 카테고리 jewel PNG. cleared/available에 따라 saturation·brightness 조정.
    private func jewelImage(for category: BadgeCategory, tier: BadgeTier,
                            cleared: Bool, available: Bool) -> some View {
        let size: CGFloat = (tier == .localhost) ? 22 : 26
        let img = NSImage.gymJewel(named: category.jewelSpriteName)
        return Group {
            if let img {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
            } else {
                // Fallback — sprite 로딩 실패 시 SF Symbol.
                Image(systemName: category.systemImage)
                    .font(.system(size: 16))
                    .foregroundStyle(Color(hex: category.gemColorHex))
            }
        }
        .frame(width: size, height: size)
        .saturation(cleared ? 1.0 : (available ? 0.0 : 0.0))
        .brightness(cleared ? 0 : (available ? -0.1 : -0.4))
        .opacity(cleared ? 1.0 : (available ? 0.45 : 0.35))
        .shadow(color: (cleared && tier == .production) ? Color(hex: category.gemColorHex).opacity(0.6) : .clear,
                radius: 4)
    }


    /// tier 별 stroke 굵기 — production일수록 진함.
    private static func strokeWidth(for tier: BadgeTier) -> CGFloat {
        switch tier {
        case .localhost:  return 2.0
        case .dev:        return 2.5
        case .staging:    return 3.0
        case .production: return 3.5
        }
    }
}

/// 도장 셀 호버 popover. 가챠 컬렉션 뱃지의 `CollectionBadgeTooltip`과 동일 톤 —
/// 활동 의미 + 현재 기록·기준 + 획득 상태·보상 + 집계 방식과 시작일.
/// macOS 시스템 popover라 ScrollView clip 영향 없고 페이드/스케일 애니메이션 자동.
struct BadgeTierTooltip: View {
    let category: BadgeCategory
    let tier: BadgeTier
    let currentValue: Int
    let threshold: Int
    let cleared: Bool
    let available: Bool
    let strokeColor: Color
    var countingContext: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 헤더: 카테고리 · tier + tier 색 도트.
            HStack(spacing: 6) {
                Circle()
                    .fill(strokeColor)
                    .frame(width: 8, height: 8)
                Text("\(category.activityTitle) · \(tier.displayName)")
                    .font(.system(size: 13, weight: .bold))
                Spacer(minLength: 4)
            }
            Text(category.displayName).font(.caption2).foregroundStyle(.secondary)
            Text(category.activitySummary).font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("현재 · \(category.metricDescription(currentValue))")
                .font(.caption.monospacedDigit().weight(.semibold))
            Text("지표 기준 · \(category.metricDescription(threshold))")
                .font(.caption2).foregroundStyle(.secondary)
            // 상태별 본문.
            if !available {
                Label {
                    Text(category.lockReason)
                        .font(.caption)
                } icon: {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                }
            } else if cleared {
                Label {
                    Text("관장 격파로 뱃지 획득")
                        .font(.caption.weight(.semibold))
                } icon: {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
                Text("뱃지 보상 +\(tier.coinReward) coin · 중복 지급되지 않습니다")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                // 진행도 + 진행 바 + 보상.
                let pct = threshold > 0 ? min(1.0, Double(currentValue) / Double(threshold)) : 0
                Text(category.remainingDescription(current: currentValue, threshold: threshold))
                    .font(.caption2).foregroundStyle(currentValue >= threshold ? .green : .secondary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.2))
                        Capsule().fill(strokeColor.opacity(0.85))
                            .frame(width: geo.size.width * pct)
                    }
                }
                .frame(height: 4)
                Text("관장 격파 시 뱃지와 +\(tier.coinReward) coin")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(strokeColor)
            }
            Divider()
            Text(category.countingGuide).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let countingContext {
                Text(countingContext).font(.caption2).foregroundStyle(.secondary)
            }
            if !cleared && available {
                Text("지표는 지역 관장 도전 자격에 반영됩니다. 뱃지는 관장을 격파해야 획득합니다.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 310, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 관장 배틀 sheet 트리거 — region + 도전 tier. id는 조합 키(같은 조합이면 동일 sheet).
struct GymBattleRequest: Identifiable {
    let opponent: GymOpponent
    var id: String { opponent.id }
    init(opponent: GymOpponent) { self.opponent = opponent }
    init(region: BadgeRegion, tier: BadgeTier) { self.opponent = .region(region, tier) }
}

// MARK: - 시즌 보스 카드

extension GymView {
    /// 시즌 보스 카드 — 스프라이트(스킨+모자) + 말풍선 + tier 버튼 4개. tier는 3번 보상 일수로 열린다.
    /// 월드맵의 이벤트 섬을 고르면 지역 관장·카테고리 자리에 나온다. cf. docs/plans/seasonal-events.md §26
    @ViewBuilder
    func seasonBossSection(season: Season, boss: SeasonalBoss) -> some View {
        let now = eventNow ?? SeasonClock.now()
        let usage = boss.usage(dailyVP: settings.dailyVP, now: now)
        let days = usage.days
        let productionCleared = boss.isCleared(tier: .production, season: season, now: now, settings: settings)
        let stage = SeasonalBoss.stage(usageDays: days, productionCleared: productionCleared)
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    if let img = PetSprite.composedImage(for: boss.lead.kind, action: .scan, frameIndex: 0,
                                                         skin: boss.lead.skin, headwear: boss.lead.headwear) {
                        Image(nsImage: img)
                            .resizable().interpolation(.none).scaledToFit()
                            .frame(width: 52, height: 52)
                            .scaleEffect(x: boss.lead.kind.defaultFacingLeft ? -1 : 1, y: 1)
                    }
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "snowflake").font(.system(size: 9)).foregroundStyle(.cyan)
                        Text("\(season.displayName) 관장 · \(boss.name)")
                            .font(.system(size: 10, weight: .semibold))
                        Text(boss.title)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if productionCleared {
                            Text("VICTORY").font(.system(size: 9, weight: .bold)).foregroundStyle(.yellow)
                        }
                    }
                    Text(boss.dialogue(stage: stage))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.black)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 6)
                        .background(SpeechBubble(tailWidth: 8, tailHeight: 6, cornerRadius: AppRadius.lg).fill(Color.white))
                        .overlay(SpeechBubble(tailWidth: 8, tailHeight: 6, cornerRadius: AppRadius.lg)
                            .stroke(Color.black.opacity(0.4), lineWidth: 0.8))
                }
            }
            HStack(spacing: 6) {
                ForEach(BadgeTier.allCases, id: \.self) { tier in
                    bossTierButton(season: season, boss: boss, tier: tier,
                                   lock: boss.lock(tier: tier, usage: usage, now: now),
                                   cleared: boss.isCleared(tier: tier, season: season, now: now, settings: settings))
                }
            }
            Text("사용 \(usage.days)일 · \(usage.vp.formatted()) VP · 오픈일이 지나고 사용 일수나 누적 VP 중 하나를 채우면 다음 tier가 열립니다. 보상은 tier당 1회.")
                .fixedSize(horizontal: false, vertical: true)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.lg)
                .fill(Color(hue: 0.64, saturation: 0.45, brightness: 0.22).opacity(0.35))
        )
        .overlay(RoundedRectangle(cornerRadius: AppRadius.lg).stroke(Color.cyan.opacity(0.35), lineWidth: 0.8))
    }

    private func bossTierButton(season: Season, boss: SeasonalBoss, tier: BadgeTier,
                                lock: SeasonalBoss.TierLock?, cleared: Bool) -> some View {
        let reward = boss.rewards[tier]
        let isOpen = lock == nil
        // 잠김 사유 — 날짜가 안 됐으면 날짜를, 날짜는 됐는데 일수가 모자라면 일수를 보여 준다.
        let lockText: String = {
            switch lock {
            case .date(let m, let d): return "\(m)/\(d) 오픈"
            case .usage(_, let needDays, let needVP): return "\(needDays)일 또는 \(needVP.formatted())VP"
            case nil: return ""
            }
        }()
        return Button {
            activeBattle = GymBattleRequest(opponent: .boss(season, boss, tier))
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    Image(systemName: cleared ? "checkmark.seal.fill" : (isOpen ? "flame.fill" : "lock.fill"))
                        .font(.system(size: 9))
                    Text(tier.displayName).font(.system(size: 10, weight: .bold))
                }
                Text(isOpen
                     ? (cleared ? "격파" : "🪙\(reward?.coins.formatted() ?? "0")" + ((reward?.premiumTickets ?? 0) > 0 ? " +가챠권" : ""))
                     : lockText)
                    .font(.system(size: 8, design: .monospaced))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
        }
        .buttonStyle(.borderedProminent)
        .tint(cleared ? .green : Self.strokeColor(for: tier))
        .disabled(!isOpen)
    }
}

// MARK: - Color hex helper

extension Color {
    init(hex: String) {
        var s = hex.uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: s).scanHexInt64(&rgb)
        let r = Double((rgb >> 16) & 0xFF) / 255
        let g = Double((rgb >> 8) & 0xFF) / 255
        let b = Double(rgb & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
