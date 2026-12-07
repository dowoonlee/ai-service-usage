import SwiftUI
import Charts

// MARK: - Chart axis helpers
// 세 sparkline (Claude 5h, Cursor Ultra $, Cursor Pro requests)이 동일한 축 스타일을
// 쓰므로 chartYAxis / chartXAxis 본문을 한 자리에 모은다. 라벨 포맷만 호출부에서 조정.
fileprivate extension View {
    /// y축: 좌측 정렬, 회색 grid line + 짧은 tick + 8pt 라벨. format 으로 단위 추가.
    func sparklineYAxis(
        values: [Double],
        format: @escaping (Double) -> String
    ) -> some View {
        chartYAxis {
            AxisMarks(position: .leading, values: values) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.25))
                AxisTick(length: 2).foregroundStyle(.secondary.opacity(0.5))
                AxisValueLabel(anchor: .trailing) {
                    if let v = value.as(Double.self) {
                        Text(format(v))
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// x축: 자동 3 tick + 8pt 날짜 라벨. format 으로 시간/날짜 단위 결정.
    func sparklineXAxis(format: Date.FormatStyle) -> some View {
        chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisTick(length: 2).foregroundStyle(.secondary.opacity(0.5))
                AxisValueLabel {
                    if let d = value.as(Date.self) {
                        Text(d, format: format)
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// chartOverlay 안에 펫 파티(WalkingCat 여러 마리)를 마운트하는 공통 블록.
    /// proxy + GeometryReader 으로 plotFrame 계산해서 각 멤버 WalkingCat 에 넘긴다.
    /// 차트 라인이 사용하는 것과 동일한 `points`를 넘겨야 펫이 plot 범위를 벗어나지 않는다.
    /// 멤버별 이펙트는 `equippedEffects` 클로저(kind→set)로 조회. wellness 말풍선은 리더(idx 0)만.
    func chartPet(
        enabled: Bool,
        points: [(Date, Double)],
        party: [PetSelection],
        equippedEffects: @escaping (PetKind) -> Set<EffectKind>,
        pct: Double?,
        anxietyAt: Double,
        bigDropThreshold: Double,
        weather: WeatherCondition = .clear,
        season: Season? = nil,
        wellnessNudge: String? = nil,
        onDismissWellness: (() -> WellnessDismissResult)? = nil
    ) -> some View {
        chartOverlay { proxy in
            if enabled && !party.isEmpty {
                GeometryReader { geo in
                    let plotFrame = geo[proxy.plotAreaFrame]
                    ForEach(Array(party.enumerated()), id: \.element.kind) { idx, sel in
                        WalkingCat(
                            points: points,
                            proxy: proxy,
                            plotFrame: plotFrame,
                            kind: sel.kind,
                            variant: sel.variant,
                            effects: equippedEffects(sel.kind),
                            petIndex: idx,
                            partyCount: party.count,
                            mood: PetMood.from(pct: pct, anxietyAt: anxietyAt),
                            weather: weather,
                            headwear: season?.headwear,
                            seasonQuotes: season?.quotes ?? [],
                            bigDropThreshold: bigDropThreshold,
                            wellnessNudge: idx == 0 ? wellnessNudge : nil,
                            onDismissWellness: idx == 0 ? onDismissWellness : nil
                        )
                    }
                }
            }
        }
    }

    /// chartOverlay 안에 테마별 지면 장식 모티프(TerrainDecor)를 깐다.
    /// 펫보다 아래 z 에 와야 하므로 반드시 `.chartPet(...)` **앞에** 적용할 것.
    func chartTerrainDecor(enabled: Bool, theme: PetTheme) -> some View {
        chartOverlay { proxy in
            if enabled {
                GeometryReader { geo in
                    TerrainDecor(plotFrame: geo[proxy.plotAreaFrame], theme: theme)
                }
            }
        }
    }
}

/// 데이터 최댓값을 받아 보기 좋은 y-상한과 3-tick (0, ymax/2, ymax)을 계산.
/// 자릿수 절반 단위(예: 5, 50, 500)로 올림해서 chart의 y축이 들쭉날쭉하지 않도록.
fileprivate func niceYMax(dataMax: Double) -> (ymax: Double, ticks: [Double]) {
    let target = max(dataMax, 1)
    let magnitude = pow(10.0, floor(log10(target)))
    let bin = magnitude / 2
    let ymax = max(bin, (target / bin).rounded(.up) * bin)
    return (ymax, [0, ymax / 2, ymax])
}

/// pct(%) sparkline y축 상한·눈금 — 10 단위 올림 + 구간별 step. Claude/Codex 섹션이 공유.
fileprivate func pctYTicks(dataMax: Double) -> (ymax: Double, yValues: [Double]) {
    let ymax = max(10, (dataMax / 10).rounded(.up) * 10)
    let step: Double = ymax <= 30 ? 10 : (ymax <= 60 ? 20 : (ymax <= 100 ? 25 : 50))
    return (ymax, Array(stride(from: 0.0, through: ymax, by: step)))
}

/// 작은 보조 통계(라벨 + pct) — Claude/Codex 섹션이 공유.
fileprivate func smallStatView(_ label: String, _ value: Double?) -> some View {
    VStack(alignment: .leading, spacing: 1) {
        Text(label)
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
        Text(SectionFormat.pct(value))
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .monospacedDigit()
    }
}

/// reset 카운트다운 캡슐 배지 — 세 섹션(Claude/Cursor/Codex)이 공유.
private struct ResetBadge: View {
    let reset: Date
    let now: Date
    var body: some View {
        Text("⟲ " + SectionFormat.countdown(reset.timeIntervalSince(now)))
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.secondary.opacity(0.15)))
    }
}

extension Settings {
    /// 펫 불안 임계 — notify 임계 첫 값(%)을 0~1로, 없으면 기본 0.8. 세 섹션이 공유.
    var petAnxietyThreshold: Double {
        guard notifyEnabled, let t = notifyThresholds.first else { return 0.8 }
        return Double(t) / 100
    }
}

/// 섹션 하단 "갱신 N분 전 · 에러" 줄 — 세 섹션이 공유. Codex만 진단 버튼을 extra로 덧붙인다.
private struct SectionFooter<Extra: View>: View {
    let lastSuccess: Date?
    let now: Date
    let error: String?
    let showError: Bool
    let extra: Extra

    init(lastSuccess: Date?, now: Date, error: String?, showError: Bool,
         @ViewBuilder extra: () -> Extra) {
        self.lastSuccess = lastSuccess
        self.now = now
        self.error = error
        self.showError = showError
        self.extra = extra()
    }

    var body: some View {
        HStack {
            if let t = lastSuccess {
                Text("갱신 \(SectionFormat.relative(t, now: now))")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let err = error, showError {
                Text(err).font(.system(size: 9)).foregroundStyle(.red).lineLimit(1)
            }
            extra
        }
    }
}

extension SectionFooter where Extra == EmptyView {
    init(lastSuccess: Date?, now: Date, error: String?, showError: Bool) {
        self.init(lastSuccess: lastSuccess, now: now, error: error, showError: showError) { EmptyView() }
    }
}

/// Claude/Cursor 섹션이 공유하는 토글 가능 헤더.
/// 접혔을 때는 우측에 요약 게이지(또는 needsLogin/needsSetup 같은 단순 텍스트)를 표시.
@ViewBuilder
fileprivate func sectionHeader(
    title: String,
    isCollapsed: Bool,
    onToggle: @escaping () -> Void,
    planBadge: String?,
    summary: String,
    showOnlySummary: Bool,
    gaugePct: Double?
) -> some View {
    Button {
        onToggle()
    } label: {
        HStack(spacing: 6) {
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
            if let plan = planBadge {
                PlanBadge(text: plan)
            }
            Spacer()
            if isCollapsed {
                if showOnlySummary {
                    Text(summary)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else {
                    CollapsedGauge(text: summary, pct: gaugePct)
                }
            }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
}

struct MainView: View {
    /// 퀴즈/운세 배지 dot의 "오늘" 판정용 KST 캘린더 — 두 콘텐츠 모두 서버가 KST 자정에
    /// 갱신되므로(DailyQuizVM/DailyFortuneVM의 todayString과 동일 기준), 로컬 캘린더로
    /// 판정하면 비-KST 사용자에게 dot이 잘못 뜨거나 안 뜨는 구간이 매일 생긴다.
    static let kstCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = SajuEngine.kst
        return cal
    }()

    @ObservedObject var vm: ViewModel
    @ObservedObject var settings = Settings.shared
    @ObservedObject var dm = DMViewModel.shared
    // 버전 칩 깜빡임 — 패널이 숨겨지면 멈추고(WindowVisibility.swift), 동작 줄이기면 고정 표시.
    @Environment(\.windowIsVisible) private var windowIsVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onLogin: () -> Void
    var onSettings: () -> Void
    var onContributors: () -> Void
    var onBugReport: () -> Void
    var onQuit: () -> Void

    /// 첫 소개 배너를 닫았는지. 신규 설치 전용이라 @AppStorage 로컬 플래그로 충분(서버 백업 불필요).
    @AppStorage("intro.dismissed") private var introDismissed = false

    private enum RewardCurrency: String, Identifiable {
        case coin = "코인", rp = "RP", vp = "강화용 VP"
        var id: Self { self }
    }

    @State private var rewardCurrency: RewardCurrency?
    @AppStorage("rewards.coin.seen", store: AppEnv.defaults) private var coinSeen = 0.0
    @AppStorage("rewards.rp.seen", store: AppEnv.defaults) private var rpSeen = 0.0
    @AppStorage("rewards.vp.seen", store: AppEnv.defaults) private var vpSeen = 0

    private var vpState: RankingAPI.EnhanceStateResponse? {
        guard settings.rankingRegistered, vm.enhanceRewardsDeviceID == settings.rankingDeviceID else { return nil }
        return vm.enhanceRewards
    }

    private var rpRewards: [RPHistoryEntry] { settings.rpHistory.filter { $0.amount > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            topBar
            NewYearPouchEntry(compact: true) { GachaWindowController.shared.present(tab: .newYearPouch) }
            // 아무 소스도 연결 안 된 신규 사용자에게만 1회 소개 — "게임만 보고 왔는데 왜 Claude?" 해소.
            // Claude/Cursor 중 하나라도 연결되면 자동으로 사라지므로 기존 사용자에겐 노출되지 않는다.
            if !introDismissed, vm.claudeNeedsLogin, vm.cursorNeedsSetup, vm.codexCurrent == nil {
                introBanner
            }
            Divider().opacity(0.3)
            ClaudeSection(vm: vm, onLogin: onLogin)
            Divider().opacity(0.3)
            CursorSection(vm: vm)
            // Codex는 선택적 소스 — 한 번이라도 성공(codexCurrent != nil)했을 때만 노출.
            // 미설치/미사용자는 빈 섹션이 패널에 보이지 않게 한다.
            if vm.codexCurrent != nil {
                Divider().opacity(0.3)
                CodexSection(vm: vm)
            }
        }
        .padding(10)
        .frame(minWidth: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .cornerRadius(AppRadius.xl)
        )
        .overlay {
            // 파티클 — 실제 날씨(비/눈/뇌우)가 우선, 없으면 시즌 ambient(12월 가랑눈). 패널 둥근 모서리로 클립.
            if let style = vm.ambientStyle {
                WeatherParticles(style: style)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.xl))
                    .allowsHitTesting(false)
            }
        }
    }

    /// 신규 사용자 1회 소개 배너 — 이 앱의 정체("사용량을 게임으로")를 한 눈에. 우상단 ✕로 닫음.
    private var introBanner: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("🐾").font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text("사용량이 곧 게임이 됩니다").font(.system(size: 11, weight: .semibold))
                Text("설정 → 서비스 연결에서 Claude·Cursor·Codex 중 사용하는 서비스를 선택하세요. 사용량으로 모은 코인은 트레이너 메뉴에서 펫을 뽑을 때 쓸 수 있어요.")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { introDismissed = true } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
    }

    private var topBar: some View {
        VStack(spacing: 4) {
            // 1줄 — 타이틀 · 화폐(코인/티켓 · RP) · 메뉴
            HStack {
                Text("Usage")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                versionChip
                Spacer()
                rewardButton(.coin, balance: settings.coins, unread: (settings.coinRewardHistory.last?.date.timeIntervalSinceReferenceDate ?? 0) > coinSeen) {
                    CoinIcon(size: 12)
                }
                rewardButton(.rp, balance: settings.rp, unread: (rpRewards.last?.date.timeIntervalSinceReferenceDate ?? 0) > rpSeen) {
                    Image(systemName: "diamond.fill").foregroundStyle(.cyan)
                }
                if settings.rankingRegistered {
                    rewardButton(.vp, balance: vpState?.availableVp, unread: (vpState?.vpRewardHistory?.first?.id ?? 0) > vpSeen) {
                        Image(systemName: "hammer.fill").foregroundStyle(AppColors.gold)
                    }
                }
                if vm.claudeLoading || vm.cursorLoading || vm.codexLoading {
                    ProgressView().controlSize(.mini)
                }
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
            HStack(spacing: 6) {
                Button("트레이너 메뉴") { GachaWindowController.shared.present(tab: .home) }
                Spacer(minLength: 2)
                Button("설정", action: onSettings)
                Menu {
                    Button("지금 새로고침") {
                        Task { await vm.refreshClaude(); await vm.refreshCursor(); await vm.refreshCodex() }
                    }
                    Button("기여자 보기...") { onContributors() }
                    Button("버그 리포트...") { onBugReport() }
                    Divider()
                    Button("종료") { onQuit() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .controlSize(.small)
            panelShortcuts
        }
    }

    private func rewardButton<Icon: View>(
        _ currency: RewardCurrency, balance: Int?, unread: Bool, @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            rewardCurrency = currency
        } label: {
            HStack(spacing: 3) {
                icon()
                Text(balance?.formatted() ?? "–")
                if unread {
                    Circle().fill(Color.red).frame(width: 5, height: 5)
                }
            }
        }
        .buttonStyle(.plain)
        .help("\(currency.rawValue) 지급 내역")
        .accessibilityLabel("\(currency.rawValue) \(balance?.formatted() ?? "잔액 미확인")\(unread ? ", 새 지급 내역 있음" : "")")
        .popover(isPresented: Binding(
            get: { rewardCurrency == currency },
            set: { if !$0, rewardCurrency == currency { rewardCurrency = nil } }
        )) {
            rewardHistory(currency)
        }
    }

    private func rewardHistory(_ currency: RewardCurrency) -> some View {
        let rows = rewardRows(currency)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(currency.rawValue) 지급 내역").font(.headline)
                Spacer()
                Button("닫기") { rewardCurrency = nil }
            }
            if currency == .vp {
                Text("강화에만 쓸 수 있으며 랭킹 점수는 오르지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if rows.isEmpty {
                Text(currency == .vp && vpState?.vpRewardHistory == nil
                     ? (vm.enhanceRewardsLoadFailed ? "지급 내역을 불러오지 못했습니다." : "표시할 지급 내역이 아직 없습니다.")
                     : "아직 지급 내역이 없습니다.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(rows) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.label).font(.callout)
                                    Text(row.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("+\(row.amount.formatted())").font(.callout.weight(.semibold)).monospacedDigit()
                            }
                        }
                    }
                }
                .frame(maxHeight: 245)
            }
        }
        .padding(14)
        .frame(width: 300)
        .task {
            if currency == .vp { await vm.refreshEnhanceRewards() }
        }
        .onChange(of: rows.first?.id, initial: true) { _, _ in
            switch currency {
            case .coin:
                coinSeen = max(coinSeen, rows.first?.date.timeIntervalSinceReferenceDate ?? 0)
            case .rp:
                rpSeen = max(rpSeen, rows.first?.date.timeIntervalSinceReferenceDate ?? 0)
            case .vp:
                vpSeen = max(vpSeen, vpState?.vpRewardHistory?.first?.id ?? 0)
            }
        }
    }

    private struct RewardRow: Identifiable {
        let id: String
        let label: String
        let date: Date
        let amount: Int
    }

    private func rewardRows(_ currency: RewardCurrency) -> [RewardRow] {
        switch currency {
        case .vp:
            return (vpState?.vpRewardHistory ?? []).map {
                RewardRow(id: String($0.id), label: $0.label, date: $0.date, amount: $0.amount)
            }
        case .coin, .rp:
            let entries = currency == .coin ? settings.coinRewardHistory : rpRewards
            return entries.reversed().map {
                RewardRow(id: $0.id.uuidString, label: currency == .coin ? coinRewardLabel($0) : $0.label,
                          date: $0.date, amount: $0.amount)
            }
        }
    }

    private func coinRewardLabel(_ entry: RPHistoryEntry) -> String {
        if entry.reason.hasPrefix("grant.quiz-") { return "오늘의 AI 퀴즈" }
        if entry.reason.hasPrefix("grant.advent-") { return "12월 시즌 보상" }
        switch entry.reason.split(separator: ".").first {
        case "streak": return "연속 사용 보상"
        case "badge": return "훈장 달성"
        case "season": return "시즌 보상"
        case "wellness": return "웰니스 보상"
        case "battle": return "배틀 승리"
        case "collection": return "컬렉션 완성"
        case "tenant": return "소속 인증 보상"
        case "podium": return "랭킹 시상 보상"
        default: return entry.label
        }
    }

    private var panelShortcuts: some View {
        let inbox = dm.badgeCount + settings.guildsWithUnseenReplies.count + (settings.hasUnseenGuestbook ? 1 : 0)
        let quizDue = !Self.kstCalendar.isDateInToday(settings.dailyQuizLastSolvedDate ?? .distantPast)
        let fortuneDue = !Self.kstCalendar.isDateInToday(settings.dailyFortuneLastShownDate ?? .distantPast)
        return HStack(spacing: 0) {
            shortcut("메세지", icon: "envelope.fill", color: .teal, count: inbox) {
                DMWindowController.shared.presentInbox()
            }
            shortcut("게시판", icon: "bubble.left.and.bubble.right.fill", color: .cyan, count: vm.boardUnreadCount) {
                BoardWindowController.shared.present()
            }
            shortcut("퀴즈", icon: "newspaper.fill", color: .orange, status: quizDue ? "오늘 미참여" : nil) {
                QuizWindowController.shared.present()
            }
            shortcut("운세", icon: "sparkles", color: AppColors.gold, status: fortuneDue ? "오늘 미확인" : nil) {
                DailyFortuneWindowController.shared.present()
            }
            shortcut("공지", icon: "megaphone.fill", color: .orange) {
                AnnouncementWindowController.shared.presentBrowse()
            }
            shortcut("가이드", icon: "book.closed.fill", color: .blue, status: settings.hasViewedGuide ? nil : "첫 안내") {
                GuideWindowController.shared.present()
            }
        }
        .padding(.top, 4)
    }

    private func shortcut(_ title: String, icon: String, color: Color, count: Int = 0,
                          status: String? = nil, action: @escaping () -> Void) -> some View {
        let detail = count > 0 ? "미확인 \(count)건" : status ?? ""
        return Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 12))
                    .foregroundStyle(color).frame(height: 15)
                    .countBadge(count).dotBadge(status != nil)
                Text(title).font(.system(size: 10)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .help([title, detail].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    /// 'Usage' 옆 버전 칩 — (...) 메뉴의 "업데이트 확인"을 대체하는 단일 진입점.
    /// 평소엔 현재 버전을 회색 텍스트로 표시하고, feed에 더 높은 버전이 있으면 주황 캡슐 +
    /// 위 화살표 + 최신 버전으로 강하게 강조하고 **깜빡여서** 업데이트 필요를 한눈에 알린다.
    /// 어느 상태든 클릭하면 Sparkle 업데이트 확인이 열린다.
    /// 현재 버전이 nil인 dev(`swift run`) 빌드에서는 칩 자체를 숨긴다.
    /// 버전 칩 깜빡임 주기(초). 켜짐/꺼짐이 각각 이 시간만큼 유지된다.
    private static let blinkPeriod: TimeInterval = 0.7

    @ViewBuilder
    private var versionChip: some View {
        if let v = vm.currentVersion {
            Button {
                Updater.shared.checkForUpdates()
            } label: {
                Group {
                    if vm.updateAvailable {
                        // 업데이트 필요 — 주황 캡슐로 확실히 시선을 끈다.
                        let capsule = HStack(spacing: 2) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text("v\(vm.latestVersion ?? v)")
                                .font(.system(size: 9, weight: .bold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.orange))

                        if reduceMotion {
                            capsule
                        } else {
                            // 깜빡임 — `@State` + repeatForever 대신 시각 기반으로 계산한다. 이 뷰는
                            // 폴링/`now` 틱마다 다시 그려지는데, 상태 기반 반복 애니메이션은 리렌더에
                            // 끊기거나 중복 기동되는 일이 있어 다른 화면들(GuildOfficeView 등)과 같은
                            // TimelineView 관례를 따른다. 0.7s마다 on/off, 전환은 0.4s 페이드.
                            TimelineView(.animation(minimumInterval: Self.blinkPeriod,
                                                    paused: !windowIsVisible)) { ctx in
                                let on = Int(ctx.date.timeIntervalSinceReferenceDate / Self.blinkPeriod) % 2 == 0
                                capsule
                                    .opacity(on ? 1 : 0.35)
                                    .animation(.easeInOut(duration: 0.4), value: on)
                            }
                        }
                    } else {
                        // 최신 — 현재 버전을 조용히 표시.
                        Text("v\(v)")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(vm.updateAvailable
                  ? "\(vm.latestVersion ?? "") 업데이트 가능 — 클릭하여 업데이트"
                  : "현재 최신 버전 v\(v) — 클릭하여 업데이트 확인")
        }
    }
}

// MARK: - Shared helpers

enum SectionFormat {
    static func pct(_ v: Double?) -> String {
        guard let v else { return "–" }
        return "\(Int(v.rounded()))%"
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    static func relative(_ d: Date, now: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: now)
    }

    /// 차트 데이터 부족 시 표시 — 첫 폴링 직후(~5s), 윈도우 reset 직후 첫 폴링 전,
    /// fiveHourPct=0 같이 라인 그래프가 비어 보이는 케이스에 사용. 빈 영역만 두면
    /// 사용자가 "앱이 멈췄나" 혼란 가능 — 명시적 안내로 진행 상태 알림.
    @ViewBuilder
    static func chartEmptyState(_ message: String = "데이터 수집 중...") -> some View {
        HStack {
            Spacer()
            Text(message)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(height: 44)
    }

    static func barColor(_ v: Double?) -> Color {
        guard let v else { return .blue }
        if v >= 80 { return .red }
        if v >= 60 { return .orange }
        return .blue
    }

    // 0% 녹색 → 100% 빨강으로 hue를 선형 보간. 100% 초과는 100%로 cap.
    static func continuousColor(_ v: Double?) -> Color {
        guard let v else { return .secondary }
        let clamped = max(0, min(100, v)) / 100
        let hue = 0.33 * (1 - clamped)
        return Color(hue: hue, saturation: 0.75, brightness: 0.9)
    }

    static func paceColor(_ projected: Double?) -> Color {
        guard let p = projected else { return .secondary }
        if p >= 100 { return .red }
        if p >= 80  { return .orange }
        return .secondary
    }

    static func thresholdLineColor(_ t: Int) -> Color {
        if t >= 100 { return .red }
        if t >= 80  { return .orange }
        return .secondary
    }

    static func paceText(projected: Double?, exhaustionAt: Date?, now: Date) -> String? {
        guard let p = projected else { return nil }
        let pInt = Int(p.rounded())
        if let exhaust = exhaustionAt {
            let remaining = exhaust.timeIntervalSince(now)
            return "예상 \(pInt)% · \(countdown(remaining)) 후 한도"
        }
        return "예상 \(pInt)%"
    }
}

// 접힌 헤더의 요약 텍스트 뒤에 사용량 비례 게이지를 깐다.
fileprivate struct CollapsedGauge: View {
    let text: String
    let pct: Double?
    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: AppRadius.sm)
                            .fill(.secondary.opacity(0.12))
                        if let p = pct {
                            RoundedRectangle(cornerRadius: AppRadius.sm)
                                .fill(SectionFormat.continuousColor(p).opacity(0.45))
                                .frame(width: geo.size.width * min(1, max(0, p) / 100))
                        }
                    }
                }
            )
    }
}

struct PaceLine: View {
    var projected: Double?
    var exhaustionAt: Date?
    var now: Date
    var body: some View {
        if let text = SectionFormat.paceText(projected: projected, exhaustionAt: exhaustionAt, now: now) {
            Text(text)
                .font(.system(size: 9))
                .foregroundStyle(SectionFormat.paceColor(projected))
                .monospacedDigit()
        }
    }
}

// MARK: - Claude section

struct ClaudeSection: View {
    @ObservedObject var vm: ViewModel
    @ObservedObject var settings = Settings.shared
    var onLogin: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if !vm.claudeCollapsed {
                if vm.claudeNeedsLogin {
                    loginPrompt
                } else {
                    usageBody
                    sparkline
                    footer
                }
            }
        }
    }

    private var header: some View {
        sectionHeader(
            title: "Claude",
            isCollapsed: vm.claudeCollapsed,
            onToggle: { vm.claudeCollapsed.toggle() },
            planBadge: vm.claudeCurrent?.planName,
            summary: summary,
            showOnlySummary: vm.claudeNeedsLogin,
            gaugePct: collapsedPct
        )
    }

    private var summary: String {
        if vm.claudeNeedsLogin { return "로그인 필요" }
        let weekly = "주간 \(SectionFormat.pct(vm.claudeCurrent?.sevenDayPct))"
        // 5h가 없는 계정(인증된 Ultra)은 "5h —"를 보여줄 이유가 없다.
        return vm.claudeUsesFiveHour
            ? "5h \(SectionFormat.pct(vm.claudeCurrent?.fiveHourPct)) · \(weekly)"
            : weekly
    }

    private var collapsedPct: Double? {
        [vm.claudeCurrent?.fiveHourPct, vm.claudeCurrent?.sevenDayPct]
            .compactMap { $0 }
            .max()
    }

    private var loginPrompt: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("claude.ai 로그인이 필요해요")
                .font(.system(size: 11))
            // "왜 Claude 연동?" — 게임만 보고 온 사용자를 위한 이유 안내. 사용량이 곧 게임 재화다.
            Text("사용량이 곧 펫·아레나의 재화(코인·VP)예요 — 로그인하면 집계가 시작됩니다.")
                .font(.system(size: 9)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onLogin) {
                Text("로그인").frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
    }

    /// 대표 창(5h, 없으면 주간)을 큰 숫자로. 인증된 Ultra는 5h 창이 없어 주간이 대표가 된다.
    private var usageBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(SectionFormat.pct(vm.claudePrimaryPct))
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(vm.claudePrimaryLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                if let reset = vm.claudePrimaryResetAt {
                    ResetBadge(reset: reset, now: vm.now)
                }
            }
            ProgressView(value: min(1, (vm.claudePrimaryPct ?? 0) / 100))
                .progressViewStyle(.linear)
                .tint(SectionFormat.barColor(vm.claudePrimaryPct))
            if settings.showPace {
                PaceLine(projected: vm.claudePrimaryProjectedPct, exhaustionAt: vm.claudePrimaryExhaustionAt, now: vm.now)
            }
            HStack(alignment: .top, spacing: 12) {
                // 보조 창 — 5h가 대표일 때만 주간을 따로 보여준다(주간이 대표면 위 큰 숫자와 중복).
                if vm.claudeUsesFiveHour {
                    smallStat("주간", vm.claudeCurrent?.sevenDayPct)
                    if settings.showPace,
                       let _ = vm.claude7dProjectedPct {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("주간 페이스")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            PaceLine(projected: vm.claude7dProjectedPct, exhaustionAt: vm.claude7dExhaustionAt, now: vm.now)
                        }
                    }
                }
                // 모델 한정 주간 한도(Fable 등) — 전체 주간과 별개로 먼저 차는 한도라 항상 노출.
                if let scoped = vm.claudeCurrent?.scopedWeeklyPct {
                    smallStat("\(vm.claudeCurrent?.scopedWeeklyLabel ?? "모델") 주간", scoped)
                }
            }
        }
    }

    @ViewBuilder
    private func smallStat(_ label: String, _ value: Double?) -> some View { smallStatView(label, value) }


    private var sparkline: some View {
        Group {
            // 현재 대표 창(5h, 없으면 주간)에 속하는 점만 — 이전(만료) 창이 섞이면 두 세션 사이
            // 수시간 빈 구간을 가로지르는 대각선 + 색칠 튐이 생긴다. (ViewModel 헬퍼 참조)
            // pct=0/nil 도 여기서 함께 제외된다.
            let validData: [(Date, Double)] = ViewModel.claudePrimarySeries(Array(vm.claudeHistory.suffix(48)))
            if validData.count >= 2 {
                let values = validData.map(\.1)
                let dataMax = values.max() ?? 0
                let (ymax, yValues) = pctYTicks(dataMax: dataMax)
                let span = validData.last!.0.timeIntervalSince(validData.first!.0)
                let tickFormat: Date.FormatStyle = span < 24 * 3600
                    ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute()
                    : .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted))

                Chart {
                    ForEach(validData, id: \.0) { item in
                        AreaMark(
                            x: .value("t", item.0),
                            y: .value("v", item.1)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(claudeTheme.gradient(pct: vm.claudePrimaryPct, threshold: petAnxietyAt))
                        LineMark(
                            x: .value("t", item.0),
                            y: .value("v", item.1)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(claudeTheme.lineColor)
                    }
                    if settings.notifyEnabled {
                        ForEach(settings.notifyThresholds.filter { Double($0) <= ymax }, id: \.self) { t in
                            RuleMark(y: .value("threshold", Double(t)))
                                .foregroundStyle(SectionFormat.thresholdLineColor(t).opacity(0.5))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        }
                    }
                }
                .chartYScale(domain: 0...ymax)
                .sparklineYAxis(values: yValues, format: { "\(Int($0))" })
                .sparklineXAxis(format: tickFormat)
                // 차트 라인이 그려지는 validData와 동일한 범위를 펫에 전달.
                // 다른 데이터(예: recent 0% 포함)를 넘기면 펫의 x-도메인이 차트보다 넓어져
                // plot 좌/우로 빠져나간다.
                .chartTerrainDecor(enabled: settings.petClaudeEnabled && !settings.ownedPets.isEmpty, theme: claudeTheme)
                .chartPet(
                    enabled: settings.petClaudeEnabled && !settings.ownedPets.isEmpty,
                    points: validData,
                    party: settings.petClaudeParty,
                    equippedEffects: { settings.equippedEffects[$0] ?? [] },
                    pct: vm.claudePrimaryPct,
                    anxietyAt: petAnxietyAt,
                    bigDropThreshold: settings.bigDropThreshold,
                    weather: vm.effectiveWeather,
                    season: vm.activeSeason,
                    wellnessNudge: vm.wellnessNudge,
                    onDismissWellness: { vm.dismissWellnessNudge() }
                )
                .frame(height: 44)
            } else {
                SectionFormat.chartEmptyState()
            }
        }
    }

    private var petAnxietyAt: Double { settings.petAnxietyThreshold }

    private var claudeTheme: PetTheme {
        settings.themeClaudeOverride ?? PetTheme.defaultFor(settings.petClaudeKind)
    }

    private var footer: some View {
        SectionFooter(lastSuccess: vm.claudeLastSuccess, now: vm.now,
                      error: vm.claudeError, showError: !vm.claudeNeedsLogin)
    }
}

// MARK: - Cursor section

struct CursorSection: View {
    @ObservedObject var vm: ViewModel
    @ObservedObject var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if !vm.cursorCollapsed {
                if vm.cursorNeedsSetup {
                    setupPrompt
                } else {
                    usageBody
                    sparkline
                    footer
                }
            }
        }
    }

    private var header: some View {
        let plan = vm.cursorCurrent?.planName.flatMap { $0.isEmpty ? nil : prettyCursorPlan($0) }
        return sectionHeader(
            title: "Cursor",
            isCollapsed: vm.cursorCollapsed,
            onToggle: { vm.cursorCollapsed.toggle() },
            planBadge: plan,
            summary: summary,
            showOnlySummary: vm.cursorNeedsSetup || vm.cursorCurrent == nil,
            gaugePct: vm.cursorCurrentPct
        )
    }

    private func prettyCursorPlan(_ s: String) -> String {
        // "ultra" → "Ultra", "pro" → "Pro"
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }

    private var summary: String {
        if vm.cursorNeedsSetup { return "앱 로그인 필요" }
        guard let c = vm.cursorCurrent else { return "–" }
        if c.plan == .ultra, let cents = c.totalCents {
            return "$\(dollars(cents)) / $400"
        }
        if let req = c.totalRequests {
            if let max = c.maxRequests, max > 0 {
                return "\(req) / \(max) req"
            }
            return "\(req) req"
        }
        return "–"
    }

    private var setupPrompt: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Cursor 앱에 로그인해주세요.")
                .font(.system(size: 11))
            Text("앱 설치/로그인 후 자동 연동됩니다.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private var usageBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                if let c = vm.cursorCurrent {
                    if c.plan == .ultra, let cents = c.totalCents {
                        Text("$\(dollars(cents))")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        if let maxC = c.maxCents, maxC > 0 {
                            Text("/ $\(Int(maxC / 100))")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else if let req = c.totalRequests {
                        Text("\(req)")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        if let max = c.maxRequests, max > 0 {
                            Text("/ \(max)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Text("req")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let reset = vm.cursorCurrent?.resetAt {
                    ResetBadge(reset: reset, now: vm.now)
                }
            }
            if let c = vm.cursorCurrent {
                if c.plan == .ultra, let cents = c.totalCents, let maxC = c.maxCents, maxC > 0 {
                    let pct = cents / maxC
                    ProgressView(value: min(1, pct))
                        .progressViewStyle(.linear)
                        .tint(SectionFormat.barColor(pct * 100))
                } else if let req = c.totalRequests, let max = c.maxRequests, max > 0 {
                    let pct = Double(req) / Double(max)
                    ProgressView(value: min(1, pct))
                        .progressViewStyle(.linear)
                        .tint(SectionFormat.barColor(pct * 100))
                }
            }
            if settings.showPace {
                PaceLine(projected: vm.cursorProjectedPct, exhaustionAt: vm.cursorExhaustionAt, now: vm.now)
            }
        }
    }

    private func dollars(_ cents: Double) -> String {
        let d = cents / 100.0
        return d >= 100 ? String(format: "%.0f", d) : String(format: "%.2f", d)
    }

    private var sparkline: some View {
        let isUltra = (vm.cursorCurrent?.plan ?? .unknown) == .ultra
        return Group {
            if isUltra {
                ultraCumulativeChart
            } else {
                proRequestsChart
            }
        }
    }

    private func buildCumulativePoints() -> [(Date, Double)] {
        // 이전엔 (periodStart, 0) 을 prepend 했지만,
        // 첫 이벤트까지 라인이 y=0 평지가 되어 area가 텅 비어 보이는 문제 발생.
        // 차트 x-도메인은 첫 이벤트 ~ vm.now 로 자연스럽게 잡히게 함.
        //
        // 누적 시계열 본체는 ViewModel이 cursorEvents 변경 시에만 재계산해 캐시
        // (sort + 누적 + 다운샘플 — `ViewModel.cumulativeSeries`). 여기서는 현재 시각
        // 점만 덧붙인다. vm.now가 1초마다 갱신돼 이 함수가 매초 불리므로, 전체 재구성을
        // 렌더 hot path에서 제거한 것.
        var points = vm.cursorCumulativeSeries
        let lastTotal = points.last?.1 ?? 0
        let nowTotal = (vm.cursorCurrent?.totalCents).map { $0 / 100.0 } ?? lastTotal
        points.append((vm.now, max(lastTotal, nowTotal)))
        return points
    }

    // Ultra: 서버 이벤트 기반 누적 $ 차트
    private var ultraCumulativeChart: some View {
        let points = buildCumulativePoints()
        return Group {
            if points.count >= 2 {
                let dataMax = (points.map(\.1).max() ?? 0)
                let (ymax, yValues) = niceYMax(dataMax: dataMax)

                let span = points.last!.0.timeIntervalSince(points.first!.0)
                let tickFormat: Date.FormatStyle = span < 24 * 3600
                    ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute()
                    : .dateTime.month(.twoDigits).day(.twoDigits)

                let maxDollars = (vm.cursorCurrent?.maxCents ?? 0) / 100.0
                let thresholdLines: [(Int, Double)] = (settings.notifyEnabled && maxDollars > 0)
                    ? settings.notifyThresholds.compactMap { t in
                        let d = Double(t) / 100.0 * maxDollars
                        return d <= ymax ? (t, d) : nil
                      }
                    : []
                Chart {
                    ForEach(Array(points.enumerated()), id: \.offset) { (_, p) in
                        AreaMark(
                            x: .value("t", p.0),
                            y: .value("$", p.1)
                        )
                        // line과 동일한 stepEnd로 통일.
                        // 다른 보간이면 segment마다 사다리꼴 빈 곳이 생김.
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(cursorTheme.gradient(pct: vm.cursorCurrentPct, threshold: petAnxietyAt))
                        LineMark(
                            x: .value("t", p.0),
                            y: .value("$", p.1)
                        )
                        .interpolationMethod(.stepEnd)
                        .foregroundStyle(cursorTheme.lineColor)
                    }
                    ForEach(thresholdLines, id: \.0) { (t, d) in
                        RuleMark(y: .value("threshold", d))
                            .foregroundStyle(SectionFormat.thresholdLineColor(t).opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .chartYScale(domain: 0...ymax)
                .sparklineYAxis(values: yValues, format: { "$\(Int($0))" })
                .sparklineXAxis(format: tickFormat)
                .chartTerrainDecor(enabled: settings.petCursorEnabled && !settings.ownedPets.isEmpty, theme: cursorTheme)
                .chartPet(
                    enabled: settings.petCursorEnabled && !settings.ownedPets.isEmpty,
                    points: points,
                    party: settings.petCursorParty,
                    equippedEffects: { settings.equippedEffects[$0] ?? [] },
                    pct: vm.cursorCurrentPct,
                    anxietyAt: petAnxietyAt,
                    bigDropThreshold: settings.bigDropThreshold,
                    weather: vm.effectiveWeather,
                    season: vm.activeSeason,
                    wellnessNudge: vm.wellnessNudge,
                    onDismissWellness: { vm.dismissWellnessNudge() }
                )
                .frame(height: 44)
            } else {
                SectionFormat.chartEmptyState()
            }
        }
    }

    // Pro/Free: 폴링 스냅샷의 request 수 기반 차트
    private var proRequestsChart: some View {
        Group {
            let recent = Array(vm.cursorHistory.suffix(96))
            // nil 또는 0 totalRequests 스냅샷 제거 (0은 라인을 y=0 평지로 만들어 AreaMark가 텅 빔).
            // 같은 초 중복 폴은 ForEach(id: \.0) id 충돌로 삼각형 노치를 만드므로 합친다.
            let validData: [(Date, Double)] = ViewModel.dedupAdjacentByTime(recent.compactMap { s in
                s.totalRequests.flatMap { v in v > 0 ? (s.takenAt, Double(v)) : nil }
            })
            if validData.count >= 2 {
                let dataMax = (validData.map(\.1).max() ?? 0)
                let (ymax, yValues) = niceYMax(dataMax: dataMax)

                let span = validData.last!.0.timeIntervalSince(validData.first!.0)
                let tickFormat: Date.FormatStyle = span < 24 * 3600
                    ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute()
                    : .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted))

                let maxReq = Double(vm.cursorCurrent?.maxRequests ?? 0)
                let thresholdLines: [(Int, Double)] = (settings.notifyEnabled && maxReq > 0)
                    ? settings.notifyThresholds.compactMap { t in
                        let r = Double(t) / 100.0 * maxReq
                        return r <= ymax ? (t, r) : nil
                      }
                    : []
                Chart {
                    ForEach(validData, id: \.0) { item in
                        AreaMark(
                            x: .value("t", item.0),
                            y: .value("v", item.1)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(cursorTheme.gradient(pct: vm.cursorCurrentPct, threshold: petAnxietyAt))
                        LineMark(
                            x: .value("t", item.0),
                            y: .value("v", item.1)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(cursorTheme.lineColor)
                    }
                    ForEach(thresholdLines, id: \.0) { (t, r) in
                        RuleMark(y: .value("threshold", r))
                            .foregroundStyle(SectionFormat.thresholdLineColor(t).opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .chartYScale(domain: 0...ymax)
                .sparklineYAxis(values: yValues, format: { "\(Int($0))" })
                .sparklineXAxis(format: tickFormat)
                .chartTerrainDecor(enabled: settings.petCursorEnabled && !settings.ownedPets.isEmpty, theme: cursorTheme)
                .chartPet(
                    enabled: settings.petCursorEnabled && !settings.ownedPets.isEmpty,
                    points: validData,
                    party: settings.petCursorParty,
                    equippedEffects: { settings.equippedEffects[$0] ?? [] },
                    pct: vm.cursorCurrentPct,
                    anxietyAt: petAnxietyAt,
                    bigDropThreshold: settings.bigDropThreshold,
                    weather: vm.effectiveWeather,
                    season: vm.activeSeason,
                    wellnessNudge: vm.wellnessNudge,
                    onDismissWellness: { vm.dismissWellnessNudge() }
                )
                .frame(height: 44)
            } else {
                SectionFormat.chartEmptyState()
            }
        }
    }

    private var petAnxietyAt: Double { settings.petAnxietyThreshold }

    private var cursorTheme: PetTheme {
        settings.themeCursorOverride ?? PetTheme.defaultFor(settings.petCursorKind)
    }

    private var footer: some View {
        SectionFooter(lastSuccess: vm.cursorLastSuccess, now: vm.now,
                      error: vm.cursorError, showError: !vm.cursorNeedsSetup)
    }
}

// MARK: - Codex section
//
// PR2(표시) — 펫 차트/코인 적립 없이 게이지+스파크라인만. 펫·경제 통합은 PR3.
// 주력 창: Plus/Pro는 5h, free는 monthly (ViewModel.codexPrimary*).

struct CodexSection: View {
    @ObservedObject var vm: ViewModel
    @ObservedObject var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if !vm.codexCollapsed {
                usageBody
                sparkline
                footer
            }
        }
    }

    private var header: some View {
        sectionHeader(
            title: "Codex",
            isCollapsed: vm.codexCollapsed,
            onToggle: { vm.codexCollapsed.toggle() },
            planBadge: vm.codexCurrent?.planName.map(prettyPlan),
            summary: summary,
            showOnlySummary: false,
            gaugePct: collapsedPct
        )
    }

    private func prettyPlan(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }

    private var summary: String {
        guard vm.codexCurrent != nil else { return "–" }
        switch vm.codexPrimaryWindow {
        case .fiveHour:
            return "5h \(SectionFormat.pct(vm.codexCurrent?.fiveHourPct)) · 주간 \(SectionFormat.pct(vm.codexCurrent?.sevenDayPct))"
        case .weekly:
            return "주간 \(SectionFormat.pct(vm.codexCurrent?.sevenDayPct))"
        case .monthly, .none:
            return "월간 \(SectionFormat.pct(vm.codexCurrent?.monthlyPct))"
        }
    }

    private var collapsedPct: Double? {
        [vm.codexCurrent?.fiveHourPct, vm.codexCurrent?.sevenDayPct, vm.codexCurrent?.monthlyPct]
            .compactMap { $0 }.max()
    }

    private var usageBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(SectionFormat.pct(vm.codexPrimaryPct))
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(vm.codexPrimaryLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                if let reset = vm.codexPrimaryResetAt {
                    ResetBadge(reset: reset, now: vm.now)
                }
            }
            ProgressView(value: min(1, (vm.codexPrimaryPct ?? 0) / 100))
                .progressViewStyle(.linear)
                .tint(SectionFormat.barColor(vm.codexPrimaryPct))
            if settings.showPace {
                PaceLine(projected: vm.codexPrimaryProjectedPct, exhaustionAt: vm.codexPrimaryExhaustionAt, now: vm.now)
            }
            // 보조 창 — Plus/Pro의 주간(7d). free는 monthly 단일이라 생략.
            if vm.codexUsesFiveHour {
                HStack(alignment: .top, spacing: 12) {
                    smallStat("주간", vm.codexCurrent?.sevenDayPct)
                    if settings.showPace, vm.codex7dProjectedPct != nil {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("주간 페이스")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            PaceLine(projected: vm.codex7dProjectedPct, exhaustionAt: vm.codex7dExhaustionAt, now: vm.now)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func smallStat(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(SectionFormat.pct(value))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
        }
    }

    private var sparkline: some View {
        Group {
            // codexPrimarySeries: 5h(Plus/Pro) 또는 monthly(free)를 현재 창으로 필터한 시계열.
            let validData = ViewModel.codexPrimarySeries(Array(vm.codexHistory.suffix(48)))
            if validData.count >= 2 {
                let values = validData.map(\.1)
                let dataMax = values.max() ?? 0
                let (ymax, yValues) = pctYTicks(dataMax: dataMax)
                let span = validData.last!.0.timeIntervalSince(validData.first!.0)
                let tickFormat: Date.FormatStyle = span < 24 * 3600
                    ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute()
                    : .dateTime.month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted))
                Chart {
                    ForEach(validData, id: \.0) { item in
                        AreaMark(x: .value("t", item.0), y: .value("v", item.1))
                            .interpolationMethod(.linear)
                            .foregroundStyle(codexTheme.gradient(pct: vm.codexPrimaryPct, threshold: petAnxietyAt))
                        LineMark(x: .value("t", item.0), y: .value("v", item.1))
                            .interpolationMethod(.linear)
                            .foregroundStyle(codexTheme.lineColor)
                    }
                    if settings.notifyEnabled {
                        ForEach(settings.notifyThresholds.filter { Double($0) <= ymax }, id: \.self) { t in
                            RuleMark(y: .value("threshold", Double(t)))
                                .foregroundStyle(SectionFormat.thresholdLineColor(t).opacity(0.5))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        }
                    }
                }
                .chartYScale(domain: 0...ymax)
                .sparklineYAxis(values: yValues, format: { "\(Int($0))" })
                .sparklineXAxis(format: tickFormat)
                .chartTerrainDecor(enabled: settings.petCodexEnabled && !settings.ownedPets.isEmpty, theme: codexTheme)
                .chartPet(
                    enabled: settings.petCodexEnabled && !settings.ownedPets.isEmpty,
                    points: validData,
                    party: settings.petCodexParty,
                    equippedEffects: { settings.equippedEffects[$0] ?? [] },
                    pct: vm.codexPrimaryPct,
                    anxietyAt: petAnxietyAt,
                    bigDropThreshold: settings.bigDropThreshold,
                    weather: vm.effectiveWeather,
                    season: vm.activeSeason,
                    wellnessNudge: vm.wellnessNudge,
                    onDismissWellness: { vm.dismissWellnessNudge() }
                )
                .frame(height: 44)
            } else {
                SectionFormat.chartEmptyState()
            }
        }
    }

    private var footer: some View {
        SectionFooter(lastSuccess: vm.codexLastSuccess, now: vm.now,
                      error: vm.codexError, showError: !vm.codexNeedsSetup)
    }

    private var petAnxietyAt: Double { settings.petAnxietyThreshold }
    private var codexTheme: PetTheme {
        settings.themeCodexOverride ?? PetTheme.defaultFor(settings.petCodexKind)
    }
}

struct PlanBadge: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.sm)
                    .fill(.secondary.opacity(0.15))
            )
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
