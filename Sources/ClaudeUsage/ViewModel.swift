import Foundation
import Combine
import AppKit

/// `dismissWellnessNudge`의 결과. 호출 측 (WalkingCat)에서 코인 popping
/// 애니메이션을 띄울지 결정하는 데 사용.
enum WellnessDismissResult {
    case rewarded(Int)   // 보상 받은 코인 수
    case noReward
}

@MainActor
final class ViewModel: ObservableObject {
    /// `.boardSeen` 알림 핸들러가 boardUnreadCount를 0으로 만들기 위해 필요한 약한 참조.
    /// ViewModel 인스턴스는 App.swift에서 1개만 만들어지고 process 수명 동안 유지되므로
    /// 여기 둔 weak ref가 늘 살아있음. multi-instance를 만들면 마지막 init이 이긴다.
    fileprivate static weak var sharedRef: ViewModel?

    // Claude
    @Published var claudeCurrent: UsageSnapshot?
    @Published var claudeHistory: [UsageSnapshot] = []
    @Published var claudeLoading: Bool = false
    @Published var claudeError: String?
    @Published var claudeLastSuccess: Date?
    @Published var claudeNeedsLogin: Bool = false

    // Cursor
    @Published var cursorCurrent: CursorSnapshot?
    @Published var cursorHistory: [CursorSnapshot] = []
    @Published var cursorEvents: [CursorEvent] = [] {        // 현재 billing 기간 이벤트 (시간순)
        didSet { cursorCumulativeSeries = Self.cumulativeSeries(events: cursorEvents) }
    }
    /// Ultra 누적 차트용 시계열 (달러 단위, 다운샘플 완료). cursorEvents 변경 시에만 재계산 —
    /// 이전엔 MainView가 매 렌더(1s now tick 포함)마다 전체 sort + 누적 재구성을 했다.
    @Published private(set) var cursorCumulativeSeries: [(Date, Double)] = []
    @Published var cursorLoading: Bool = false
    @Published var cursorError: String?
    @Published var cursorLastSuccess: Date?
    @Published var cursorNeedsSetup: Bool = false   // Cursor 앱 미설치/미로그인

    // Codex (OpenAI) — 선택적 소스. codexCurrent == nil 이면 미사용으로 보고 UI 섹션 자체를 숨긴다.
    @Published var codexCurrent: CodexSnapshot?
    @Published var codexHistory: [CodexSnapshot] = []
    @Published var codexLoading: Bool = false
    @Published var codexError: String?
    @Published var codexLastSuccess: Date?
    @Published var codexNeedsSetup: Bool = false    // ~/.codex/auth.json 없음/미인증

    // Shared
    @Published var now: Date = Date()

    // 앱 버전 — 메인 패널 버전 칩용. current는 Info.plist(불변), latest는 appcast fetch 결과(폴링마다 갱신).
    let currentVersion: String? = Updater.currentVersion
    @Published var latestVersion: String?
    /// 설치 버전보다 feed 최신 버전이 높을 때만 true — 칩의 강조/화살표 표시 조건.
    var updateAvailable: Bool { Updater.isUpdateAvailable(current: currentVersion, latest: latestVersion) }

    // 날씨 파티클 — 현재 선택 위치의 실제 날씨. 기본 .clear(파티클 없음).
    @Published var weather: WeatherCondition = .clear
    /// 강수/강설량 기반 강도(0...1). 파티클 밀도를 비례시킴. clear면 의미 없음.
    @Published var weatherIntensity: Double = 1.0
    /// 날씨 갱신 캐시 — 마지막 fetch 시각/위치. 위치가 바뀌면 캐시 무시하고 즉시 갱신.
    private var lastWeatherFetchAt: Date?
    private var lastWeatherLocation: WeatherLocation?
    /// 날씨 갱신 주기 — 사용량(600s)과 분리. 30분이면 비/눈 전환을 충분히 따라감.
    private static let weatherRefreshInterval: TimeInterval = 1800
    /// 설정(위치/토글) 변경 구독 — 변경 즉시 날씨를 다시 가져온다.
    private var weatherCancellables = Set<AnyCancellable>()

    // 시즌 이벤트 — 지금 활성인 시즌. 폴링 tick마다 + 창 경계 시각에 + 설정 변경 시 재계산.
    // 소비자(MainView·메뉴바·WalkingCat)는 이 값의 필드만 읽는다. cf. docs/plans/seasonal-events.md
    @Published var activeSeason: Season? = nil
    private var seasonBoundaryTask: Task<Void, Never>?

    /// 메인 패널 파티클 — 실제 강수가 우선, 없으면 시즌 ambient(가랑눈). 날씨 효과 설정이 꺼져 있으면
    /// 둘 다 없음(파티클 자체를 거부한 사용자). nil이면 상위가 렌더하지 않는다.
    var ambientStyle: ParticleStyle? {
        guard Settings.shared.weatherEffectEnabled else { return nil }
        if let real = ParticleStyle.weather(weather, intensity: weatherIntensity) { return real }
        return activeSeason?.ambient
    }

    /// WalkingCat 날씨 대사 풀 조건 — 시즌 눈이 내리면 `.snow` 대사가 나온다.
    var effectiveWeather: WeatherCondition {
        weather != .clear ? weather : (ambientStyle?.quoteCondition ?? .clear)
    }

    /// 활성 시즌 재계산 + 다음 창 경계(KST 00:00)에 1회 깨어나는 타이머. 0시 정각에 모자가 씌워지고 벗겨진다.
    func refreshSeason(now: Date = SeasonClock.now()) {
        let next = SeasonRegistry.active(now: now)
        if next != activeSeason { activeSeason = next }
        seasonBoundaryTask?.cancel()
        guard let boundary = SeasonRegistry.nextBoundary(after: now) else { return }
        // 하루 상한 — 경계가 멀면 매일 한 번 다시 계산(시계·타임존 변경에 대비).
        let delay = min(boundary.timeIntervalSince(now) + 1, 86_400)
        seasonBoundaryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(1, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.refreshSeason()
        }
    }

    // 펫이 외치는 휴식 권유 말풍선. nil이면 표시 안 함.
    // 최근 1시간 동안 거의 쉬지 않고 사용 중이고, 마지막 표시로부터 1시간 이상 지났을 때 설정됨.
    @Published var wellnessNudge: String?

    /// 메인 패널 진입점 옆의 미확인 글 카운트. polling cycle마다 board fetch → boardLastSeenAt
    /// 이후 + 본인 글 제외로 계산. BoardView가 윈도우 띄울 때 .boardSeen post로 즉시 0.
    @Published var boardUnreadCount: Int = 0
    /// 마지막 sync 시각 — 연속 호출 방지용. 메인 사이클은 resetAt 임박 시 sleep을 60초 미만으로
    /// 줄이는데(`nextPollDelay`의 resetGuard), 그때 sync까지 매번 따라가면 호출이 튄다.
    private var lastSyncAt: Date?
    /// 길드 로고 캐시 보강을 이미 시도했는지 — 실행당 1회로 묶는다 (`syncGuildLogoIfNeeded`).
    private var didAttemptGuildLogoSync = false
    /// sync 최소 간격. 위 resetGuard로 사이클이 촘촘해져도 이 간격은 지킨다.
    static let syncMinIntervalSec: TimeInterval = 120
    /// 비활성(패널·메뉴바 모두 숨김) 상태의 claim 체크 시각 — 자체 스로틀용.
    private var lastIdleClaimCheckAt: Date?
    /// 비활성 상태 claim 체크 간격. 비활성 루프는 30초마다 도는데(wake 감지용) 거기에 claim을
    /// 그대로 걸면 재시도가 20배로 튄다. leaderboard fetch 자체는 아래 별도 스로틀이 맡는다.
    static let idleClaimCheckIntervalSec: TimeInterval = 600

    /// 보상 claim 확인용 leaderboard fetch의 최소 간격.
    ///
    /// 정산은 주 1회·월 1회인데 폴링(600s)마다 10KB짜리 전체 리더보드를 받고 있었다 —
    /// 실측상 Edge Function 호출의 약 35%, Egress의 대부분이 이 한 호출이었다. 활성 사이클도
    /// 스로틀 대상이다(예전 주석은 "600s 간격이라 불필요"라고 봤지만, 확인하려는 이벤트의
    /// 주기가 주/월 단위라 600s는 과하다).
    ///
    /// 백그라운드 수령이 최대 이 간격만큼 늦어지는 게 유일한 대가다. 사용자가 랭킹 화면을 열면
    /// `runSync`의 leaderboard 섹션이 같은 claim 경로(`processPendingClaims`)를 즉시 태우므로,
    /// 눈으로 보고 있을 때의 반응성은 그대로다.
    static let claimLeaderboardIntervalSec: TimeInterval = 3600
    /// 마지막 claim용 leaderboard fetch 시각 — 활성·비활성 경로가 공유한다(따로 세면 간격이 무너진다).
    private var lastClaimLeaderboardAt: Date?
    @Published private(set) var enhanceRewards: RankingAPI.EnhanceStateResponse?
    @Published private(set) var enhanceRewardsDeviceID: String?
    @Published private(set) var enhanceRewardsLoadFailed = false
    private var isLoadingEnhanceRewards = false

    func refreshEnhanceRewards() async {
        let s = Settings.shared
        guard s.rankingRegistered, RankingAPI.isConfigured,
              !s.rankingDeviceID.isEmpty, !isLoadingEnhanceRewards,
              let key = Keychain.loadRankingHmacKey() else { return }
        let deviceID = s.rankingDeviceID
        isLoadingEnhanceRewards = true
        defer { isLoadingEnhanceRewards = false }
        do {
            let state = try await RankingAPI.shared.fetchEnhanceState(deviceId: deviceID, hmacKeyBase64: key)
            guard s.rankingRegistered, s.rankingDeviceID == deviceID else { return }
            enhanceRewards = state
            enhanceRewardsDeviceID = deviceID
            enhanceRewardsLoadFailed = false
        } catch {
            guard s.rankingDeviceID == deviceID else { return }
            enhanceRewardsLoadFailed = true
            DebugLog.log("VP reward history failed: \(error.localizedDescription)")
        }
    }

    /// 마지막 실행 시각 + 간격으로 "지금 돌릴 차례인지" 판정. 첫 호출(nil)은 항상 true.
    /// 주기 게이트를 쓰는 곳들이 같은 규칙을 공유하도록 순수 함수로 분리(테스트 대상).
    nonisolated static func isDue(lastAt: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastAt else { return true }
        return now.timeIntervalSince(lastAt) >= interval
    }
    /// Wellness 너지 표시 시각은 `Settings.lastWellnessShownAt`에 영구 저장 — 앱 재실행 시 1시간 쿨다운이 유지되어야 함 (#11).
    private var lastWellnessShownAt: Date? {
        get { Settings.shared.lastWellnessShownAt }
        set { Settings.shared.lastWellnessShownAt = newValue }
    }

    // Section collapse
    @Published var claudeCollapsed: Bool {
        didSet { AppEnv.defaults.set(claudeCollapsed, forKey: "section.claude.collapsed") }
    }
    @Published var cursorCollapsed: Bool {
        didSet { AppEnv.defaults.set(cursorCollapsed, forKey: "section.cursor.collapsed") }
    }
    @Published var codexCollapsed: Bool {
        didSet { AppEnv.defaults.set(codexCollapsed, forKey: "section.codex.collapsed") }
    }

    private var pollTask: Task<Void, Never>?
    /// 영속 history/events 백그라운드 로드 Task (issue #19-1). startPolling이 첫 cycle 전에
    /// 이 Task 완료를 await해 초기 로드와 첫 refresh append의 경합을 막는다.
    private var initialLoadTask: Task<Void, Never>?
    private var clockTimer: Timer?

    /// 펫 사용 시간 누적용 마지막 tick 시각. 앱 첫 실행 직후 nil → 첫 tick은 무크레딧 (앱 종료 중 시간을 보정).
    /// 인메모리만 — 재실행 시 다시 nil로 시작.
    private var lastPetUsageTickAt: Date?

    /// 한 번의 polling tick에서 펫 사용 시간으로 인정할 최대 초 (sleep/suspend 보호).
    /// 폴링 주기 600s × 2 = 1200s. 노트북 sleep 후 깨면 첫 tick은 1200s 까지만 인정.
    private static let petUsageMaxCreditPerTick: TimeInterval = 1200

    // MARK: - Bot-detection mitigations
    //
    // 비공식 endpoint 의존도가 높아 자동화 흔적을 최대한 흐리는 것이 사용자 계정 안전과 직결.
    // (1) jitter: 정확한 300/600s 간격은 robotic 패턴 → ±15% 무작위.
    // (2) backoff: 429/5xx 등 transient 실패 시 지수적 sleep 늘림.
    // (3) sleep gate: macOS sleep/wake 동안 폴링 중단 (깨자마자 폭주 방지).
    // (4) visibility gate: panel/menu bar 모두 안 보이면 폴링 skip.
    /// 폴링 cycle 직전 visibility 검사용 — App.swift가 panel show/orderOut 시 갱신.
    /// 실체는 `PollGate` — 뷰 레벨 폴링 루프도 같은 값을 봐야 해서 그쪽으로 옮겼다.
    var panelIsVisible: Bool {
        get { PollGate.panelIsVisible }
        set { PollGate.panelIsVisible = newValue }
    }
    /// 연속된 transient 실패 (429/5xx/network) 카운터. 성공 시 0으로 reset.
    /// sleep 시간을 2^min(n,4) 배 (최대 16x) 늘려서 endpoint에 부담 안 주게 backoff.
    private var consecutiveBackoffSteps: Int = 0
    /// refresh 메서드가 결과를 적어두는 per-source 플래그 — 한 cycle 완료 후 backoff 갱신에 사용.
    /// 인증 오류는 backoff 대상 아님 (재로그인이 필요한 사용자 액션).
    private var claudePollOutcome: PollOutcome = .success
    private var cursorPollOutcome: PollOutcome = .success
    private var codexPollOutcome: PollOutcome = .success
    /// 연속 schema-suspect 카운터. 임계 도달 시 NotificationManager로 1회 알림.
    /// success 시 0으로 reset, auth 에러는 카운터 유지(별개 사용자 액션).
    private var claudeSchemaSuspectCount: Int = 0
    private var cursorSchemaSuspectCount: Int = 0
    private var codexSchemaSuspectCount: Int = 0
    /// 알림 발사 임계 — N회 연속 schema-suspect 시 1회 발송.
    /// 폴링 600s × 3 = 30분 — 일시적 네트워크 jitter는 통과하고 진짜 변경만 잡힘.
    static let schemaSuspectThreshold: Int = 3

    /// jitter 적용 — robotic 일정한 간격을 깸. 짧은 sleep (< 60s, reset 직전) 은 그대로 둠.
    nonisolated static func applyJitter(_ baseSleep: TimeInterval) -> TimeInterval {
        guard baseSleep > 60 else { return baseSleep }
        let factor = Double.random(in: 0.85...1.15)
        return baseSleep * factor
    }

    /// 연속 실패 횟수 → sleep 배수. 0 → 1×, 1 → 2×, 2 → 4×, 3 → 8×, 4+ → 16×.
    nonisolated static func backoffMultiplier(steps: Int) -> Double {
        let capped = max(0, min(4, steps))
        return pow(2.0, Double(capped))
    }

    /// API endpoint가 깨졌을 가능성이 있다고 판단할 만한 에러인지 분류.
    /// - true: 응답 디코딩 실패 / 4xx (auth/429 제외) — 스키마·경로 변경 의심
    /// - false: 401/403(auth), 429/5xx/network(transient)
    /// 비공식 endpoint를 쓰는 만큼 변경 사실을 사용자에게 빨리 알리기 위한 신호 분류.
    nonisolated static func isSchemaSuspect(_ error: Error) -> Bool {
        guard let e = error as? PollingErrorClassifiable else { return false }
        if e.isDecodingFailure { return true }
        if let code = e.httpStatusCode {
            return (400..<500).contains(code) && code != 401 && code != 403 && code != 429
        }
        return false
    }

    init() {
        // 사용량 이벤트 ledger 등록 — GUI/TUI 모두 ViewModel 경유하므로 여기에 두면 두 모드 모두
        // 안전. UsageEventBus.register는 dedup이 있어 중복 호출 무해.
        UsageEventBus.shared.register(CoinLedger.shared)
        UsageEventBus.shared.register(VPLedger.shared)
        UsageEventBus.shared.register(StreakLedger.shared)
        UsageEventBus.shared.register(DailyUsageLedger.shared)
        UsageEventBus.shared.register(SeasonFlagLedger.shared)

        let d = AppEnv.defaults
        self.claudeCollapsed = d.bool(forKey: "section.claude.collapsed")
        self.cursorCollapsed = d.bool(forKey: "section.cursor.collapsed")
        self.codexCollapsed = d.bool(forKey: "section.codex.collapsed")

        // 시작 시 Keychain을 직접 읽지 않는다(프롬프트 유발). 첫 refresh가 needsLogin을 갱신함.
        self.claudeNeedsLogin = false

        // 영속 history/events 로드는 백그라운드로 분리 (issue #19-1).
        // 동기 loadRecent(특히 cursorEvents 20000 + sort)가 @MainActor init을 store queue.sync로
        // 블로킹해 콜드 스타트를 파일 크기에 비례해 악화시키던 것을 제거. UI는 빈 상태로 즉시 뜨고
        // 로드 완료 시 @Published 갱신. polling은 startPolling에서 이 Task 완료를 await한 뒤
        // 시작하므로 첫 refresh append와 경합하지 않는다.
        self.initialLoadTask = Task { [weak self] in await self?.loadPersistedHistory() }

        startClock()

        // BoardView가 윈도우 띄우면 즉시 unread를 0으로 — polling cycle을 기다리지 않게.
        // ViewModel은 process 수명이라 옵저버 토큰 미보관, weak ref로 self 캡처.
        ViewModel.sharedRef = self
        NotificationCenter.default.addObserver(forName: .boardSeen, object: nil, queue: .main) { _ in
            Task { @MainActor in
                Settings.shared.boardLastSeenAt = Date()
                ViewModel.sharedRef?.boardUnreadCount = 0
            }
        }

        // 날씨 위치/토글 변경을 구독 — 변경 즉시 fetch(force)해 설정 반영을 다음 폴링까지 기다리지 않게.
        // @Published는 willSet 시점에 발행되므로 Task로 비동기 디스패치해 최신 값을 읽는다.
        Publishers.Merge(
            Settings.shared.$weatherLocation.dropFirst().map { _ in () },
            Settings.shared.$weatherEffectEnabled.dropFirst().map { _ in () }
        )
        .sink { [weak self] in
            Task { @MainActor in await self?.refreshWeather(force: true) }
        }
        .store(in: &weatherCancellables)

        // 시즌 토글·운영 킬스위치 변경 → 즉시 재계산.
        Publishers.Merge(
            Settings.shared.$seasonalEffectsEnabled.dropFirst().map { _ in () },
            Settings.shared.$disabledSeasons.dropFirst().map { _ in () }
        )
        .sink { [weak self] in
            Task { @MainActor in self?.refreshSeason() }
        }
        .store(in: &weatherCancellables)
        refreshSeason()

        // 레포트에서 트레이너 카드(아바타·배경·칭호·프레임)를 바꾸면 서버 프로필을 즉시 push —
        // 코인 delta 없이 profileJson만 갱신해 랭킹 대시보드가 다음 코인 적립 cycle을 기다리지 않게.
        // 스와치를 연달아 누르므로 2s debounce로 마지막 상태만 전송(서버 submissions/트래픽 절약).
        Settings.shared.$trainerCard
            .dropFirst()
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in await self?.pushProfileNow() }
            }
            .store(in: &weatherCancellables)
    }

    /// 영속된 history/events를 백그라운드 스레드에서 읽어 @Published에 1회 반영 (issue #19-1).
    /// 파일 IO + cursorEvents 정렬을 `Task.detached`로 빼 @MainActor를 블로킹하지 않는다.
    /// startPolling이 `initialLoadTask`를 await한 뒤 첫 refresh를 돌리므로, 여기서의 대입이
    /// 폴링 append를 덮어쓰는 race는 없다.
    private func loadPersistedHistory() async {
        let loaded = await Task.detached(priority: .userInitiated) {
            let claude = SnapshotStore.claude.loadRecent()
            let cursor = SnapshotStore.cursor.loadRecent()
            let events = SnapshotStore.cursorEvents.loadRecent(limit: ViewModel.cursorEventsMemoryCap)
                .sorted { $0.timestamp < $1.timestamp }
            let codex = SnapshotStore.codex.loadRecent()
            return (claude, cursor, events, codex)
        }.value
        claudeHistory = loaded.0
        claudeCurrent = loaded.0.last
        claudeLastSuccess = loaded.0.last?.takenAt
        cursorHistory = loaded.1
        cursorCurrent = loaded.1.last
        cursorLastSuccess = loaded.1.last?.takenAt
        cursorEvents = loaded.2
        codexHistory = loaded.3
        codexCurrent = loaded.3.last
        codexLastSuccess = loaded.3.last?.takenAt
    }

    func startClock() {
        clockTimer?.invalidate()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.now = Date()
                self.evaluateWellnessNudge()
                self.expireWellnessNudgeIfNeeded()
            }
        }
    }

    /// reward window(5분)가 지나면 nudge 자동 사라짐. 클릭 안 해도 시간 지나면 reset —
    /// 이슈 #9: "30초 지나면 메세지 사라지게" 후속으로 reward window와 동기화해 5분 후 자동 dismiss.
    private func expireWellnessNudgeIfNeeded() {
        guard wellnessNudge != nil,
              let shownAt = lastWellnessShownAt,
              Date().timeIntervalSince(shownAt) >= Self.wellnessRewardWindow else { return }
        wellnessNudge = nil
    }

    // MARK: - Wellness nudge

    // 1시간 동안 거의 쉬지 않고 사용 중이면 휴식 권유 말풍선을 띄운다.
    // 5분 폴링 간격이라 1시간 = 12 스냅샷, 그 중 flat(델타 < 0.1%)이 2개 이하일 때 "계속 일하는 중"으로 본다.
    // 한 번 띄우면 1시간 쿨다운.
    static let wellnessIntervalSec: TimeInterval = 60 * 60
    /// nudge 표시 후 이 시간 내에 클릭하면 보상 (5분 버퍼).
    static let wellnessRewardWindow: TimeInterval = 5 * 60
    /// 보상 코인 — 표시 직후 +500에서 시작해 1분간 지수감쇠로 +30까지 떨어지고, 이후 유지시간
    /// (5분) 끝까지 +30 고정. 빨리 반응할수록 보상이 크다.
    static let wellnessRewardMax: Int = 500
    static let wellnessRewardMin: Int = 30
    /// 감쇠 구간 — 이 시간 동안 max→min, 이후엔 min 고정.
    static let wellnessDecaySec: TimeInterval = 60
    /// 지수감쇠 시간상수(초). 작을수록 초반에 급히 깎인다. decaySec 안에서 충분히 수렴.
    static let wellnessDecayTau: TimeInterval = 15

    /// 표시 후 경과 시간(elapsed)에 따른 보상 코인.
    /// 0초 → max, decaySec(1분)에 정확히 min으로 수렴하는 정규화 지수감쇠. 이후는 min 고정.
    static func wellnessReward(elapsed: TimeInterval) -> Int {
        let lo = Double(wellnessRewardMin), hi = Double(wellnessRewardMax)
        if elapsed <= 0 { return wellnessRewardMax }
        if elapsed >= wellnessDecaySec { return wellnessRewardMin }
        let k = 1.0 / wellnessDecayTau
        let e = exp(-k * elapsed)
        let eEnd = exp(-k * wellnessDecaySec)
        let norm = (e - eEnd) / (1 - eEnd)   // t=0 → 1, t=decaySec → 0
        return Int((lo + (hi - lo) * norm).rounded())
    }

    private func evaluateWellnessNudge() {
        guard wellnessNudge == nil else { return }
        let intervalSec = Self.wellnessIntervalSec
        if let last = lastWellnessShownAt, now.timeIntervalSince(last) < intervalSec { return }

        // 인터벌 동안 사용자가 활동(델타 > 0.1%)했어야 트리거. 안 쓰던 사람한테 휴식하라고 권할 필요 없음.
        let windowAgo = now.addingTimeInterval(-intervalSec)
        let recent = claudeHistory.filter { $0.takenAt >= windowAgo }
        // 폴링 5분 주기 → 인터벌 동안 최소 2 스냅샷은 있어야 델타 비교 가능
        guard recent.count >= 2 else {
            // 히스토리 부족 시: 첫 호출에서 lastWellnessShownAt만 세팅 → 다음 인터벌 후부터 정상 동작
            if lastWellnessShownAt == nil { lastWellnessShownAt = now }
            return
        }

        // 5h가 없는 계정(인증된 Ultra)은 주간 창의 증가분으로 활동을 본다 — 5h만 보면 영원히 안 뜬다.
        let window = ClaudePrimaryWindow.resolve(recent.last)
        var hadActivity = false
        for i in 1..<recent.count {
            guard let curr = window.pct(from: recent[i]), let prev = window.pct(from: recent[i - 1]) else { continue }
            if curr - prev > 0.1 { hadActivity = true; break }
        }
        guard hadActivity else { return }

        wellnessNudge = Quotes.randomWellness()
        lastWellnessShownAt = now
    }

    /// nudge 클릭 처리. 표시 후 `wellnessRewardWindow`(5분) 이내면 코인 보상.
    /// - Returns: 보상 여부와 금액. 호출 측이 popping 애니메이션 트리거에 사용.
    @discardableResult
    func dismissWellnessNudge() -> WellnessDismissResult {
        defer { wellnessNudge = nil }
        let elapsed = lastWellnessShownAt.map { Date().timeIntervalSince($0) } ?? .infinity
        guard elapsed < Self.wellnessRewardWindow else { return .noReward }
        let amount = Self.wellnessReward(elapsed: elapsed)
        // credit 정책(totalEarned/firstCreditedAt 추적)을 한곳에서만 관리하기 위해 CoinLedger 경유.
        CoinLedger.shared.creditWellness(amount: amount)
        // Standup 도장 — 보상 창(`wellnessRewardWindow`, 5분) 안에 응답한 경우만 카운트.
        // (보상 금액은 1분간 지수감쇠하지만, 카운트 기준은 감쇠와 무관한 5분 창이다.)
        Settings.shared.wellnessRespondedCount += 1
        BadgeRegistry.evaluate()
        return .rewarded(amount)
    }

    /// 임박한 resetAt 직전(=`resetGuard`초 전)에 마지막 관측 폴링이 잡히도록 sleep을 단축.
    /// 윈도우 끝 사용분이 코인 적립에서 누락되는 걸 막기 위함 — 그 폴링의 pct가 윈도우 종료 pct로
    /// 기록되고, 다음(=normal interval) 폴링은 새 윈도우라서 자연스럽게 rebase된다.
    /// 30s buffer는 refresh의 네트워크 라운드트립(특히 Ultra cursor event 페이지네이션)이
    /// resetAt을 넘겨버려 새 윈도우 baseline을 받아오는 걸 막기 위한 안전 마진.
    static let resetGuard: TimeInterval = 30
    static let minSleep: TimeInterval = 5

    /// 기본 폴링 간격 600s (10분). 5분에서 늘려 트래픽 절반으로 — 비공식 endpoint 부담 + bot 검출 신호 ↓.
    /// 차트 분해능은 살짝 떨어지지만 5h/7d 윈도우 추적엔 충분.
    func startPolling(interval: TimeInterval = 600) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            // 영속 history 초기 로드 완료 후 첫 refresh를 돌린다 — append가 초기 로드 대입에
            // 덮어쓰이지 않도록 (issue #19-1). 파일 IO라 보통 첫 네트워크보다 먼저 끝난다.
            await self.initialLoadTask?.value
            // 직전 cycle이 **실제로** 잔 시간 — Night Owl 누적 단위. 첫 cycle은 잔 적이 없어 0.
            // 예전엔 `interval`을 그대로 넘겨서 jitter(±15%)·backoff(최대 16×)·비활성 30s
            // 사이클이 전부 무시됐고, backoff 구간에서 실제 경과의 1/6까지 과소 계상됐다.
            var lastSleptSec: TimeInterval = 0
            while !Task.isCancelled {
                // (visibility gate) panel/menu bar 모두 안 보이면 refresh 스킵.
                // (sleep gate) macOS sleep 동안에도 스킵 — 깨자마자 폭주 방지.
                let active = self.shouldPollNow()
                self.refreshSeason()
                if active {
                    self.updateGymCountersOnCycleStart(sleepSec: lastSleptSec)
                    await self.refreshClaude()
                    await self.refreshCursor()
                    await self.refreshCodex()
                    await self.refreshWeather()
                    await self.refreshLatestVersion()
                    self.accumulatePetUsage()
                    self.drainCodexBackfill()
                    await ContributorBonus.shared.sync()
                    self.updateBackoffAfterCycle()
                    BadgeRegistry.evaluate()
                    await self.submitRankingIfNeeded()
                    await self.refreshEnhanceRewards()
                    await self.checkPodiumRewardIfNeeded()
                    // 등록 후에 연결한 GitHub을 서버 계정에 반영(#293). 맞춰진 뒤엔 호출 없음.
                    await GitHubServerLink.reconcileIfNeeded()
                    await self.runSync()
                } else if self.shouldCheckClaimsWhileIdle() {
                    // 패널·메뉴바가 모두 숨겨져 있어도 미수령 보상은 소진해야 한다. claim이 활성
                    // 사이클에만 묶여 있으면, 랭킹 창만 띄워두고 패널을 닫아둔 사용자는 서버가
                    // 계속 pending을 내려줘도 영영 수령하지 못한다.
                    await self.checkPodiumRewardIfNeeded()
                }

                // sleep 시간 = base × jitter × backoff multiplier.
                // 비활성 상태(sleep/invisible)일 땐 jitter/backoff 없이 짧게 폴링 — 깨면 즉시 재개되도록.
                let baseSleep = self.nextPollDelay(maxInterval: interval)
                let sleepSec: TimeInterval
                if active {
                    let jittered = Self.applyJitter(baseSleep)
                    let multiplier = Self.backoffMultiplier(steps: self.consecutiveBackoffSteps)
                    sleepSec = min(60 * 60, jittered * multiplier)  // 한 시간 cap
                } else {
                    // sleep/invisible 동안엔 30s 간격으로 가벼운 polling — visibility/wake 빠르게 감지.
                    sleepSec = min(baseSleep, 30)
                }
                DebugLog.log("Poll cycle done: active=\(active) base=\(Int(baseSleep))s → sleep=\(Int(sleepSec))s (backoff×\(Int(Self.backoffMultiplier(steps: self.consecutiveBackoffSteps))))")
                lastSleptSec = sleepSec
                try? await Task.sleep(nanoseconds: UInt64(sleepSec * 1_000_000_000))
            }
        }
    }

    /// 현재 polling을 진행할지 결정. macOS sleep 또는 가시 surface(패널/메뉴바) 둘 다 없으면 false.
    private func shouldPollNow() -> Bool { PollGate.shouldPoll }

    /// 한 cycle의 결과로 backoff counter + schema-suspect counter 갱신.
    /// transient/schema-suspect 모두 backoff 대상 (endpoint 부담 줄이기).
    /// schema-suspect는 추가로 per-source 카운터를 누적 — 임계 도달 시 1회 사용자 알림.
    private func updateBackoffAfterCycle() {
        func isBackoffWorthy(_ o: PollOutcome) -> Bool {
            return o == .transientError || o == .apiSchemaSuspect
        }
        let transient = isBackoffWorthy(claudePollOutcome) || isBackoffWorthy(cursorPollOutcome) || isBackoffWorthy(codexPollOutcome)
        if transient {
            consecutiveBackoffSteps = min(4, consecutiveBackoffSteps + 1)
            DebugLog.log("Polling backoff step \(consecutiveBackoffSteps) → next sleep ×\(Self.backoffMultiplier(steps: consecutiveBackoffSteps))")
        } else {
            consecutiveBackoffSteps = 0
        }

        // Per-source schema-suspect: success가 들어오면 reset, auth 에러는 유지(중립).
        // 임계 도달 정확히 그 cycle에 알림 1회 — NotificationManager가 24h 쿨다운으로 dedup.
        updateSchemaSuspect(claudePollOutcome, count: &claudeSchemaSuspectCount, source: "Claude")
        updateSchemaSuspect(cursorPollOutcome, count: &cursorSchemaSuspectCount, source: "Cursor")
        updateSchemaSuspect(codexPollOutcome, count: &codexSchemaSuspectCount, source: "Codex")
    }

    /// per-source schema-suspect 카운터 갱신 — success면 reset, suspect 누적이 임계에 정확히
    /// 도달한 cycle에 1회 알림(NotificationManager가 24h 쿨다운으로 추가 dedup).
    private func updateSchemaSuspect(_ outcome: PollOutcome, count: inout Int, source: String) {
        if outcome == .apiSchemaSuspect {
            count += 1
            if count == Self.schemaSuspectThreshold {
                NotificationManager.shared.endpointSuspect(source: source)
            }
        } else if outcome == .success {
            count = 0
        }
    }

    /// macOS sleep/wake 알림 등록. App.swift 또는 init에서 1회 호출.
    /// sleep 동안 polling task가 내부적으로 멈춘다 (Task.sleep가 wall-clock 기반이라 자동 보정됨).
    func registerSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                PollGate.isSystemSleeping = true
                DebugLog.log("System will sleep — polling paused")
            }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                PollGate.isSystemSleeping = false
                DebugLog.log("System did wake — polling resumed")
            }
        }
    }

    enum PollOutcome {
        case success            // 정상 응답 (snapshot 적재됨)
        case authError          // 401/403 등 — backoff 안 함, 사용자 재로그인 필요
        case transientError     // 429/5xx/network — backoff 대상
        case apiSchemaSuspect   // 디코딩 실패 / 4xx (auth/429 제외) — endpoint 변경 의심
    }

    /// 현재 선택 위치의 날씨를 가져와 `weather`를 갱신. 사용량 폴링과 같은 cycle에서 호출되지만
    /// 30분 캐시로 묶어 Open-Meteo를 매 폴링(600s)마다 치지 않는다. 위치 변경/토글 시엔
    /// Combine 구독이 `force: true`로 즉시 호출 → 캐시 무시.
    /// 실패는 조용히 무시(기존 값 유지) — 날씨는 부가 연출이라 에러를 사용자에게 노출하지 않는다.
    /// appcast 최신 버전을 받아 `latestVersion` 갱신 — 메인 패널 버전 칩이 업데이트 유무를 표시.
    /// 실패 시 기존 값 유지(조용히 무시). dev 빌드(feed URL 없음)는 항상 nil이라 칩이 평범한 현재 버전만 보임.
    ///
    /// 릴리스는 하루에 몇 번 나오지도 않는데 폴링(600s)마다 appcast.xml을 통째로 받고 있었다.
    /// Sparkle이 자체 백그라운드 체크를 따로 돌리므로 이쪽은 칩 표시용으로만 1시간 캐시한다.
    /// 성공했을 때만 시각을 갱신해 실패는 다음 cycle에 곧바로 재시도된다(날씨 캐시와 같은 관례).
    private var lastVersionFetchAt: Date?
    private static let versionRefreshInterval: TimeInterval = 3600

    func refreshLatestVersion() async {
        if let last = lastVersionFetchAt,
           Date().timeIntervalSince(last) < Self.versionRefreshInterval { return }
        if let v = await Updater.fetchLatestVersion() {
            latestVersion = v
            lastVersionFetchAt = Date()
        }
    }

    func refreshWeather(force: Bool = false) async {
        guard Settings.shared.weatherEffectEnabled else {
            if weather != .clear { weather = .clear }
            lastWeatherFetchAt = nil       // 다시 켜면 즉시 fetch 되도록 캐시 초기화
            return
        }
        let loc = Settings.shared.weatherLocation
        let locChanged = (loc != lastWeatherLocation)
        if !force, !locChanged, let last = lastWeatherFetchAt,
           Date().timeIntervalSince(last) < Self.weatherRefreshInterval {
            return
        }
        do {
            let reading = try await WeatherAPI.shared.fetch(loc)
            if weather != reading.condition { weather = reading.condition }
            if weatherIntensity != reading.intensity { weatherIntensity = reading.intensity }
            lastWeatherFetchAt = Date()
            lastWeatherLocation = loc
        } catch {
            DebugLog.log("Weather fetch 실패: \(error)")
        }
    }

    /// 폴링 tick마다 호출 — 현재 차트에 배치된 펫(`petClaudeKind`/`petCursorKind`)에 실시간 누적.
    /// 양쪽 차트가 같은 종이면 더블카운트 (한 tick에 2배 누적). pet enable 토글이 꺼진 차트는 누적 제외.
    /// 임계 초과 시 `PetOwnership.registerUsage`가 variant unlock을 트리거하고 그 결과를 로그.
    /// Codex 7d 스케일 교정 소급분을 조금씩 지급. 대기열이 비어 있으면 즉시 반환한다.
    /// 제출(`submitRankingIfNeeded`)보다 **앞**에서 돌아야 이번 사이클 제출에 소급분이 실린다.
    private func drainCodexBackfill() {
        CodexBackfill.drain()
    }

    private func accumulatePetUsage() {
        let now = Date()
        defer { lastPetUsageTickAt = now }
        // 첫 tick: 크레딧 없이 기준 시각만 잡음 (앱이 막 켜진 시점부터 카운트 시작)
        guard let last = lastPetUsageTickAt else { return }

        // 실제 경과 시간 — sleep/suspend 후 폭주 방지를 위해 최대치 캡.
        let elapsed = max(0, now.timeIntervalSince(last))
        let credited = min(elapsed, Self.petUsageMaxCreditPerTick)
        guard credited > 0 else { return }

        let s = Settings.shared
        var usage = s.petUsageSeconds
        var owned = s.ownedPets
        var usageChanged = false
        var ownedChanged = false
        var shardsEarned = 0

        func creditOne(_ kind: PetKind) {
            usage[kind, default: 0] += credited
            usageChanged = true
            guard var o = owned[kind] else { return }
            let total = usage[kind, default: 0]
            var mutated = false
            // registerUsage는 variant unlock 시에만 o를 mutate하고 그 외엔 불변(nil 반환).
            if let v = o.registerUsage(totalSeconds: total) {
                DebugLog.log("Pet usage unlock: \(kind.rawValue) variant \(v) @ \(Int(total / 86400))d")
                // 도감 강조 — 사용자가 직접 슬롯 클릭해 확인하기 전까지 NEW 뱃지 유지.
                s.pendingHighlights.insert(kind)
                mutated = true
            }
            // 만렙(variant 3) 펫의 사용시간 오버플로우 → 이로치 조각. 유닛 경계 넘을 때만 값이 바뀜.
            let shards = o.claimOverflowShards(usageSeconds: total)
            if shards > 0 { shardsEarned += shards; mutated = true }
            // o가 실제로 바뀐 경우에만 대입(매 폴링 write 방지).
            if mutated { owned[kind] = o; ownedChanged = true }
        }

        // 파티 멤버 전원의 종에 적립. "서로 다른 종만" 제약이라 한 파티 내 중복 없음.
        // 같은 종이 Claude·Cursor 양쪽 파티에 있으면 2배 적립 (기존 더블카운트 정책과 동일, 의도적).
        if s.petClaudeEnabled { for sel in s.petClaudeParty { creditOne(sel.kind) } }
        if s.petCursorEnabled { for sel in s.petCursorParty { creditOne(sel.kind) } }
        if s.petCodexEnabled  { for sel in s.petCodexParty  { creditOne(sel.kind) } }

        // 무조건 대입은 didSet → JSONEncoder encode + UserDefaults write를 매 폴링 강제했다 (issue #19-5).
        // 실제 변경이 있을 때만 대입한다. usage는 펫 enable 시 매 tick 증가하지만, ownedPets는
        // variant unlock(4d/8d/12d 임계, 극히 드묾) 시에만 바뀌므로 대부분 폴링에서 write가 사라진다.
        if usageChanged { s.petUsageSeconds = usage }
        if ownedChanged { s.ownedPets = owned }
        if shardsEarned > 0 { ShardLedger.shared.credit(shardsEarned) }
    }

    /// 랭킹 서버에 누적 VP delta 제출 + 프로필 동기화. fire-and-forget — 실패해도 본 폴링
    /// 루프에 영향 없음. 옵트인 + 등록 + HMAC 키 + Supabase 설정 모두 갖춰진 경우에만 실제 호출.
    /// delta = `rankingSubmittableTotal` - `rankingLastSubmittedTotal` (둘 다 모드별 동일 단위).
    /// 0 이하면 skip (profile은 다음 VP 적립 cycle에 piggy-back되어 동기화).
    /// 랭킹 기능 4개 전제(enabled / registered / deviceID / Supabase 설정) 동시 충족 여부.
    /// 3곳에서 같은 가드를 반복하던 것을 1곳으로 모음 — 새 조건 추가 시 누락 위험 제거.
    private var hasRankingPrerequisites: Bool {
        let s = Settings.shared
        return s.rankingEnabled && s.rankingRegistered &&
               !s.rankingDeviceID.isEmpty && RankingAPI.isConfigured
    }

    private func submitRankingIfNeeded() async {
        let s = Settings.shared
        guard hasRankingPrerequisites,
              let hmacKey = Keychain.loadRankingHmacKey() else { return }
        // 제출 단위 total은 모드별 단일 소스(Settings.rankingSubmittableTotal)에서 — zeroBaseline은
        // baseline 이후 증가분, 레거시는 절대 VP. lastSubmittedTotal도 같은 단위로 갱신/동기되므로
        // (재개·recover 포함) delta 계산이 단위 정합.
        let total = s.rankingSubmittableTotal
        let delta = total - s.rankingLastSubmittedTotal
        // delta 음수 = 제출 단위 드리프트. 구버전 복구 로직이 레거시 계정을 절대 누적 모드로
        // 되돌려놓아 로컬 VP가 서버 누적을 따라잡을 때까지 제출이 멈추던 상태다 (#197).
        // 이 상태는 스스로 낫지 않으므로(로컬 VP만 늘고 lastSubmittedTotal은 고정) 감지 즉시
        // 서버 누적 기준으로 리베이스해 다음 cycle부터 증가분이 정상 제출되게 한다.
        // 리베이스는 delta를 0으로 맞출 뿐이라 과거분 이중 제출은 발생하지 않는다.
        if delta < 0 {
            s.rebaseRankingBaseline(serverTotal: s.rankingLastSubmittedTotal)
            DebugLog.log("Ranking: 제출 단위 드리프트 감지 — baseline 리베이스 (VP=\(s.rankingScoreEarnedVP), server=\(s.rankingLastSubmittedTotal))")
            return
        }
        guard delta > 0 else { return }
        let profile = ProfileState.current(from: s)
        do {
            let resp = try await RankingAPI.shared.submitDelta(
                deviceId: s.rankingDeviceID,
                delta: delta,
                prevTotal: s.rankingLastSubmittedTotal,
                hmacKeyBase64: hmacKey,
                profileJson: profile
            )
            if resp.accepted {
                s.rankingLastSubmittedTotal = total
                s.rankingLastSubmittedAt = Date()
                DebugLog.log("Ranking: submitted +\(delta) coin (server total=\(resp.totalCoins))")
            } else if resp.rejectReason == "prev_total_mismatch" {
                // 클라이언트가 추적하는 prevTotal과 서버 total이 어긋남 (보통 옛 register 코드로
                // 등록된 경우 서버 0인 채로 시작). 서버 값을 truth로 sync — 다음 cycle에 정상
                // delta 계산. 캡으로 한 번에 다 못 보내는 경우 여러 cycle 걸쳐 따라잡음.
                DebugLog.log("Ranking: prev_total drift — syncing to server total=\(resp.totalCoins)")
                s.rankingLastSubmittedTotal = resp.totalCoins
            } else {
                DebugLog.log("Ranking: submit rejected — \(resp.rejectReason ?? "unknown")")
            }
        } catch {
            DebugLog.log("Ranking submit failed: \(error.localizedDescription)")
        }
    }

    /// 트레이너 카드(아바타·배경 등) 편집 직후 호출 — 코인 delta 없이 프로필만 서버에 즉시 반영한다.
    /// 서버 submit은 delta=0이어도 total_coins는 그대로 두고 profile_json만 갱신하므로(submit/index.ts),
    /// 랭킹 대시보드가 다음 코인 적립 cycle을 기다리지 않고 최신 카드를 노출한다. fire-and-forget이라
    /// lastSubmittedTotal은 건드리지 않는다(코인 total 불변). 미등록/미설정이면 no-op.
    private func pushProfileNow() async {
        let s = Settings.shared
        guard hasRankingPrerequisites,
              let hmacKey = Keychain.loadRankingHmacKey() else { return }
        let profile = ProfileState.current(from: s)
        do {
            _ = try await RankingAPI.shared.submitDelta(
                deviceId: s.rankingDeviceID,
                delta: 0,
                prevTotal: s.rankingLastSubmittedTotal,
                hmacKeyBase64: hmacKey,
                profileJson: profile
            )
            DebugLog.log("Ranking: 프로필 즉시 push (delta=0, 트레이너 카드 변경 반영)")
        } catch {
            DebugLog.log("Ranking 프로필 push 실패: \(error.localizedDescription)")
        }
    }

    /// 명예의 전당 보상 처리. 폴링 cycle 끝에 호출 — 서버가 직전 달 finalize 했고 본인이
    /// Top 3에 들었으면 `pendingReward`로 응답. 로컬 dedup + CoinLedger.creditBonus +
    /// NSUserNotification + 서버 claim까지 일괄 처리.
    ///
    /// 네트워크 race 대응:
    ///   - 로컬 dedup(`claimedPodiumPeriods`)이 1차 방어 — 같은 reward 중복 적립 차단
    ///   - 서버 idempotent claim이 2차 방어 — `alreadyClaimed=true` 응답 무시
    ///   - 서버 claim 실패해도 로컬 상태는 이미 갱신됨 → 다음 cycle에 재시도
    private func checkPodiumRewardIfNeeded() async {
        let s = Settings.shared
        guard hasRankingPrerequisites,
              let hmacKey = Keychain.loadRankingHmacKey() else { return }
        // 응답 유실된 claim 재시도 — leaderboard fetch 성패·스로틀과 무관하게 매 cycle 선처리 (#191).
        // 디스크립터가 없으면 즉시 return이라 평상시 네트워크 비용은 0이다.
        await retryPendingClaims(hmacKey: hmacKey)
        // 여기부터가 비용의 본체(10KB 리더보드) — `claimLeaderboardIntervalSec` 스로틀 대상.
        guard Self.isDue(lastAt: lastClaimLeaderboardAt, now: Date(),
                         interval: Self.claimLeaderboardIntervalSec) else { return }
        lastClaimLeaderboardAt = Date()
        do {
            let resp = try await RankingAPI.shared.fetchLeaderboard(deviceId: s.rankingDeviceID)
            // 본인 누적 메달 캐시 갱신 — pendingReward 유무와 무관하게 매 cycle 반영.
            s.applyMyMedals(resp.myMedals)
            // 현재 소속 테넌트 캐시 — 사내 인증 유도 팝업(TenantVerifyPromptManager)이
            // 다음 실행 시작 시점에 미인증("public") 여부를 판단하는 데 쓴다.
            s.currentTenant = resp.tenant
            await processPendingClaims(resp, hmacKey: hmacKey)
        } catch {
            DebugLog.log("Podium check failed: \(error.localizedDescription)")
        }
    }

    /// 비활성 사이클에서 claim 체크를 돌릴지 판단한다 — `idleClaimCheckIntervalSec` 스로틀.
    /// 판단과 동시에 타임스탬프를 갱신하므로, true를 받은 호출자는 반드시 체크를 수행해야 한다.
    /// (여기를 통과해도 leaderboard fetch는 `claimLeaderboardIntervalSec`가 다시 거른다.)
    private func shouldCheckClaimsWhileIdle() -> Bool {
        guard hasRankingPrerequisites,
              Self.isDue(lastAt: lastIdleClaimCheckAt, now: Date(),
                         interval: Self.idleClaimCheckIntervalSec) else { return false }
        lastIdleClaimCheckAt = Date()
        return true
    }

    /// leaderboard 응답에 실린 미수령 보상 3종을 claim한다.
    ///
    /// `checkPodiumRewardIfNeeded`(leaderboard 직접 fetch)와 `runSync`(sync 응답의 leaderboard
    /// 섹션) 양쪽에서 호출한다 — 응답을 어디서 받았든 claim 기회를 놓치지 않게. 중복 호출은
    /// 로컬 dedup + 서버 idempotent claim이 흡수하므로 안전하다.
    private func processPendingClaims(
        _ resp: RankingAPI.LeaderboardResponse, hmacKey: String
    ) async {
        let s = Settings.shared
        // coins 보상 (명예의 전당 Top3) — credit 먼저 + 로컬 dedup, 서버 claim은 마킹용.
        if let reward = resp.pendingReward {
            let dedupKey = reward.dedupKey
            if !s.claimedPodiumPeriods.contains(dedupKey) {
                CoinLedger.shared.creditBonus(reward.coins, reason: "podium.\(dedupKey)")
                s.claimedPodiumPeriods.insert(dedupKey)
                NotificationManager.shared.podiumRewardEarned(
                    period: reward.period, rank: reward.rank, coins: reward.coins
                )
                DebugLog.log("Podium reward: \(dedupKey) +\(reward.coins) coin")
            }
            // 서버 측 claim — 실패해도 다음 cycle에 자동 재시도 (idempotent로 안전).
            do {
                _ = try await RankingAPI.shared.claimReward(
                    deviceId: s.rankingDeviceID,
                    period: reward.period,
                    rank: reward.rank,
                    hmacKeyBase64: hmacKey
                )
            } catch {
                DebugLog.log("Podium claim server failed: \(error.localizedDescription) — retry next cycle")
            }
        }

        // RP 보상 (순위 정산, 월간/주간) — 서버 claim의 alreadyClaimed로 중복을 판정한 뒤 credit하므로
        // 백업 복원 후에도 이중 적립되지 않는다 (coins의 credit-먼저 패턴과 의도적으로 다름).
        if let rp = resp.pendingRpReward, !s.claimedRpRewards.contains(rp.dedupKey) {
            // claim 호출 "전에" 재시도 디스크립터 기록 — 서버가 claimed_at을 찍고 응답이
            // 유실되면 pending 목록에서 사라져 이 디스크립터만이 유일한 복구 경로 (#191).
            let retry = RankingAPI.PendingClaimRetry(
                rewardType: "rp", period: rp.period, rank: rp.rank,
                periodType: rp.periodType, currency: "rp", amount: rp.rp, dedupKey: rp.dedupKey)
            upsertPendingClaim(retry)
            do {
                let claimResp = try await RankingAPI.shared.claimReward(
                    deviceId: s.rankingDeviceID,
                    period: rp.period,
                    rank: rp.rank,
                    rewardType: "rp",
                    // 같은 (period, rank)에 개인·길드 트랙 row가 공존할 수 있어 서버가
                    // 정확한 원장 row를 고르도록 전달 (P2a).
                    periodType: rp.periodType,
                    hmacKeyBase64: hmacKey
                )
                // alreadyClaimed=true는 credit하지 않음 — 백업 복원/동시 인스턴스가 이미
                // 수령·적립한 경우다. (본인 유실 케이스는 catch → 디스크립터 재시도가 담당.)
                if !claimResp.alreadyClaimed {
                    creditClaimedReward(retry)
                }
                markClaimed(retry)
            } catch {
                // 디스크립터 유지 — 다음 cycle에 retryPendingClaims가 같은 파라미터로 재시도.
                DebugLog.log("RP claim failed: \(error.localizedDescription) — retry next cycle")
            }
        }

        // 통합 보상 (ops grant) — RP·코인 공용 per-device 지급. RP와 동일한 claim-first 패턴:
        // 서버 claim이 !alreadyClaimed일 때만 currency로 원장을 골라 크레딧 → 백업 복원에도 안전.
        if let grant = resp.pendingGrant, !s.claimedGrants.contains(grant.dedupKey) {
            let retry = RankingAPI.PendingClaimRetry(
                rewardType: "grant", period: grant.grantKey, rank: 1,
                periodType: nil, currency: grant.currency, amount: grant.amount,
                dedupKey: grant.dedupKey)
            upsertPendingClaim(retry)
            do {
                let claimResp = try await RankingAPI.shared.claimReward(
                    deviceId: s.rankingDeviceID,
                    period: grant.grantKey,   // grant_key를 period 슬롯에 서명 (서버와 합의된 재활용)
                    rank: 1,                  // grant는 rank 미사용 — 서명 채움용 더미
                    rewardType: "grant",
                    hmacKeyBase64: hmacKey
                )
                if !claimResp.alreadyClaimed {
                    creditClaimedReward(retry)
                }
                markClaimed(retry)
            } catch {
                DebugLog.log("Grant claim failed: \(error.localizedDescription) — retry next cycle")
            }
        }
    }

    /// 응답 유실된 claim 복구 (#191) — 디스크립터가 남아있는 claim을 같은 파라미터로 재시도한다.
    /// 응답 도착 = claim 확정: alreadyClaimed=false면 이번 재시도가 첫 수령, true면 앞서 응답이
    /// 유실된 우리 claim이 이미 수령한 것 — 어느 쪽이든 로컬 dedup에 없으면 적립한다.
    /// (본 경로가 alreadyClaimed=true를 적립하지 않는 것과 판단이 다른 이유: 디스크립터의 존재
    /// 자체가 "이 기기가 claim을 시도하다 응답을 못 받았다"는 증거라, 백업 복원·동시 인스턴스
    /// 시나리오와 구분된다. 동시 인스턴스가 먼저 적립했다면 dedup set에 키가 있어 걸러진다.)
    private func retryPendingClaims(hmacKey: String) async {
        let s = Settings.shared
        guard !s.pendingClaimRetries.isEmpty else { return }
        for d in s.pendingClaimRetries {   // 배열 값 스냅샷 순회 — 루프 내 mutate 안전
            do {
                _ = try await RankingAPI.shared.claimReward(
                    deviceId: s.rankingDeviceID,
                    period: d.period,
                    rank: d.rank,
                    rewardType: d.rewardType,
                    periodType: d.periodType,
                    hmacKeyBase64: hmacKey
                )
                let alreadyCredited = d.rewardType == "rp"
                    ? s.claimedRpRewards.contains(d.dedupKey)
                    : s.claimedGrants.contains(d.dedupKey)
                if !alreadyCredited {
                    creditClaimedReward(d)
                    DebugLog.log("Claim retry 복구: \(d.rewardType).\(d.dedupKey) +\(d.amount) \(d.currency)")
                }
                markClaimed(d)
            } catch {
                switch Self.claimRetryAction(for: error) {
                case .keep:
                    break   // 전송 실패 — 서버 도달 여부 불명, 무기한 유지 (다음 cycle 재시도)
                case .drop:
                    // 서버가 명시적으로 거절 (404 no_pending_reward / banned 등) — 복구 대상 아님.
                    DebugLog.log("Claim retry 폐기: \(d.rewardType).\(d.dedupKey) — \(error.localizedDescription)")
                    removePendingClaim(d)
                case .bump:
                    // 응답은 받았으나 실패(5xx·디코딩 등) — 캡까지 재시도 후 폐기.
                    if let idx = s.pendingClaimRetries.firstIndex(where: {
                        $0.dedupKey == d.dedupKey && $0.rewardType == d.rewardType
                    }) {
                        s.pendingClaimRetries[idx].attempts += 1
                        if s.pendingClaimRetries[idx].attempts >= Self.maxClaimRetryAttempts {
                            DebugLog.log("Claim retry 포기(\(Self.maxClaimRetryAttempts)회): \(d.rewardType).\(d.dedupKey)")
                            s.pendingClaimRetries.remove(at: idx)
                        }
                    }
                }
            }
        }
    }

    /// 응답 수신형 실패(bump)의 재시도 캡 — 폴링 10분 간격 기준 약 1.5시간. 전송 실패는 무제한.
    nonisolated static let maxClaimRetryAttempts = 10

    /// claim 재시도 에러 분류. 4xx 계열(+banned 등 확정 거절)=폐기, 전송 실패=무기한 유지,
    /// 그 외(5xx·rate limit·디코딩)=attempts 캡까지 재시도.
    enum ClaimRetryAction { case keep, drop, bump }
    nonisolated static func claimRetryAction(for error: Error) -> ClaimRetryAction {
        switch error {
        case RankingAPI.RankingError.network:
            return .keep
        case RankingAPI.RankingError.http(let code, _) where (400..<500).contains(code):
            return .drop
        case RankingAPI.RankingError.banned,
             RankingAPI.RankingError.nicknameTaken,
             RankingAPI.RankingError.privacyNotAccepted,
             RankingAPI.RankingError.notConfigured,
             RankingAPI.RankingError.notRegistered:
            return .drop
        default:
            return .bump
        }
    }

    /// claim 확정된 보상을 원장에 적립 + 알림. 본 경로(첫 claim 성공)와 재시도 경로가 공유 —
    /// 길드 시상대(Top3)는 이벤트성이라 알림으로 축하, 개인 순위 정산(월간/주간 전원 지급)은
    /// 소액·상시라 조용히 적립. dedup set insert는 markClaimed가 담당.
    private func creditClaimedReward(_ d: RankingAPI.PendingClaimRetry) {
        switch d.rewardType {
        case "rp":
            RankPointLedger.shared.creditReward(d.amount, reason: "rank.\(d.dedupKey)")
            DebugLog.log("RP reward: \(d.dedupKey) +\(d.amount) RP")
            if d.periodType == "guild-monthly" {
                NotificationManager.shared.guildRpRewardEarned(
                    period: d.period, guildRank: d.rank, rp: d.amount)
            } else {
                // 개인 정산(주간·월간)도 알림 — 조용한 적립이 "안 들어온다"로 읽히던 문제 (#191).
                NotificationManager.shared.rankRpRewardEarned(
                    periodType: d.periodType ?? "monthly", period: d.period,
                    rank: d.rank, rp: d.amount)
            }
        case "grant":
            switch d.currency {
            case "coin":
                CoinLedger.shared.creditBonus(d.amount, reason: "grant.\(d.dedupKey)")
            case "rp":
                RankPointLedger.shared.creditReward(d.amount, reason: "grant.\(d.dedupKey)")
            default:
                DebugLog.log("Unknown grant currency: \(d.currency) — skipped")
                return
            }
            NotificationManager.shared.rewardGrantEarned(
                currency: d.currency, amount: d.amount, grantKey: d.dedupKey)
            DebugLog.log("Grant reward: \(d.dedupKey) +\(d.amount) \(d.currency)")
        default:
            break
        }
    }

    /// 수령 확정 마킹 — 트랙별 dedup set에 추가하고 재시도 디스크립터를 제거한다.
    private func markClaimed(_ d: RankingAPI.PendingClaimRetry) {
        let s = Settings.shared
        if d.rewardType == "rp" {
            s.claimedRpRewards.insert(d.dedupKey)
        } else {
            s.claimedGrants.insert(d.dedupKey)
        }
        removePendingClaim(d)
    }

    /// 같은 보상의 디스크립터가 이미 있으면 유지(attempts 보존 — 매 cycle 리셋되면 bump 캡이
    /// 무력화됨), 없으면 추가.
    private func upsertPendingClaim(_ d: RankingAPI.PendingClaimRetry) {
        let s = Settings.shared
        guard !s.pendingClaimRetries.contains(where: {
            $0.dedupKey == d.dedupKey && $0.rewardType == d.rewardType
        }) else { return }
        s.pendingClaimRetries.append(d)
    }

    private func removePendingClaim(_ d: RankingAPI.PendingClaimRetry) {
        Settings.shared.pendingClaimRetries.removeAll {
            $0.dedupKey == d.dedupKey && $0.rewardType == d.rewardType
        }
    }

    /// 주기 갱신 통합 — 열려 있는 화면의 데이터 + 배지를 `sync` 한 번으로 받아 배분한다.
    ///
    /// 화면별 폴링(게시판 180s·랭킹 300s·인박스 300s)을 전부 이 호출이 대신한다. 무료 플랜
    /// Edge Function 쿼터가 상태 코드와 무관하게 "호출 횟수"로 매겨져서, 화면 수만큼 호출이
    /// 곱해지는 구조 자체가 한계였다.
    ///
    /// 실패는 조용히 넘긴다 — 다음 cycle에 재시도되고, UI는 직전 값을 유지한다. 메인 backoff
    /// (Claude/Cursor/Codex 전용)에는 연동하지 않는다.
    /// 길드 로고 캐시(`Settings.guildLogo`) 자가 치유 — 깃발 이펙트가 이 값만 보고 그린다.
    ///
    /// 캐시는 원래 길드 화면을 열어야 채워졌는데, 그 화면을 한 번도 안 연 길드원은 깃발에
    /// 로고가 안 붙는다(v0.17.33 실제 증상). 서버 호출은 **캐시가 빈 길드원만, 실행당 1회**다 —
    /// 성공하면 값이 영구 저장되므로 다시 오지 않고, 로고가 없는 길드만 다음 실행에서 한 번 더
    /// 시도한다. Egress 관점에서 무시할 수 있는 양이고, 대신 길드 화면 방문에 의존하지 않는다.
    private func syncGuildLogoIfNeeded(hmacKey: String) async {
        let s = Settings.shared
        guard !didAttemptGuildLogoSync, !s.guildID.isEmpty, s.guildLogo.isEmpty else { return }
        didAttemptGuildLogoSync = true
        guard let info = try? await RankingAPI.shared.fetchGuildInfo(
            deviceId: s.rankingDeviceID, hmacKeyBase64: hmacKey) else { return }
        // 어차피 받은 guild-info — 기여 지표도 같이 반영(길드 탭을 안 열어도 실행당 1회는 쌓인다).
        GuildContributionTracker.record(info: info)
        guard let logo = info.guild.logo, !logo.isEmpty else { return }
        s.guildLogo = logo
        DebugLog.log("Guild: 로고 캐시 보강 (\(logo.prefix(2)))")
    }

    private func runSync() async {
        let s = Settings.shared
        guard hasRankingPrerequisites, let hmacKey = Keychain.loadRankingHmacKey() else {
            if boardUnreadCount != 0 { boardUnreadCount = 0 }
            return
        }
        await syncGuildLogoIfNeeded(hmacKey: hmacKey)
        if let last = lastSyncAt, Date().timeIntervalSince(last) < Self.syncMinIntervalSec { return }

        // 첫 호출 — boardLastSeenAt 시드. 과거 글이 전부 미확인으로 잡히지 않게 한다.
        if s.boardLastSeenAt == nil {
            s.boardLastSeenAt = Date()
            boardUnreadCount = 0
        }

        // 열려 있는 화면만 요청한다 — 안 보는 화면 페이로드는 Egress 낭비다.
        let want = PollGate.openSurfaces

        do {
            let resp = try await RankingAPI.shared.sync(
                deviceId: s.rankingDeviceID,
                want: want.joined(separator: ","),
                boardSeenAt: s.boardLastSeenAt,
                hmacKeyBase64: hmacKey)
            lastSyncAt = Date()
            // 재인증 요구 상태 — 서버가 요구를 해제하면 필드가 사라지므로 nil도 그대로 반영한다.
            s.tenantReverifyDueAt = resp.reverifyDueAt
            // 시즌 킬스위치 — 서버 목록이 곧 진실(필드 없음=구버전 서버=건드리지 않음).
            if let off = resp.disabledSeasons {
                let set = Set(off)
                if s.disabledSeasons != set { s.disabledSeasons = set }
            }

            // 게시판 창이 열려 있으면 카운트는 .boardSeen이 0으로 유지한다 — 덮어쓰지 않는다.
            if !PollGate.boardViewIsOpen {
                boardUnreadCount = resp.badges.boardUnread
            }
            // 내 길드 방명록 새 글 신호 — 값 비교만 하므로 nil(무소속·구버전 서버)도 그대로 반영.
            if s.guildGuestbookLatestAt != resp.badges.guestbookLatestAt {
                s.guildGuestbookLatestAt = resp.badges.guestbookLatestAt
            }
            // 내가 남긴 방명록의 답글 — 길드별 최신 시각. 서버 목록이 곧 진실(기간 밖으로 밀린 길드는
            // 사라진다). 구버전 서버(nil)는 건드리지 않는다.
            if let badges = resp.badges.guestbookReplies {
                let latest = Dictionary(badges.map { ($0.guildId.lowercased(), $0.latestAt) },
                                        uniquingKeysWith: { max($0, $1) })
                if latest != s.guestbookReplyLatest { s.guestbookReplyLatest = latest }
            }
            DMViewModel.shared.applySync(resp)
            if let board = resp.board { NotificationCenter.default.post(name: .boardSynced, object: board) }
            if let lb = resp.leaderboard {
                NotificationCenter.default.post(name: .rankingSynced, object: RankingSyncPayload(
                    leaderboard: lb, tenantAnnouncements: resp.tenantAnnouncements ?? []))
                // sync 응답의 leaderboard 섹션에도 미수령 보상이 실려 온다. 여기서 claim하지 않으면
                // 통합 폴링(#202)만 도는 상황에서 보상이 계속 쌓인다 — 실제로 22건이 밀려 있었다.
                await processPendingClaims(lb, hmacKey: hmacKey)
            }
        } catch {
            // 무시 — 다음 cycle 재시도. UI는 직전 값 유지.
        }
    }

    /// 도장 카운터 — Heartbeat (36h grace streak), Night Owl (0~6시 폴링 누적).
    /// Rate Limit은 7d resetAt 변경 시점에 평가하므로 `refreshClaude`에서 따로 처리.
    /// `sleepSec`은 직전 cycle의 sleep 길이 — Night Owl 누적 단위.
    private func updateGymCountersOnCycleStart(sleepSec: TimeInterval) {
        let s = Settings.shared
        let now = Date()

        // Heartbeat — 36h grace + 자정 기준 day 변경 시 streak++.
        if let last = s.heartbeatLastActiveAt {
            let elapsed = now.timeIntervalSince(last)
            if elapsed > 36 * 3600 {
                s.heartbeatStreak = 1
            } else if !Calendar.current.isDate(last, inSameDayAs: now) {
                s.heartbeatStreak += 1
            }
        } else {
            s.heartbeatStreak = 1
        }
        s.heartbeatLastActiveAt = now

        // Night Owl — 자정~6시면 직전 sleep 길이만큼 누적. 첫 cycle은 sleep 없으니 0.
        let hour = Calendar.current.component(.hour, from: now)
        if hour < 6 {
            s.nightOwlSecondsAccumulated += Int(sleepSec)
        }
    }

    func nextPollDelay(maxInterval: TimeInterval) -> TimeInterval {
        Self.nextPollDelay(
            now: Date(),
            resets: [
                claudeCurrent?.fiveHourResetAt,
                claudeCurrent?.sevenDayResetAt,
                cursorCurrent?.resetAt,
                codexCurrent?.fiveHourResetAt,
                codexCurrent?.sevenDayResetAt,
            ],
            maxInterval: maxInterval,
            resetGuard: Self.resetGuard,
            minSleep: Self.minSleep
        )
    }

    // pure 함수 — instance 상태와 분리해서 시나리오 검증 가능.
    nonisolated static func nextPollDelay(
        now: Date,
        resets: [Date?],
        maxInterval: TimeInterval,
        resetGuard: TimeInterval,
        minSleep: TimeInterval
    ) -> TimeInterval {
        var nextDeadline = now.addingTimeInterval(maxInterval)
        for r in resets.compactMap({ $0 }) {
            let preReset = r.addingTimeInterval(-resetGuard)
            if preReset > now && preReset < nextDeadline {
                nextDeadline = preReset
            }
        }
        return max(minSleep, nextDeadline.timeIntervalSince(now))
    }

    // MARK: - 스냅샷 적재 (세 소스 공통)

    /// 인메모리 history 상한 — 세 소스 공통. 차트는 최근 48~96개만 쓰지만 펫·진단이 더 긴
    /// 구간을 훑을 수 있어 여유를 둔다. 영속 파일 쪽 상한은 `JSONLStore` compaction이 맡는다.
    static let historyMemoryCap = 1000

    /// history append + 상한 유지. 세 소스가 같은 규칙을 쓰도록 한 곳에 모은다
    /// (예전엔 `> 1000` 매직 넘버가 refreshClaude/Cursor/Codex에 각각 박혀 있었다).
    private func appendCapped<S>(_ snapshot: S, to history: inout [S]) {
        history.append(snapshot)
        if history.count > Self.historyMemoryCap {
            history.removeFirst(history.count - Self.historyMemoryCap)
        }
    }

    // MARK: - Claude

    func refreshClaude() async {
        claudeLoading = true
        defer { claudeLoading = false }
        do {
            let snap = try await UsageAPI.shared.refresh()
            SnapshotStore.claude.append(snap)
            claudeCurrent = snap
            appendCapped(snap, to: &claudeHistory)
            claudeError = nil
            claudeLastSuccess = snap.takenAt
            claudeNeedsLogin = false
            evaluateClaudeAlerts(snap)
            evaluateRateLimitGym(snap)
            UsageEventProducer.ingestClaude(snap)
            BadgeRegistry.evaluate()
            claudePollOutcome = .success
        } catch UsageError.notLoggedIn {
            claudeNeedsLogin = true
            claudeError = "로그인 필요"
            claudePollOutcome = .authError
        } catch UsageError.unauthorized {
            claudeNeedsLogin = true
            claudeError = "세션 만료"
            Keychain.clear()
            claudePollOutcome = .authError
        } catch {
            claudeError = error.friendlyDescription
            // 디코딩/4xx(non-auth) → endpoint 변경 의심, 그 외 → transient. 둘 다 backoff 대상.
            claudePollOutcome = Self.isSchemaSuspect(error) ? .apiSchemaSuspect : .transientError
        }
    }

    func handleClaudeLoggedIn() {
        claudeNeedsLogin = false
        Task { await refreshClaude() }
    }

    func claudeLogout() {
        Keychain.clear()
        Task { await UsageAPI.shared.invalidateSession() }
        claudeCurrent = nil
        claudeNeedsLogin = true
        claudeError = "로그아웃됨"
    }

    // MARK: - Cursor

    func refreshCursor() async {
        cursorLoading = true
        defer { cursorLoading = false }
        do {
            let snap = try await CursorAPI.shared.refresh()
            SnapshotStore.cursor.append(snap)
            cursorCurrent = snap
            appendCapped(snap, to: &cursorHistory)
            cursorError = nil
            cursorLastSuccess = snap.takenAt
            cursorNeedsSetup = false
            evaluateCursorAlerts(snap)

            // Ultra의 경우 이벤트 히스토리 증분 fetch (백그라운드)
            if snap.plan == .ultra {
                await fetchCursorEventsIncrement(periodStart: snap.resetAt.map { resetAt in
                    // resetAt은 UTC 기준 startOfMonth + 1개월이므로 같은 UTC 캘린더로 -1개월 복원
                    // (로컬 캘린더로 빼면 DST 전환 달에 컷오프가 최대 1시간 어긋남)
                    Calendar.utcGregorian.date(byAdding: .month, value: -1, to: resetAt) ?? resetAt.addingTimeInterval(-30 * 86400)
                })
            } else {
                // Pro/Free/Business — snapshot의 request delta 기반 (Ultra는 events 경로).
                UsageEventProducer.ingestCursorSnapshot(snap)
            }
            cursorPollOutcome = .success
        } catch CursorError.cursorNotInstalled, CursorError.notLoggedIn {
            cursorNeedsSetup = true
            cursorError = "Cursor 앱 로그인 필요"
            cursorPollOutcome = .authError
            // 조용한 실패였던 경로 — JWT 읽기 실패(미설치/미로그인/DB lock)는 사용량 누락으로 직결되므로 로깅.
            DebugLog.log("refreshCursor: JWT 읽기 실패 → setup needed (미설치/미로그인, 또는 Cursor 앱 실행 중 DB lock 가능성)")
        } catch CursorError.unauthorized {
            cursorNeedsSetup = true
            cursorError = "Cursor 세션 만료 (앱에서 재로그인)"
            cursorPollOutcome = .authError
            DebugLog.log("refreshCursor: unauthorized (세션 만료)")
        } catch {
            cursorError = error.friendlyDescription
            cursorPollOutcome = Self.isSchemaSuspect(error) ? .apiSchemaSuspect : .transientError
            DebugLog.log("refreshCursor failed: \(cursorError ?? error.localizedDescription) (schemaSuspect=\(Self.isSchemaSuspect(error)))")
        }
    }

    // MARK: - Codex

    func refreshCodex() async {
        codexLoading = true
        defer { codexLoading = false }
        do {
            let snap = try await CodexAPI.shared.refresh()
            SnapshotStore.codex.append(snap)
            codexCurrent = snap
            appendCapped(snap, to: &codexHistory)
            codexError = nil
            codexLastSuccess = snap.takenAt
            codexNeedsSetup = false
            evaluateCodexAlerts(snap)
            UsageEventProducer.ingestCodex(snap)
            BadgeRegistry.evaluate()
            codexPollOutcome = .success
        } catch CodexError.notInstalled, CodexError.notLoggedIn {
            // 미설치/미인증 — 선택적 소스라 조용히 비활성. codexCurrent==nil이면 UI 섹션이 자동 숨김.
            codexNeedsSetup = true
            codexError = "Codex 미인증"
            codexPollOutcome = .authError
        } catch CodexError.unauthorized {
            codexNeedsSetup = true
            codexError = "Codex 세션 만료 (codex login)"
            codexPollOutcome = .authError
            DebugLog.log("refreshCodex: unauthorized (세션 만료)")
        } catch {
            codexError = error.friendlyDescription
            codexPollOutcome = Self.isSchemaSuspect(error) ? .apiSchemaSuspect : .transientError
            DebugLog.log("refreshCodex failed: \(codexError ?? error.localizedDescription) (schemaSuspect=\(Self.isSchemaSuspect(error)))")
        }
    }

    private func evaluateCodexAlerts(_ snap: CodexSnapshot) {
        NotificationManager.shared.evaluate(
            key: "codex.5h", value: snap.fiveHourPct, resetAt: snap.fiveHourResetAt,
            title: "Codex 5시간 창"
        ) { t in "사용량이 \(t)%를 넘었습니다." }
        NotificationManager.shared.evaluate(
            key: "codex.7d", value: snap.sevenDayPct, resetAt: snap.sevenDayResetAt,
            title: "Codex 주간"
        ) { t in "주간 사용량이 \(t)%를 넘었습니다." }
        NotificationManager.shared.evaluate(
            key: "codex.month", value: snap.monthlyPct, resetAt: snap.monthlyResetAt,
            title: "Codex 월간"
        ) { t in "월간 사용량이 \(t)%를 넘었습니다." }
    }

    // Codex 대표 창 — 우선순위 5h > 주간(7d) > 월간. Plus/Pro는 보통 5h+7d, free는 monthly지만,
    // OpenAI가 특정 상태(5h 사용 0/비활성)에서 5h 창을 생략하고 주간만 내려주는 경우(#151)를 위해
    // 주간을 폴백 계층으로 둔다. 정상(5h 존재) 케이스는 기존과 동일하게 5h가 대표.
    //
    // 창 종류별 분기는 **전부 이 enum 안에만** 둔다. 예전엔 pct/resetAt/label/periodLength와
    // codexPrimarySeries의 클로저까지 같은 switch가 다섯 번 흩어져 있어, 창을 추가할 때 한 곳만
    // 빠뜨려도 조용히 어긋났다.
    enum CodexPrimaryWindow {
        case fiveHour, weekly, monthly, none

        /// 스냅샷의 대표 창 — 위 우선순위대로 처음 값이 있는 창.
        static func resolve(_ snapshot: CodexSnapshot?) -> CodexPrimaryWindow {
            guard let s = snapshot else { return .none }
            if s.fiveHourPct != nil { return .fiveHour }
            if s.sevenDayPct != nil { return .weekly }
            if s.monthlyPct  != nil { return .monthly }
            return .none
        }

        func pct(from s: CodexSnapshot) -> Double? {
            switch self {
            case .fiveHour: return s.fiveHourPct
            case .weekly:   return s.sevenDayPct
            case .monthly:  return s.monthlyPct
            case .none:     return nil
            }
        }

        func resetAt(from s: CodexSnapshot) -> Date? {
            switch self {
            case .fiveHour: return s.fiveHourResetAt
            case .weekly:   return s.sevenDayResetAt
            case .monthly:  return s.monthlyResetAt
            case .none:     return nil
            }
        }

        var label: String {
            switch self {
            case .fiveHour: return "5시간 창"
            case .weekly:   return "주간"
            case .monthly, .none: return "월간"
            }
        }

        var periodLength: TimeInterval {
            switch self {
            case .fiveHour: return 5 * 3600
            case .weekly:   return 7 * 86400
            case .monthly, .none: return 30 * 86400
            }
        }
    }

    var codexPrimaryWindow: CodexPrimaryWindow { .resolve(codexCurrent) }
    var codexUsesFiveHour: Bool { codexPrimaryWindow == .fiveHour }
    var codexPrimaryPct: Double? { codexCurrent.flatMap { codexPrimaryWindow.pct(from: $0) } }
    var codexPrimaryResetAt: Date? { codexCurrent.flatMap { codexPrimaryWindow.resetAt(from: $0) } }
    var codexPrimaryLabel: String { codexPrimaryWindow.label }
    var codexPrimaryPeriodLength: TimeInterval { codexPrimaryWindow.periodLength }

    var codexPrimaryProjectedPct: Double? {
        ViewModel.projectedPct(current: codexPrimaryPct, resetAt: codexPrimaryResetAt,
                               periodLength: codexPrimaryPeriodLength, now: now)
    }
    var codexPrimaryExhaustionAt: Date? {
        ViewModel.projectedExhaustionDate(current: codexPrimaryPct, resetAt: codexPrimaryResetAt,
                                          periodLength: codexPrimaryPeriodLength, now: now)
    }
    var codex7dProjectedPct: Double? {
        ViewModel.projectedPct(current: codexCurrent?.sevenDayPct, resetAt: codexCurrent?.sevenDayResetAt,
                               periodLength: 7 * 86400, now: now)
    }
    var codex7dExhaustionAt: Date? {
        ViewModel.projectedExhaustionDate(current: codexCurrent?.sevenDayPct, resetAt: codexCurrent?.sevenDayResetAt,
                                          periodLength: 7 * 86400, now: now)
    }

    /// Codex 대표 창 차트 시계열 — 우선순위 5h > 주간(7d) > 월간을 현재 창으로 필터(#151).
    /// 대표 창은 **가장 최근 스냅샷** 기준으로 정하고, 그 창의 값만 뽑는다.
    nonisolated static func codexPrimarySeries(_ history: [CodexSnapshot]) -> [(Date, Double)] {
        guard let last = history.last else { return [] }
        let kind = CodexPrimaryWindow.resolve(last)
        return currentWindowSeries(history, takenAt: \.takenAt,
                                   pct: { kind.pct(from: $0) },
                                   resetAt: { kind.resetAt(from: $0) })
    }

    // MARK: - Pace prediction

    // 현재 페이스로 주기 끝까지 갔을 때 예상 사용률(%).
    // current: 현재 % (0~100), resetAt: 주기 끝, periodLength: 주기 전체 길이(초).
    // 경과시간이 너무 짧으면 노이즈 → nil.
    nonisolated static func projectedPct(current: Double?, resetAt: Date?, periodLength: TimeInterval, now: Date) -> Double? {
        guard let current, let resetAt else { return nil }
        let remaining = resetAt.timeIntervalSince(now)
        let elapsed = periodLength - remaining
        // 5h 창은 15분 미만, 그 외는 주기의 5% 미만이면 예측 보류
        let minElapsed = max(15 * 60, periodLength * 0.05)
        guard elapsed >= minElapsed, elapsed > 0 else { return nil }
        return current * (periodLength / elapsed)
    }

    // 페이스가 100%를 초과할 때, 한도 도달 예상 시각.
    nonisolated static func projectedExhaustionDate(current: Double?, resetAt: Date?, periodLength: TimeInterval, now: Date) -> Date? {
        guard let current, current > 0.1, let resetAt else { return nil }
        let elapsed = periodLength - resetAt.timeIntervalSince(now)
        let minElapsed = max(15 * 60, periodLength * 0.05)
        guard elapsed >= minElapsed else { return nil }
        let rate = current / elapsed                  // %/sec
        let remainingPct = 100.0 - current
        guard rate > 0, remainingPct > 0 else { return nil }
        let secondsToFull = remainingPct / rate
        let exhaust = now.addingTimeInterval(secondsToFull)
        // 리셋 이후라면 도달 안 함
        return exhaust < resetAt ? exhaust : nil
    }

    /// 시간순 시계열에서 **인접한 동일 timestamp** 항목을 마지막 값으로 합친다.
    /// 같은 초에 두 번 폴링되면 takenAt 이 정확히 중복될 수 있는데, 차트가
    /// `ForEach(series, id: \.0)`로 Date 를 id 로 쓰므로 중복 id 가 AreaMark 폴리곤을
    /// 잘못 이어 삼각형 노치를 만든다 → 인접 중복을 제거해 id 유일성을 보장.
    /// (입력은 시간순 정렬 가정 — 중복 폴은 항상 인접하므로 last 만 비교하면 충분.)
    nonisolated static func dedupAdjacentByTime(_ series: [(Date, Double)]) -> [(Date, Double)] {
        var out: [(Date, Double)] = []
        for p in series {
            if let last = out.last, last.0 == p.0 {
                out[out.count - 1].1 = p.1
            } else {
                out.append(p)
            }
        }
        return out
    }

    /// 차트/펫용 시계열 빌더 — **현재 창에 속하는 점만** 남긴다. Claude 5h와 Codex 대표 창이 공유.
    ///
    /// 이전(만료) 창의 점이 섞이면 두 세션 사이 수시간 빈 구간을 .linear 보간이
    /// 대각선으로 잇고 그 아래가 채워져 "초반부분 색칠이 튀는" 아티팩트가 생긴다.
    /// resetAt 은 폴마다 ±1s 흔들리므로 정확 비교 대신 60s slack 으로 같은 창을 묶는다
    /// (NotificationManager 의 resetAt 비교와 동일한 관례). pct==0/nil 은 제외하고,
    /// 마지막으로 중복 timestamp 를 합친다(`dedupAdjacentByTime` 참조).
    nonisolated static func currentWindowSeries<S>(
        _ history: [S],
        takenAt: (S) -> Date,
        pct: (S) -> Double?,
        resetAt: (S) -> Date?
    ) -> [(Date, Double)] {
        let currentReset = history.last(where: { resetAt($0) != nil }).flatMap(resetAt)
        let filtered: [(Date, Double)] = history.compactMap { s in
            if let cur = currentReset {
                guard let r = resetAt(s), abs(r.timeIntervalSince(cur)) < 60 else { return nil }
            }
            return pct(s).flatMap { v in v > 0 ? (takenAt(s), v) : nil }
        }
        return dedupAdjacentByTime(filtered)
    }

    // Claude 대표 창 — 우선순위 5h > 주간(7d). 2026-10-30부터 인증된 Ultra 계정은 `/usage`에
    // `five_hour`가 `null`로 와서(주간 한도만 남음) 5h만 보던 큰 숫자·스파크라인·펫·메뉴바가
    // 통째로 비었다. `CodexPrimaryWindow`와 같은 구조로, 창 종류별 분기는 이 enum 안에만 둔다.
    enum ClaudePrimaryWindow {
        case fiveHour, weekly, none

        static func resolve(_ snapshot: UsageSnapshot?) -> ClaudePrimaryWindow {
            guard let s = snapshot else { return .none }
            if s.fiveHourPct != nil { return .fiveHour }
            if s.sevenDayPct != nil { return .weekly }
            return .none
        }

        func pct(from s: UsageSnapshot) -> Double? {
            switch self {
            case .fiveHour: return s.fiveHourPct
            case .weekly:   return s.sevenDayPct
            case .none:     return nil
            }
        }

        func resetAt(from s: UsageSnapshot) -> Date? {
            switch self {
            case .fiveHour: return s.fiveHourResetAt
            case .weekly:   return s.sevenDayResetAt
            case .none:     return nil
            }
        }

        var label: String {
            switch self {
            case .fiveHour: return "5시간 창"
            case .weekly, .none: return "주간"
            }
        }

        var periodLength: TimeInterval {
            switch self {
            case .fiveHour: return 5 * 3600
            case .weekly, .none: return 7 * 86400
            }
        }
    }

    var claudePrimaryWindow: ClaudePrimaryWindow { .resolve(claudeCurrent) }
    var claudeUsesFiveHour: Bool { claudePrimaryWindow == .fiveHour }
    var claudePrimaryPct: Double? { claudeCurrent.flatMap { claudePrimaryWindow.pct(from: $0) } }
    var claudePrimaryResetAt: Date? { claudeCurrent.flatMap { claudePrimaryWindow.resetAt(from: $0) } }
    var claudePrimaryLabel: String { claudePrimaryWindow.label }
    var claudePrimaryPeriodLength: TimeInterval { claudePrimaryWindow.periodLength }

    /// Claude 대표 창 차트/펫용 시계열 — 대표 창은 **가장 최근 스냅샷** 기준으로 정하고 그 창의
    /// 현재 리셋 주기에 속하는 점만 뽑는다(만료 창이 섞이면 펫이 빈 구간을 가로질러 걷는다).
    nonisolated static func claudePrimarySeries(_ history: [UsageSnapshot]) -> [(Date, Double)] {
        guard let last = history.last else { return [] }
        let kind = ClaudePrimaryWindow.resolve(last)
        return currentWindowSeries(history, takenAt: \.takenAt,
                                   pct: { kind.pct(from: $0) },
                                   resetAt: { kind.resetAt(from: $0) })
    }

    var claudePrimaryProjectedPct: Double? {
        ViewModel.projectedPct(current: claudePrimaryPct, resetAt: claudePrimaryResetAt,
                               periodLength: claudePrimaryPeriodLength, now: now)
    }
    var claudePrimaryExhaustionAt: Date? {
        ViewModel.projectedExhaustionDate(current: claudePrimaryPct, resetAt: claudePrimaryResetAt,
                                          periodLength: claudePrimaryPeriodLength, now: now)
    }
    var claude7dProjectedPct: Double? {
        ViewModel.projectedPct(
            current: claudeCurrent?.sevenDayPct,
            resetAt: claudeCurrent?.sevenDayResetAt,
            periodLength: 7 * 86400, now: now
        )
    }
    var claude7dExhaustionAt: Date? {
        ViewModel.projectedExhaustionDate(
            current: claudeCurrent?.sevenDayPct,
            resetAt: claudeCurrent?.sevenDayResetAt,
            periodLength: 7 * 86400, now: now
        )
    }

    // Cursor: % = 현재 사용 / 한도. Ultra는 cents, Pro는 requests.
    var cursorCurrentPct: Double? {
        guard let c = cursorCurrent else { return nil }
        if c.plan == .ultra, let cents = c.totalCents, let maxC = c.maxCents, maxC > 0 {
            return cents / maxC * 100
        }
        if let req = c.totalRequests, let maxR = c.maxRequests, maxR > 0 {
            return Double(req) / Double(maxR) * 100
        }
        return nil
    }
    var cursorPeriodLength: TimeInterval {
        guard let r = cursorCurrent?.resetAt,
              let start = Calendar.utcGregorian.date(byAdding: .month, value: -1, to: r)
        else { return 30 * 86400 }
        return r.timeIntervalSince(start)
    }
    var cursorProjectedPct: Double? {
        ViewModel.projectedPct(
            current: cursorCurrentPct,
            resetAt: cursorCurrent?.resetAt,
            periodLength: cursorPeriodLength, now: now
        )
    }
    var cursorExhaustionAt: Date? {
        ViewModel.projectedExhaustionDate(
            current: cursorCurrentPct,
            resetAt: cursorCurrent?.resetAt,
            periodLength: cursorPeriodLength, now: now
        )
    }

    // MARK: - Gym (Rate Limit)

    /// Rate Limit 도장 — 7d resetAt이 변경된 cycle에서 *직전* pct가 < 80%면 +1.
    /// `lastClaudeSevenDayReset`/`lastClaudeSevenDayPctSeen`은 `UsageEventProducer.ingestClaude`가
    /// 같은 cycle 안 뒷쪽에서 갱신하므로 *그 전*에 비교해야 직전 값 유지된 상태로 detect.
    /// (refreshClaude의 호출 순서가 이 전제다 — evaluateRateLimitGym → ingestClaude.)
    private func evaluateRateLimitGym(_ snap: UsageSnapshot) {
        let s = Settings.shared
        guard let newReset = snap.sevenDayResetAt,
              let lastReset = s.lastClaudeSevenDayReset,
              newReset != lastReset,                   // 윈도우 변경
              let lastPct = s.lastClaudeSevenDayPctSeen,
              lastPct < 80 else { return }
        s.rateLimitWeeksPassed += 1
        DebugLog.log("Gym RateLimit: weeks=\(s.rateLimitWeeksPassed) (last 7d=\(String(format: "%.1f", lastPct))%)")
    }

    // MARK: - Alert evaluation

    private func evaluateClaudeAlerts(_ snap: UsageSnapshot) {
        NotificationManager.shared.evaluate(
            key: "claude.5h",
            value: snap.fiveHourPct,
            resetAt: snap.fiveHourResetAt,
            title: "Claude 5시간 창"
        ) { t in "사용량이 \(t)%를 넘었습니다." }
        NotificationManager.shared.evaluate(
            key: "claude.7d",
            value: snap.sevenDayPct,
            resetAt: snap.sevenDayResetAt,
            title: "Claude 주간"
        ) { t in "주간 사용량이 \(t)%를 넘었습니다." }
    }

    private func evaluateCursorAlerts(_ snap: CursorSnapshot) {
        let pct: Double?
        if snap.plan == .ultra, let c = snap.totalCents, let m = snap.maxCents, m > 0 {
            pct = c / m * 100
        } else if let r = snap.totalRequests, let m = snap.maxRequests, m > 0 {
            pct = Double(r) / Double(m) * 100
        } else {
            pct = nil
        }
        NotificationManager.shared.evaluate(
            key: "cursor.month",
            value: pct,
            resetAt: snap.resetAt,
            title: "Cursor 월간"
        ) { t in "이번 달 사용량이 \(t)%를 넘었습니다." }
    }

    /// `await fetchEvents` 사이 다른 호출이 들어와 같은 events를 두 번 credit하는 race 방지.
    /// @MainActor라 단순 Bool 가드면 atomic. 두 번째 호출은 즉시 return.
    private var cursorEventsFetching: Bool = false

    private func fetchCursorEventsIncrement(periodStart: Date?) async {
        guard !cursorEventsFetching else { return }
        cursorEventsFetching = true
        defer { cursorEventsFetching = false }

        // 캐시된 이벤트가 periodStart 밖에 있으면 정리. cursorEvents는 시간순 불변이라
        // periodStart 미만은 prefix — 전체 스캔(removeAll) 대신 cut 지점까지만 제거 (issue #19-3).
        if let start = periodStart {
            let cut = cursorEvents.firstIndex { $0.timestamp >= start } ?? cursorEvents.count
            if cut > 0 { cursorEvents.removeFirst(cut) }
        }
        let lastKnown = cursorEvents.last?.timestamp
        do {
            let new = try await CursorAPI.shared.fetchEvents(sinceExclusive: lastKnown, periodStart: periodStart)
            if !new.isEmpty {
                for ev in new { SnapshotStore.cursorEvents.append(ev) }
                // fetchEvents는 서버 응답 순서(최신순)라 new 자체가 역순일 수 있음 → new만 정렬한 뒤
                // 이미 시간순인 cursorEvents와 O(n+m) merge. 폴링마다 full sort(O(n log n)) 대체 (issue #19-3).
                let sortedNew = new.sorted { $0.timestamp < $1.timestamp }
                var merged = Self.mergeSortedByTimestamp(cursorEvents, sortedNew)
                // 인메모리 상한 — 시작 시 loadRecent 상한과 동일. 청구 기간 내내 상한 없이 자라던
                // 것을 막는다. head(오래된 쪽)부터 버려도 누적 차트의 현재 총액은 now-point가
                // cursorCurrent.totalCents로 보정하므로 재시작 직후와 동일한 표시가 된다.
                if merged.count > Self.cursorEventsMemoryCap {
                    merged.removeFirst(merged.count - Self.cursorEventsMemoryCap)
                }
                cursorEvents = merged
                UsageEventProducer.ingestCursorEvents(new)
                BadgeRegistry.evaluate()
            }
        } catch {
            DebugLog.log(" fetchEvents failed: \(error.localizedDescription)")
        }
    }

    /// 인메모리 cursorEvents 상한 — 시작 시 loadRecent limit과 런타임 merge 후 트림이 공유.
    /// 헤비 Ultra 사용 월에도 매초 렌더 파이프라인이 다루는 배열 크기를 고정한다.
    nonisolated static let cursorEventsMemoryCap = 20000

    /// Ultra 누적 차트 시계열 — 이벤트를 시간순 누적합(달러)으로 변환한 뒤 다운샘플.
    /// 동일/역행 timestamp는 1ms씩 밀어 strict ascending 보장 (0-width segment가 차트에서
    /// 갭처럼 렌더되는 문제 — 기존 MainView.buildCumulativePoints의 관례를 그대로 옮김).
    /// cursorEvents didSet에서만 호출되므로 폴링당 최대 2회 (트림 + merge) — 렌더 hot path 밖.
    ///
    /// 입력이 역순이어도 정렬 후 계산한다(계약). 다만 **이미 오름차순이면 정렬을 건너뛴다** —
    /// `cursorEvents`는 초기 로드(sorted)·증분(`mergeSortedByTimestamp`)·트림(prefix 제거)
    /// 어느 경로로도 시간순 불변식이 유지되므로 실전에서는 항상 이 경로다. 20,000건 기준
    /// 선형 검사(≈2만 비교)가 재정렬(≈29만 비교)을 대체한다.
    nonisolated static func cumulativeSeries(events: [CursorEvent], maxPoints: Int = cursorChartMaxPoints) -> [(Date, Double)] {
        let ordered = isAscendingByTimestamp(events) ? events : events.sorted { $0.timestamp < $1.timestamp }
        var points: [(Date, Double)] = []
        points.reserveCapacity(ordered.count)
        var running: Double = 0
        var lastTs: Date? = nil
        for e in ordered {
            var ts = e.timestamp
            if let prev = lastTs, ts <= prev {
                ts = prev.addingTimeInterval(0.001)
            }
            running += e.chargedCents
            points.append((ts, running / 100.0))
            lastTs = ts
        }
        return downsampleKeepingLast(points, maxPoints: maxPoints)
    }

    /// 차트에 넘기는 최대 점 수. 패널 폭(~260pt) 대비 충분한 해상도이면서 Swift Charts가
    /// 매초 재레이아웃해도 부담 없는 수준. AreaMark+LineMark 2마크/점이므로 실제 마크 ≤ 2×이 값.
    nonisolated static let cursorChartMaxPoints = 240

    /// 다운샘플 — n ≤ maxPoints면 그대로, 아니면 그룹당 **마지막** 점만 남긴다 (최종 점 항상 포함).
    /// 누적(단조증가) 시계열에서 그룹 마지막을 남기면 각 구간 종점과 최종 총액이 정확히 보존된다.
    nonisolated static func downsampleKeepingLast(_ points: [(Date, Double)], maxPoints: Int) -> [(Date, Double)] {
        guard maxPoints > 0, points.count > maxPoints else { return points }
        let group = Int((Double(points.count) / Double(maxPoints)).rounded(.up))
        var out: [(Date, Double)] = []
        out.reserveCapacity(maxPoints + 1)
        var i = group - 1
        while i < points.count {
            out.append(points[i])
            i += group
        }
        if out.last!.0 != points[points.count - 1].0 {
            out.append(points[points.count - 1])
        }
        return out
    }

    /// timestamp 오름차순인지 선형 검사. 정렬 비용을 치를지 판단하는 데만 쓴다.
    nonisolated static func isAscendingByTimestamp(_ events: [CursorEvent]) -> Bool {
        guard events.count > 1 else { return true }
        for i in 1..<events.count where events[i].timestamp < events[i - 1].timestamp { return false }
        return true
    }

    /// 시간순 정렬된 두 배열을 O(n+m) 2-pointer로 병합 (issue #19-3).
    /// 입력은 둘 다 timestamp 오름차순이어야 하며 결과도 오름차순. 폴링마다 도는
    /// 전체 재정렬(O(n log n))을 대체한다.
    nonisolated static func mergeSortedByTimestamp(_ a: [CursorEvent], _ b: [CursorEvent]) -> [CursorEvent] {
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        var out: [CursorEvent] = []
        out.reserveCapacity(a.count + b.count)
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if a[i].timestamp <= b[j].timestamp { out.append(a[i]); i += 1 }
            else { out.append(b[j]); j += 1 }
        }
        if i < a.count { out.append(contentsOf: a[i...]) }
        if j < b.count { out.append(contentsOf: b[j...]) }
        return out
    }
}
