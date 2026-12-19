import AppKit
import SwiftUI

/// 월간 랭킹 보드. 개인/길드 스코프 전환 (개인: Top N + 내 순위, 길드: 길드 순위 + 시상대).
/// 탭이 떠 있는 동안 5분 주기 자동 새로고침(startAutoRefresh). `GachaView`의 .ranking 탭에
/// 임베드 — 별도 윈도우 없음.
struct RankingView: View {
    @ObservedObject var settings = Settings.shared
    @State private var entries: [RankingAPI.LeaderboardEntry] = []
    @State private var myRank: Int?
    @State private var myTotal: Int?
    @State private var totalPlayers: Int = 0
    @State private var loading: Bool = false
    @State private var error: String?
    @State private var lastRefresh: Date?
    @State private var periodResetAt: Date?
    @State private var previousMonth: RankingAPI.PreviousMonth?
    @State private var refreshTask: Task<Void, Never>?
    /// 시상대 한마디 입력 alert 트리거 + 초안.
    @State private var editingPodium: Bool = false
    @State private var podiumDraft: String = ""
    /// 개인/길드 스코프 — 세그먼트 토글. 길드 보드는 지연 로드(첫 전환 시 fetch).
    @State private var scope: Scope = .personal
    @State private var guildBoard: RankingAPI.GuildLeaderboardResponse?
    /// 사내 인증 시트 트리거. 현재 테넌트 배지는 `settings.currentTenant`(폴링/시트/자동팝업이
    /// 공유하는 단일 소스)를 읽으므로, 어느 경로로 인증해도 헤더가 즉시 갱신된다.
    @State private var showingVerify = false
    /// 테넌트 전용 공지 (전역 패치공지와 별개). 비어 있으면 배너 미표시.
    @State private var tenantAnnouncements: [RankingAPI.TenantAnnouncementRow] = []
    /// RP 적립 이력 시트 트리거.
    @State private var showingRpHistory = false
    /// 길드 방문 시트 — 리더보드 행의 "놀러가기".
    @State private var visitingGuild: RankingAPI.GuildLeaderboardEntry?

    enum Scope: String, CaseIterable, Identifiable {
        case personal, guild
        var id: String { rawValue }
        var title: String { self == .personal ? "이달의 VibeCoder" : "이달의 길드" }
        var pickerLabel: String { self == .personal ? "개인" : "길드" }
    }

    /// 한마디 미등록 시 말풍선 기본 placeholder (남의 칸 기준). 자유롭게 교체 가능.
    private static let defaultPodiumPlaceholder = "🎉"
    /// 시상대 한마디 최대 글자수.
    private static let podiumMessageMaxLen = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !RankingAPI.isConfigured {
                placeholderView("랭킹 기능이 이 빌드에 포함되지 않았습니다.")
            } else if !settings.rankingRegistered {
                VStack { placeholderView("공개 닉네임으로 랭킹에 참여하세요.")
                    AccountSettingsButton().padding()
                }
            } else {
                if settings.tenantReverifyDueAt != nil { reverifyBanner }
                if !tenantAnnouncements.isEmpty { tenantAnnouncementBanner }
                scopePicker
                Divider()
                switch scope {
                case .personal: content
                case .guild:    guildContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { startAutoRefresh() }
        .onReceive(NotificationCenter.default.publisher(for: .trainerAccountReady)) { note in
            guard let origin = note.object as? NSWindow, origin === GachaWindowController.shared.window else { return }
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rankingSynced)) { note in
            guard let payload = note.object as? RankingSyncPayload else { return }
            applySynced(payload)
        }
        .onDisappear {
            PollGate.rankingViewIsOpen = false
            refreshTask?.cancel()
        }
        .alert("시상대 한마디", isPresented: $editingPodium) {
            TextField("축하 인사를 남겨보세요", text: $podiumDraft)
                .onChange(of: podiumDraft) { newValue in
                    if newValue.count > Self.podiumMessageMaxLen {
                        podiumDraft = String(newValue.prefix(Self.podiumMessageMaxLen))
                    }
                }
            Button("등록") { submitPodiumMessage() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("한 번 등록하면 수정할 수 없습니다. \(Self.podiumMessageMaxLen)자 이내.")
        }
        .sheet(isPresented: $showingVerify) {
            TenantVerifyView(deviceId: settings.rankingDeviceID) {
                // 인증 성공 → 배지·보드 즉시 갱신.
                refresh()
            }
        }
        .sheet(isPresented: $showingRpHistory) {
            RPHistoryView { showingRpHistory = false }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: scope == .personal ? "wave.3.right" : "shield.lefthalf.filled")
                .foregroundStyle(scope == .personal ? .purple : .teal)
            Text(scope.title).font(.system(size: 14, weight: .semibold))
            if let reset = currentResetAt {
                Text("· \(formatResetCountdown(reset))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            // 테넌트 배지 / 사내 인증 진입 — gated 소속이면 배지, 기본(public) 등록자면 인증 버튼.
            // 재인증 대상은 소속이 게이트 테넌트라 아래 배지 분기에 걸려 진입로가 사라진다.
            // 그래서 배지 대신 '재인증' 버튼을 먼저 태운다(배너와 함께 두 진입로 확보).
            if settings.tenantReverifyDueAt != nil, settings.rankingRegistered {
                Button { showingVerify = true } label: {
                    Label("재인증", systemImage: "exclamationmark.shield")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("소속 재인증이 필요합니다. 회사 이메일로 다시 인증해 주세요.")
            } else if let tenant = settings.currentTenant, tenant != "public" {
                Text(tenant.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(Color.teal.opacity(0.18)))
                    .foregroundStyle(.teal)
                    .help("현재 \(tenant.uppercased()) 보드에 참여 중입니다.")
            } else if settings.rankingRegistered {
                Button { showingVerify = true } label: {
                    Label("사내 인증 🎁", systemImage: "lock.shield")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.teal))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("지금 회사 이메일로 인증하면 3,000 coin · 3,000 RP를 드립니다.")
            }
            Spacer()
            // RP 잔액 + 적립 이력 진입점. 정산 RP가 언제 얼마 들어왔는지 확인할 방법이 없어
            // 정상 적립도 "안 들어온다"로 읽히던 문제(#191)의 대응.
            Button { showingRpHistory = true } label: {
                HStack(spacing: 3) {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 10)).foregroundStyle(.cyan)
                    Text("\(settings.rp)")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                }
            }
            .buttonStyle(.plain)
            .help("RP 적립 이력 보기")
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("새로고침")
            }
        }
        .padding(12)
    }

    /// 현재 스코프의 월 리셋 시각 — 개인/길드 각각의 응답에서.
    private var currentResetAt: Date? {
        scope == .personal ? periodResetAt : guildBoard?.periodResetAt
    }

    private var scopePicker: some View {
        Picker("", selection: $scope) {
            ForEach(Scope.allCases) { s in
                // 길드 스코프 — 내가 남긴 방명록에 안 본 답글이 있으면 점 (가챠 탭 점과 같은 신호).
                Text(s == .guild && settings.hasUnseenGuestbookReplies ? "\(s.pickerLabel) •" : s.pickerLabel)
                    .tag(s)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onChange(of: scope) { newScope in
            // 길드 보드는 첫 전환 시 지연 로드 — 이미 받아온 값이 있으면 재사용.
            if newScope == .guild, guildBoard == nil { refresh() }
        }
    }

    /// 길드 스코프 콘텐츠 — 길드 랭킹 리스트 + 직전 달 시상대 (GuildLeaderboardView 순수 렌더).
    @ViewBuilder
    private var guildContent: some View {
        if let error, guildBoard == nil {
            Text(error).font(.system(size: 11)).foregroundStyle(.red).padding(12)
        } else if let board = guildBoard {
            if board.entries.isEmpty && board.previousMonth == nil {
                placeholderView("아직 등록된 길드가 없습니다.\n길드 탭에서 길드를 만들어 보세요.")
            } else {
                ScrollView {
                    GuildLeaderboardView(
                        board: board,
                        highlightGuildId: settings.guildID.isEmpty ? nil : settings.guildID,
                        onVisit: { visitingGuild = $0 },
                        unseenReplyGuildIds: settings.guildsWithUnseenReplies
                    )
                    .padding(12)
                }
                .sheet(item: $visitingGuild) { entry in
                    GuildVisitView(guildId: entry.guildId, guildName: entry.name)
                }
                footer
            }
        } else {
            placeholderView("불러오는 중…")
        }
    }

    /// "리셋까지 18일" / "오늘 리셋" 형태 — 사용자가 월 경계 직관적으로 인지하도록.
    private func formatResetCountdown(_ reset: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Date(), to: reset).day ?? 0
        if days <= 0 { return "오늘 리셋" }
        if days == 1 { return "내일 리셋" }
        return "리셋까지 \(days)일"
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let prev = previousMonth, !prev.entries.isEmpty {
                podiumSection(prev)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                Divider()
            }
            if let myRank, let myTotal {
                meBanner(rank: myRank, total: myTotal)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider()
            }
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
                    .padding(12)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        // 내 행 판정은 서버가 준 myRank로 — 닉네임 문자열 비교는 로컬 닉네임이 서버와
                        // 어긋나는 순간(변경 실패·구버전) 본인이 보드에서 사라진 것처럼 보였다.
                        LeaderboardRowView(entry: entry, isMe: myRank != nil && entry.rank == myRank)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        Divider()
                    }
                }
            }
            footer
        }
    }

    /// 직전 달 명예의 전당 — 올림픽 시상대 구도. 가운데 1위(최고단), 왼쪽 2위, 오른쪽 3위.
    /// 메달 + 펫 아바타 + 닉네임 + 최종 VP + 보상이 높이가 다른 단(pedestal) 위에 놓인다.
    private func podiumSection(_ prev: RankingAPI.PreviousMonth) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("🏆").font(.system(size: 13))
                Text("\(prev.period) 명예의 전당")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.yellow)
            }
            // 단(블록)은 .bottom 정렬로 바닥을 맞추고 높이만 다르게 한다. 2-1-3 순으로
            // 배치해야 1위가 가운데·최고단. 블록끼리는 간격 0으로 맞붙인다(실제 시상대처럼).
            // 캐릭터만 단 위에 서고, 닉네임·VP·보상 코인은 단 블록 안에 적힌다.
            // 참여자가 3명 미만이면 해당 자리는 빈 단으로 형태만 유지한다.
            HStack(alignment: .bottom, spacing: 0) {
                podiumColumn(prev.entries.first { $0.rank == 2 }, rank: 2, prev: prev)
                podiumColumn(prev.entries.first { $0.rank == 1 }, rank: 1, prev: prev)
                podiumColumn(prev.entries.first { $0.rank == 3 }, rank: 3, prev: prev)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// 시상대 한 열 — 한마디 말풍선(있을 때) + 캐릭터(단 위) + 등수별 높이의 단. 빈 자리는 placeholder.
    private func podiumColumn(_ entry: RankingAPI.PreviousMonthEntry?, rank: Int,
                              prev: RankingAPI.PreviousMonth) -> some View {
        VStack(spacing: 2) {
            podiumBubble(entry: entry, rank: rank, isMine: prev.myRank == rank)
            PodiumAvatar(entry: entry, rank: rank, isMine: prev.myRank == rank)
            PodiumStep(entry: entry, rank: rank)
        }
        .frame(maxWidth: .infinity)
    }

    /// 시상대 한마디 말풍선. 등록된 메시지 표시 / 내 칸 미등록이면 등록 CTA / 남의 칸 미등록이면 기본 placeholder.
    /// 폰트는 1위가 가장 크고 3위가 가장 작다. 빈 자리(entry == nil)는 말풍선 없음.
    @ViewBuilder
    private func podiumBubble(entry: RankingAPI.PreviousMonthEntry?, rank: Int, isMine: Bool) -> some View {
        if let entry {
            let size = podiumBubbleFontSize(rank)
            if let msg = entry.message, !msg.isEmpty {
                PodiumSpeechBubble(text: msg, fontSize: size, rank: rank, style: .filled)
            } else if isMine {
                Button {
                    podiumDraft = ""
                    error = nil
                    editingPodium = true
                } label: {
                    PodiumSpeechBubble(text: "✏️ 한마디 남기기", fontSize: size, rank: rank, style: .cta)
                }
                .buttonStyle(.plain)
                .help("한 번 등록하면 변경할 수 없습니다")
            } else {
                PodiumSpeechBubble(text: Self.defaultPodiumPlaceholder, fontSize: size, rank: rank, style: .placeholder)
            }
        }
    }

    /// 등수별 한마디 폰트 크기 — 1위가 가장 크고 3위가 가장 작다.
    private func podiumBubbleFontSize(_ rank: Int) -> CGFloat {
        switch rank { case 1: return 13; case 2: return 11; default: return 9 }
    }

    /// 시상대 한마디 등록 — 본인 우승 칸에 1회. trim + 길이 검증 후 서버 호출, 성공 시 refresh로 잠금 반영.
    private func submitPodiumMessage() {
        guard let prev = previousMonth, let rank = prev.myRank else { return }
        let msg = podiumDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty, msg.count <= Self.podiumMessageMaxLen else { return }
        guard let hmacKey = Keychain.loadRankingHmacKey() else {
            error = "인증 키를 찾을 수 없습니다."
            return
        }
        let deviceId = settings.rankingDeviceID
        guard !deviceId.isEmpty else { return }
        Task { @MainActor in
            do {
                _ = try await RankingAPI.shared.setPodiumMessage(
                    deviceId: deviceId, period: prev.period, rank: rank,
                    message: msg, hmacKeyBase64: hmacKey)
                refresh()   // 서버 반영분 재조회 → 말풍선이 등록 메시지로 잠긴다.
            } catch {
                self.error = error.friendlyDescription
            }
        }
    }

    private func meBanner(rank: Int, total: Int) -> some View {
        HStack {
            Text("내 순위").font(.system(size: 11)).foregroundStyle(.secondary)
            Text("#\(rank)").font(.system(size: 16, weight: .bold)).monospacedDigit()
            Text("/ \(totalPlayers)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Text(formatVP(total))
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.purple)
        }
    }

    /// VP 점수 표시 — 천 단위 콤마 + " VP" 접미사. monospaced 폰트와 함께 사용.
    private func formatVP(_ n: Int) -> String { formatVPLabel(n) }

    private var footer: some View {
        HStack {
            if let lastRefresh {
                Text("\(lastRefresh.formatted(date: .omitted, time: .shortened)) 기준")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Text("총 \(totalPlayers)명")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// 테넌트 전용 공지 배너 — 현재 테넌트의 활성 공지(최신순). 전역 패치공지와 별개 표면(§D7).
    private var tenantAnnouncementBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(tenantAnnouncements) { a in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "megaphone.fill").font(.system(size: 9)).foregroundStyle(.teal)
                        Text(a.title).font(.system(size: 11, weight: .semibold))
                    }
                    Text(a.body).font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.teal.opacity(0.08)))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    /// 소속 재인증 요구 배너. 기한 전(유예)엔 남은 기간 안내, 지나면 이미 강등된 상태라 톤을 바꾼다.
    /// 진입점은 기존 사내 인증 시트를 그대로 재사용 — 서버가 재인증 대상을 통과시켜 준다.
    @ViewBuilder
    private var reverifyBanner: some View {
        let due = settings.tenantReverifyDueAt ?? Date()
        let expired = due <= Date()
        HStack(spacing: 8) {
            Image(systemName: expired ? "exclamationmark.triangle.fill" : "clock.badge.exclamationmark")
                .font(.system(size: 11))
                .foregroundStyle(expired ? .red : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(expired ? "소속 인증이 만료되었습니다" : "소속 재인증이 필요합니다")
                    .font(.system(size: 11, weight: .semibold))
                Text(expired
                     ? "사내 랭킹·게시판이 잠겼습니다. 재인증하면 바로 복구됩니다."
                     : "\(reverifyRemainingLabel(until: due)) 안에 인증하지 않으면 사내 랭킹·게시판이 잠깁니다.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("재인증") { showingVerify = true }
                .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8)
            .fill((expired ? Color.red : Color.orange).opacity(0.10)))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    /// 남은 유예 기간 라벨 — 하루 미만이면 시간 단위로 떨어뜨려 임박함을 드러낸다.
    private func reverifyRemainingLabel(until: Date) -> String {
        let sec = max(0, until.timeIntervalSinceNow)
        let days = Int(sec / 86_400)
        if days >= 1 { return "\(days)일" }
        return "\(max(1, Int(ceil(sec / 3_600))))시간"
    }

    private func placeholderView(_ msg: String) -> some View {
        GateMessageView(icon: "trophy", message: msg)
    }

    /// 화면에 들어올 때 1회 즉시 갱신. 이후 주기 갱신은 `ViewModel`의 sync(600s)가 `.rankingSynced`로
    /// 밀어준다 — 자체 폴링 루프는 없다.
    ///
    /// 예전엔 여기서 300s 루프를 돌리며 매번 `leaderboard` + `tenant-announcements` 두 함수를
    /// 호출했다(사용자당 576회/일). 화면마다 각자 폴링하는 구조가 무료 플랜 쿼터를 넘긴 주원인이다.
    private func startAutoRefresh() {
        PollGate.rankingViewIsOpen = true
        refresh()
    }

    /// sync가 실어 보낸 랭킹 섹션 반영 — `refresh()`의 성공 경로와 같은 필드를 채운다.
    private func applySynced(_ payload: RankingSyncPayload) {
        let resp = payload.leaderboard
        entries = resp.entries
        myRank = resp.myRank
        myTotal = resp.myTotalCoins
        settings.applyMyMedals(resp.myMedals)
        totalPlayers = resp.total
        periodResetAt = resp.periodResetAt
        previousMonth = resp.previousMonth
        settings.currentTenant = resp.tenant
        settings.tenantReverifyDueAt = resp.reverifyDueAt
        lastRefresh = Date()
        tenantAnnouncements = payload.tenantAnnouncements
    }

    private func refresh() {
        loading = true
        error = nil
        let deviceId = settings.rankingDeviceID.isEmpty ? nil : settings.rankingDeviceID
        let needGuild = scope == .guild || guildBoard != nil   // 길드 스코프면 항상, 아니면 이미 받아온 경우만 갱신
        Task { @MainActor in
            defer { loading = false }
            do {
                let resp = try await RankingAPI.shared.fetchLeaderboard(deviceId: deviceId)
                entries = resp.entries
                myRank = resp.myRank
                myTotal = resp.myTotalCoins
                settings.applyMyMedals(resp.myMedals)
                totalPlayers = resp.total
                periodResetAt = resp.periodResetAt
                previousMonth = resp.previousMonth
                // 현재 소속 캐시 — 헤더 배지(단일 소스)이자 자동 팝업 판정용. 랭킹 탭만 열고 폴링
                // 전이어도 최신 소속을 반영한다.
                settings.currentTenant = resp.tenant
                settings.tenantReverifyDueAt = resp.reverifyDueAt
                lastRefresh = Date()
                // 테넌트 전용 공지 — 실패해도 보드를 가리지 않게 조용히 무시.
                if let ann = try? await RankingAPI.shared.fetchTenantAnnouncements(deviceId: deviceId) {
                    tenantAnnouncements = ann.announcements
                }
            } catch is CancellationError {
                return
            } catch {
                self.error = error.friendlyDescription
            }
            if needGuild {
                // 길드 랭킹은 실패해도 개인 보드를 가리지 않게 조용히 무시.
                if let board = try? await RankingAPI.shared.fetchGuildLeaderboard(deviceId: deviceId) {
                    guildBoard = board
                    // 깃발 이펙트가 쓰는 로고 캐시 보강 — 길드 탭을 안 거쳐도 여기서 채워진다.
                    if let mine = board.myGuild, let logo = mine.logo, !logo.isEmpty {
                        settings.guildID = mine.guildId
                        settings.guildLogo = logo
                    }
                }
            }
        }
    }
}

// MARK: - 행 (펫 아이콘 + 호버 popover)

/// 보드 한 행. 펫 아이콘 + 닉네임 + 코인. 호버 시 트레이너 카드 popover.
/// `PetSprite.image(...)`가 @MainActor라 CI strict concurrency가 호출 컨텍스트도 같은 격리
/// 요구 — 명시. body는 어차피 main actor라 동작 영향 없음.
@MainActor
private struct LeaderboardRowView: View {
    let entry: RankingAPI.LeaderboardEntry
    let isMe: Bool
    @State private var hovering: Bool = false
    /// 내 행은 서버 스냅샷 대신 로컬 트레이너 카드를 실시간 반영하기 위해 관찰
    /// (레포트에서 방금 바꾼 아바타·배경·칭호가 서버 submit 왕복 없이 즉시 보이도록).
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        HStack(spacing: 10) {
            // identity 영역만 hover → 트레이너 카드. ✉️/VP는 이 영역 밖이라, 버튼으로
            // 마우스를 옮기면 hover 이탈로 카드가 먼저 닫혀 버튼이 한 번에 눌린다
            // (popover가 열린 채면 첫 클릭이 '닫기'로 소비되던 문제 해결).
            identityZone
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .popover(isPresented: $hovering, arrowEdge: .leading) { cardPopover }
            messageButton
                .frame(width: 30)
            Text(formatVPRow(entry.totalCoins))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.purple)
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(isMe ? Color.accentColor.opacity(0.12) : Color.clear)
    }

    /// 순위·아바타·닉네임·칭호 — hover 시 카드. (✉️/VP는 밖에 둬 원클릭 보장)
    private var identityZone: some View {
        HStack(spacing: 10) {
            rankBadge
            avatarIcon
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.nickname)
                    .font(.system(size: 12, weight: isMe ? .semibold : .regular))
                    .lineLimit(1)
                if let gh = entry.githubLogin {
                    Text("@\(gh)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            titleChip
                .frame(width: 130, alignment: .center)
        }
    }

    @ViewBuilder
    private var cardPopover: some View {
        // 내 행은 서버 스냅샷 대신 현재 로컬 프로필(레포트 편집 즉시 반영)을 렌더 — 아바타·배경·칭호·
        // 이펙트·길드명까지 최신값. 무거운 `current`는 hover 시점(이 popover)에서만 계산한다.
        // medals는 로컬에 없으므로 항상 서버 값(entry.medals)을 쓴다.
        let profile = isMe ? ProfileState.current(from: settings) : entry.profileJson
        if let profile {
            TrainerCardView(
                card: profile.card,
                trainerID: profile.trainerID,
                trainerName: entry.nickname,
                stats: profile.stats,
                badges: profile.badgeRowsForRender(),
                collections: profile.collectionRowsForRender(),
                    leagueTypes: profile.leagueTypesForRender,
                showWatermark: false,
                // 내 행만 길드기를 채운다 — 남의 행은 그 사람 길드 로고를 알 수 없다(기본 깃발).
                guildFlag: isMe ? GuildLogo.myFlagImage : nil,
                width: 460,
                medals: entry.medals,
                animatedAvatar: true,
                equippedEffects: Set((profile.equippedEffects ?? []).compactMap { EffectKind(rawValue: $0) }),
                guildName: profile.guildName
            )
            .padding(8)
        } else {
            // profileJson 없는 사용자 (구버전 클라이언트 등) — 닉네임/코인 정도만.
            VStack(spacing: 4) {
                Text(entry.nickname).font(.system(size: 13, weight: .semibold))
                Text("\(entry.totalCoins) coin").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }

    /// 쪽지 보내기 — 본인 행 제외, 랭킹 참여자만. 상대가 아직 쪽지를 시작 안 했으면
    /// 전송 시 "상대가 아직 쪽지를 시작하지 않았어요" 안내(작성 시트에서 처리).
    @ViewBuilder
    private var messageButton: some View {
        if !isMe && RankingAPI.isConfigured && Settings.shared.rankingRegistered {
            Button {
                DMWindowController.shared.present(composeTo: entry.nickname)
            } label: {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.teal)
                    .frame(width: 28, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("\(entry.nickname)님에게 쪽지")
        } else {
            Color.clear
        }
    }

    private var rankBadge: some View {
        Text("\(entry.rank)")
            .font(.system(size: 12, weight: entry.rank <= 3 ? .bold : .regular))
            .foregroundStyle(rankColor)
            .monospacedDigit()
            .frame(width: 26, alignment: .trailing)
    }

    /// 칭호 — 트레이너 카드 정체성의 핵심. 트로피 아이콘 + 카드 frame 색의 캡슐로 강조.
    /// 짧은 한국어("신입 트레이너")부터 긴 영어("Stack Overflow Hero")까지 다양해서 maxWidth
    /// 110으로 truncate. profileJson 없는 행(미옵트인 구버전)은 미표시.
    @ViewBuilder
    private var titleChip: some View {
        if let card = displayCard {
            let title = card.title
            let frame = card.frame
            HStack(spacing: 3) {
                Image(systemName: "rosette")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(frame.color)
                Text(title.displayName)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(frame.color.opacity(0.15))
            )
            .overlay(
                Capsule().stroke(frame.color.opacity(0.4), lineWidth: 0.5)
            )
        } else {
            Color.clear
        }
    }

    private var rankColor: Color {
        switch entry.rank {
        case 1: return .yellow
        case 2: return .gray
        case 3: return AppColors.bronze
        default: return .primary
        }
    }

    /// 펫 아바타 — 호버 popover에 떠 있는 카드의 축소판. variant hue 반영.
    @ViewBuilder
    private var avatarIcon: some View {
        if let kind = avatarKind {
            let image = PetSprite.image(for: kind, action: .walk, frameIndex: 0)
            let isRainbow = avatarVariant == PetOwnership.prestigeVariant
            ZStack {
                if let nsImage = image {
                    Image(nsImage: nsImage)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        // 리스트라 애니는 생략 — 정적 홀로 틴트 + 🌈 표식으로 레인보우 레어를 알림.
                        .hueRotation(.degrees(isRainbow ? 0 : WalkingCat.hueDegrees(for: avatarVariant)))
                        .colorMultiply(isRainbow ? WalkingCat.prestigeTint(at: 0) : .white)
                        .saturation(avatarVariant > 0 ? 1.15 : 1.0)
                        .scaleEffect(x: kind.defaultFacingLeft ? -1 : 1, y: 1)
                } else {
                    Image(systemName: "questionmark.square.dashed")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
            .overlay(alignment: .topTrailing) {
                if isRainbow {
                    Text("🌈").font(.system(size: 10))
                        .help("레인보우 레어 보유")
                        .offset(x: 3, y: -3)
                }
            }
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }

    /// 내 행은 로컬 트레이너 카드(레포트 편집 즉시 반영), 남은 서버 스냅샷. 아바타·칭호처럼
    /// 항상 보이는 부분은 이 가벼운 경로로 그린다 (전체 `ProfileState.current`는 hover 카드에서만).
    private var displayCard: TrainerCard? {
        isMe ? settings.trainerCard : entry.profileJson?.card
    }
    private var avatarKind: PetKind? { displayCard?.avatar.kind }
    private var avatarVariant: Int { displayCard?.avatar.variant ?? 0 }

    private func formatVPRow(_ n: Int) -> String { formatVPLabel(n) }
}

/// VP 점수 표시용 공유 포매터·헬퍼 — 천 단위 콤마 + " VP". body 경로에서 매번 NumberFormatter를
/// 생성하지 않도록 1회만 만들고 RankingView·LeaderboardRowView가 공유한다.
private let vpDecimalFormatter: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f
}()
private func formatVPLabel(_ n: Int) -> String {
    "\(vpDecimalFormatter.string(from: NSNumber(value: n)) ?? "\(n)") VP"
}

// MARK: - 시상대 캐릭터 (단 위에 서는 펫)

/// 개인 시상대 아바타 — 남의 칸은 제출 스냅샷, 내 칸은 현재 트레이너 카드(레포트)를 실시간
/// 반영해 공용 렌더(`PodiumPetAvatar`)에 넘긴다.
@MainActor
private struct PodiumAvatar: View {
    let entry: RankingAPI.PreviousMonthEntry?
    let rank: Int

    /// 본인 칸이면 과거 스냅샷 대신 현재 트레이너 카드(레포트) 아바타·이펙트를 실시간 반영한다.
    var isMine: Bool = false
    @ObservedObject private var settings = Settings.shared

    private var avatarKind: PetKind? {
        isMine ? settings.trainerCard.avatar.kind : entry?.profileJson?.card.avatar.kind
    }
    private var variant: Int {
        isMine ? settings.trainerCard.avatar.variant : (entry?.profileJson?.card.avatar.variant ?? 0)
    }
    /// 시상대 펫에 입힐 RP 이펙트. 본인 칸은 현재 장착분, 남의 칸은 제출 스냅샷(신빌드 제출만 채워짐).
    private var effects: Set<EffectKind> {
        if isMine { return settings.equippedEffects[settings.trainerCard.avatar.kind] ?? [] }
        return Set((entry?.profileJson?.equippedEffects ?? []).compactMap { EffectKind(rawValue: $0) })
    }

    var body: some View {
        // 남의 칸은 그 사람 길드를 알 수 없다(제출 스냅샷에 로고가 없음) → nil로 두고 기본 깃발.
        PodiumPetAvatar(kind: avatarKind, variant: variant, rank: rank, effects: effects,
                        guildFlag: isMine ? GuildLogo.myFlagImage : nil)
    }
}

/// 시상대 단 위에 서는 펫 — 개인/길드 공용. 컬럼 폭 안을 좌우로 배회하며 walk 사이클을 돌고,
/// 1위는 왕관 + 금색 glow, 장착 RP 이펙트를 앞뒤로 겹친다. 빈 자리는 심볼 placeholder.
/// `@MainActor` 사유는 LeaderboardRowView 와 동일 (CI strict concurrency).
@MainActor
struct PodiumPetAvatar: View {
    /// 창이 안 보이면 프레임 루프를 멈춘다 (WindowVisibility.swift).
    @Environment(\.windowIsVisible) private var windowIsVisible
    /// 단 위에 세울 펫. nil이면 placeholder만 그린다.
    let kind: PetKind?
    var variant: Int = 0
    let rank: Int
    /// 펫에 입힐 RP 코스메틱 이펙트.
    var effects: Set<EffectKind> = []
    /// 빈 자리에 그릴 SF Symbol — 개인 시상대는 점선 인물, 길드는 발자국.
    var placeholderSymbol: String = "person.crop.circle.dashed"
    /// 깃발 이펙트용 길드 로고 — 이 펫의 길드를 아는 칸(= 내 칸)만 채운다.
    var guildFlag: NSImage? = nil

    private var size: CGFloat { rank == 1 ? 46 : 34 }

    var body: some View {
        VStack(spacing: 1) {
            // 1위만 왕관 — 한눈에 챔피언임을 알린다.
            if rank == 1 {
                Text("👑")
                    .font(.system(size: 18))
                    .shadow(color: .yellow.opacity(0.7), radius: 4)
            }
            if let kind {
                // 단 위를 좌우로 돌아다니는 펫 — 이동 폭은 컬럼이 주는 가용 공간(상한 둠).
                GeometryReader { geo in
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !windowIsVisible)) { ctx in
                        wanderingPet(kind: kind, width: geo.size.width,
                                     now: ctx.date.timeIntervalSinceReferenceDate)
                    }
                }
                .frame(height: size)
            } else {
                // 참여자가 없는 자리 — 실루엣으로 형태만 유지.
                Image(systemName: placeholderSymbol)
                    .font(.system(size: size * 0.72))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .frame(width: size, height: size)
            }
        }
    }

    // 컬럼 폭 안에서 좌우로 핑퐁하며 walk 사이클을 도는 펫 + RP 이펙트. 그림자도 함께 이동.
    @ViewBuilder
    private func wanderingPet(kind: PetKind, width: CGFloat, now: Double) -> some View {
        let travel = min(max(0, (width - size) / 2), size * 1.3)   // 과도한 이동 방지 상한
        let period = rank == 1 ? 3.6 : 4.4                          // 왕복 주기 (1위 약간 활발)
        let phase = (now / period).truncatingRemainder(dividingBy: 1.0)
        let tri = abs(phase * 2 - 1)                                // 1→0→1 삼각파
        let x = (1 - tri * 2) * travel                             // 좌 ↔ 우
        let movingRight = phase < 0.5
        let count = max(1, PetSprite.frames(for: kind, action: .walk).count)
        let idx = Int(now * 8) % count
        ZStack {
            // 발밑 타원 그림자 — 펫과 함께 이동.
            Ellipse()
                .fill(Color.black.opacity(0.22))
                .frame(width: size * 0.62, height: size * 0.16)
                .offset(y: size * 0.46)
                .blur(radius: 1.5)
            effectLayer(.backdrop, facingRight: movingRight)   // 광원·무지개 (뒤)
            petSprite(kind: kind, frameIndex: idx, facingRight: movingRight, now: now)
            effectLayer(.particles, facingRight: movingRight)  // 발자국·잔상 (앞)
        }
        .frame(width: size, height: size)
        .offset(x: x)
        .frame(width: width, height: size, alignment: .center)
    }

    @ViewBuilder
    private func petSprite(kind: PetKind, frameIndex: Int, facingRight: Bool, now: Double) -> some View {
        if let img = PetSprite.image(for: kind, action: .walk, frameIndex: frameIndex) {
            // 레인보우 레어(variant 4)는 hueDegrees가 0이라 기본색으로 보였다(#266) — 트레이너 카드와
            // 같은 시간 기반 순환을 입힌다. TimelineView가 이미 30Hz로 now를 갱신한다.
            let isRainbow = variant == PetOwnership.prestigeVariant
            Image(nsImage: img)
                .interpolation(.none)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .hueRotation(.degrees(isRainbow ? WalkingCat.prestigeHueDegrees(at: now) : WalkingCat.hueDegrees(for: variant)))
                .saturation(variant > 0 ? 1.15 : 1.0)
                .colorMultiply(isRainbow ? WalkingCat.prestigeTint(at: now) : .white)
                .scaleEffect(x: kind.defaultFacingLeft == facingRight ? -1 : 1, y: 1)
                // 1위 캐릭터는 금색 glow로 빛나게.
                .shadow(color: rank == 1 ? .yellow.opacity(0.8) : .clear,
                        radius: rank == 1 ? 8 : 0)
        } else {
            Image(systemName: "questionmark.square.dashed").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func effectLayer(_ placement: PetEffectOverlay.Placement, facingRight: Bool) -> some View {
        if !effects.isEmpty {
            PetEffectOverlay(
                effects: effects,
                placement: placement,
                center: CGPoint(x: size / 2, y: size / 2),
                footY: size * 0.92,
                petHeight: size * 0.62,
                facingRight: facingRight,
                isMoving: true,
                guildFlag: guildFlag
            )
            .frame(width: size, height: size)
        }
    }
}

// MARK: - 시상대 단 도형 (윗변만 둥근 사각형)

/// 윗변 두 모서리만 둥근 사각형. macOS 13 타깃이라 `UnevenRoundedRectangle`(14+) 대신
/// 직접 Path로 그린다. 시상대 단의 "윗면만 둥근" 입체 실루엣을 만든다.
/// 윗변만 둥근 사각형 — 시상대 단(pedestal) 모양. 개인/길드 시상대가 공유한다.
struct TopRoundedRect: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY),
                       control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r),
                       control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - 시상대 단

/// 시상대 단(pedestal) — 등수 + 메달 + 닉네임 + 최종 VP + 보상 코인을 담는다.
/// 콘텐츠 높이는 공통이고 등수별 추가 높이(`extraHeight`)를 바닥에 채워 계단(1위 최고)을 만든다.
/// 윗변만 둥근 모양은 macOS 13 호환 위해 RoundedRectangle 전체 둥글림으로 근사.
@MainActor
private struct PodiumStep: View {
    let entry: RankingAPI.PreviousMonthEntry?
    let rank: Int

    private var rewardColor: Color {
        switch rank { case 1: return .yellow; case 2: return .gray; default: return .orange }
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text(podiumMedal(rank)).font(.system(size: 18))
                Text("\(rank)")
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(podiumColor(rank))
            }
            if let entry {
                Text(entry.nickname)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\(entry.totalCoins) VP")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                HStack(spacing: 3) {
                    CoinIcon(size: 12)
                    Text("+\(entry.rewardCoins)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(rewardColor)
                if let rp = entry.rewardRp {
                    Text("✦ +\(rp) RP")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.cyan)
                }
            } else {
                Text("기록 없음").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            // 등수별 계단 — 콘텐츠 아래에 정확히 그만큼 바닥을 채운다.
            Color.clear.frame(height: podiumExtraHeight(rank))
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(PodiumPedestal(rank: rank, highlight: nil))
    }

}

/// 입체 단 — 윗변만 둥근 메탈릭 그라데이션 + 윗면 하이라이트 띠 + 테두리.
/// 개인 시상대(`PodiumStep`)와 길드 시상대가 같은 재질을 쓰도록 공유한다.
struct PodiumPedestal: View {
    let rank: Int
    /// 내 칸 강조 테두리. nil이면 등수 색 기본 테두리.
    var highlight: Color?

    var body: some View {
        let c = podiumColor(rank)
        TopRoundedRect(radius: 8)
            .fill(
                LinearGradient(
                    colors: [c.opacity(0.55), c.opacity(0.32), c.opacity(0.15)],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .overlay(alignment: .top) {
                // 윗면 하이라이트 띠 — 빛 반사처럼 보여 입체감을 준다.
                TopRoundedRect(radius: 8)
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.35), .clear],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .frame(height: 10)
            }
            .overlay(
                TopRoundedRect(radius: 8)
                    .stroke(highlight ?? c.opacity(0.55), lineWidth: highlight == nil ? 0.75 : 1.75)
            )
    }
}

// MARK: - 시상대 공용 헬퍼 (PodiumCard / PodiumStep / PodiumPedestal / GuildLeaderboardView 공유)

/// 등수별 메달 이모지. 1/2/3 외에는 트로피.
func podiumMedal(_ rank: Int) -> String {
    switch rank { case 1: return "🥇"; case 2: return "🥈"; case 3: return "🥉"; default: return "🏆" }
}

/// 등수별 계단 높이 — 단 콘텐츠 아래에 채우는 여분(1위가 가장 높다). 개인/길드 시상대가 공유한다.
/// Spacer는 greedy라 조상 maxHeight를 만나면 단이 끝까지 늘어나므로 고정 filler를 쓴다.
func podiumExtraHeight(_ rank: Int) -> CGFloat {
    switch rank { case 1: return 22; case 2: return 12; default: return 0 }
}

/// 등수별 강조 색 — 금/은/동.
func podiumColor(_ rank: Int) -> Color {
    switch rank {
    case 1: return .yellow
    case 2: return .gray
    case 3: return AppColors.bronze
    default: return .secondary
    }
}

// MARK: - 시상대 한마디 말풍선

/// 우승자 한마디 말풍선 — 둥근 사각형 + 아래로 향한 꼬리. 등수색 테두리, style별 색/굵기 차이.
/// filled = 등록된 메시지 / cta = 내 칸 등록 유도 / placeholder = 남의 칸 미등록 기본값.
private struct PodiumSpeechBubble: View {
    enum Style { case filled, cta, placeholder }
    let text: String
    let fontSize: CGFloat
    let rank: Int
    let style: Style

    private var fillColor: Color {
        style == .placeholder ? Color.secondary.opacity(0.12) : Color(NSColor.windowBackgroundColor)
    }
    private var textColor: Color {
        switch style {
        case .cta:         return .accentColor
        case .placeholder: return .secondary
        case .filled:      return .primary
        }
    }
    private var borderColor: Color {
        podiumColor(rank).opacity(style == .placeholder ? 0.25 : 0.55)
    }

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: style == .filled ? .semibold : .regular))
            .foregroundStyle(textColor)
            .multilineTextAlignment(.center)
            .lineLimit(7)   // 1위 13pt·한글 50자 ≈ 5줄 → 여유. 안 잘림 보장.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: 148)   // 칸 폭(~152) 내에서 최대한 넓혀 줄 수↓ (132→148: 1위 7줄→5줄)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(fillColor)
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(borderColor, lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            )
            .overlay(alignment: .bottom) {
                // 아래로 향한 꼬리 — fill만(테두리 생략)으로 바닥 seam 회피. 살짝 겹쳐 자연스럽게.
                PodiumBubbleTail()
                    .fill(fillColor)
                    .frame(width: 11, height: 6)
                    .offset(y: 5)
            }
            .padding(.bottom, 5)  // 꼬리 공간 확보
    }
}

/// 아래로 향한 말풍선 꼬리 삼각형.
private struct PodiumBubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - RP 적립 이력

/// RP 증감 이력 시트. 정산이 알림 없이 조용히 적립돼 "안 들어온다"로 체감되던 문제(#191)의
/// 근거 화면 — 언제·왜·얼마가 오갔는지 한 화면에서 확인한다. 기록은 `RankPointLedger`가
/// 단일 경유점으로 쌓으므로 여기선 읽기만 한다.
private struct RPHistoryView: View {
    @ObservedObject private var settings = Settings.shared
    let onDone: () -> Void

    /// 최신순. 저장은 오래된 것 먼저라 표시에서만 뒤집는다.
    private var entries: [RPHistoryEntry] { settings.rpHistory.reversed() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "diamond.fill").font(.system(size: 11)).foregroundStyle(.cyan)
                Text("RP 적립 이력").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("닫기") { onDone() }.font(.system(size: 11))
            }
            HStack(spacing: 10) {
                Text("보유 \(settings.rp)")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                Text("누적 적립 \(settings.rpTotalEarned)")
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
            Divider()
            if entries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("아직 적립 이력이 없습니다.")
                        .font(.system(size: 12, weight: .semibold))
                    settlementNote
                }
                .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(entries) { e in
                            row(e)
                            Divider().opacity(0.4)
                        }
                    }
                }
                .frame(maxHeight: 260)
                Divider()
                settlementNote
            }
        }
        .padding(16).frame(width: 340)
    }

    /// 정산 기준 안내. **이력이 있을 때도** 보여준다 — 예전엔 빈 상태에만 있어서, 정작 정산을
    /// 받고 순위가 궁금해진 사용자는 이 설명을 볼 수 없었다.
    ///
    /// 두 번째 문장이 #247의 답이다. 주간 정산은 `finalize_weekly_rp_if_needed`가 그 주의
    /// `accepted_coins` 합으로 순위를 매기는데, 앱에 있는 보드는 월간(`monthly_leaderboard`,
    /// 이번 달 누적) 하나뿐이라 주간 순위를 대조해볼 화면이 없다. 월간 정산은 보드와 기준이
    /// 같으므로(둘 다 같은 달 `accepted_coins` 합) 어긋나지 않는다.
    private var settlementNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("RP는 사용량에 따라 실시간으로 오르지 않습니다. 매주 월요일(주간)·매월 1일(월간) 순위 정산 때 순위에 따라 지급됩니다.")
            Text("주간 정산 순위는 그 주에 오른 VP만으로 매깁니다. 랭킹 보드는 이번 달 누적 VP 순위라서, 같은 시점이라도 두 순위는 다를 수 있습니다.")
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ e: RPHistoryEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.label).font(.system(size: 12))
                Text(Self.dateFormatter.string(from: e.date))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(e.amount >= 0 ? "+\(e.amount)" : "\(e.amount)")
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(e.amount >= 0 ? Color.cyan : Color.secondary)
        }
        .padding(.vertical, 6)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd HH:mm"
        return f
    }()
}

// (별도 윈도우 컨트롤러 제거됨 — `GachaView`의 .ranking 탭에 임베드.
// 외부 진입은 `GachaWindowController.shared.present(tab: .ranking)`.)
