import SwiftUI

// 관장 실전 배틀 (gym-battle.md) — 도장 뱃지 획득의 **게이트**. metric이 tier 임계를 넘어 도전 자격이
// 열리면(BadgeRegistry.challengeableTier), 여기서 내 파티 vs 관장 팀을 실제로 붙여 **이겨야** 그 tier
// 뱃지를 획득한다. 배틀 재생은 아레나와 동일한 공유 컴포넌트(BattleReplayView)를 그대로 쓴다.
//
// 완전 로컬 — 관장 팀은 NPC 상수(GymLeader.team(tier:))라 서버 의존 0. 승패는 BattleEngine이 확정하고
// (결정론), 승리 시 즉시 defeatLeader로 뱃지·코인을 지급한 뒤 재생을 관전한다(아레나 관례와 동일:
// 결과 확정 → 재생). 재도전은 무제한(연습), 보상은 최초 획득 1회(creditedBadgeRewards dedup).
@MainActor
struct GymBattleView: View {
    /// 상대 — 지역 관장 또는 시즌 보스. 승리 처리·팀·대사·스킨은 전부 이쪽이 안다.
    let opponent: GymOpponent

    init(opponent: GymOpponent) { self.opponent = opponent }
    /// 지역 관장 호환 생성자.
    init(region: BadgeRegion, tier: BadgeTier) { self.opponent = .region(region, tier) }

    private var tier: BadgeTier { opponent.tier }

    @ObservedObject private var settings = Settings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var result: BattleResult?
    @State private var aSnaps: [BattlePetSnapshot] = []
    @State private var bSnaps: [BattlePetSnapshot] = []
    @State private var didWin = false
    @State private var rewardCoins = 0
    @State private var rewardTickets = 0
    @State private var rewardTitles: [CardTitle] = []
    @State private var attempt = 0
    /// 서버에서 로드한 내 강화 레벨(kind→level). 랭킹 미등록/로드 실패 시 빈 딕셔너리(=강화 0).
    @State private var enhanceLevels: [PetKind: Int] = [:]
    /// 직접 지휘(수동전) — 연습전과 다른 파일에 저장해 서로 덮어쓰지 않는다.
    @StateObject private var manualSession = ManualBattleSession(fileName: ManualBattleSession.gymFileName)
    @State private var showManual = false
    @State private var manualWin: GymOpponent.WinOutcome?
    /// 강화 레벨 로드가 끝났는지 — 끝나기 전에 시작하면 강화 0으로 싸우게 된다.
    @State private var ready = false

    private var owned: [PetKind] { PetKind.allCases.filter { settings.ownedPets[$0] != nil } }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                header
                if let r = result {
                    BattleReplayView(aSnaps: aSnaps, bSnaps: bSnaps, result: r, skins: opponent.skins) {
                        outcomeCard
                    }
                    .id(attempt)   // 재도전 시 완전 리셋(새 재생)
                } else if !ready {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("전투 준비 중…").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 176)
                } else {
                    modeChooser
                }
                footer
            }
            .padding(16)
        }
        .frame(width: 430)
        // 높이를 명시하지 않으면 시트가 콘텐츠 요구치를 못 받아 아래쪽(컨트롤·결과 카드)이 잘렸다.
        // 재생 상태 기본 높이가 ≈510pt(측정치)라 minHeight를 그 위로 잡아 평소엔 스크롤이 없고,
        // 전체 로그 펼침(+130)이나 결과 카드로 더 길어지면 maxHeight에서 내부 스크롤로 넘어간다.
        // 작은 화면(1280×800)에서도 시트가 화면 밖으로 나가지 않도록 상한을 700에 둔다.
        .frame(minHeight: 540, maxHeight: 700)
        // 내 진짜 전투력으로 싸우도록 강화 레벨을 먼저 로드(랭킹 유저). 전투는 자동으로 시작하지 않는다 —
        // 열자마자 자동전이 돌면 이긴 순간 뱃지가 지급돼, 직접 지휘를 고를 기회가 없었다.
        .task {
            await loadEnhanceLevels()
            ready = true
        }
        .sheet(isPresented: $showManual) {
            // 팀은 @State에 담아 넘기지 않고 여기서 바로 계산한다. 버튼에서 상태를 바꾼 직후 시트를 띄우면
            // 첫 표시 때 이전 값(빈 팀)이 넘어가 시작 버튼이 비활성인 빈 창만 뜰 수 있다.
            ManualBattleView(session: manualSession, team: myTeam(), opponent: opponent.team().members,
                gym: ManualGymContext(title: "\(opponent.name) · 직접 지휘", subtitle: opponent.subtitle) { state in
                    let won = state.outcome?.winner == 0
                    return AnyView(outcomeCard(won: won, coins: manualWin?.coins ?? 0, tickets: manualWin?.premiumTickets ?? 0,
                                               titles: manualWin?.newTitles ?? []))
                })
        }
        // 수동전 승리도 자동전과 같은 보상 경로(onWin — 최초 1회만 지급). 항복·무승부는 승리가 아니다.
        .onChange(of: manualSession.state?.outcome) { _, outcome in
            guard let outcome else { manualWin = nil; return }
            if outcome.winner == 0, outcome.reason == "knockout",
               let state = manualSession.state,
               state.teams[1].fighters.map(\.pet) == opponent.team().members {
                manualWin = opponent.onWin(playerTeam: state.teams[0].fighters.map(\.pet))
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            leaderSprite
            VStack(alignment: .leading, spacing: 2) {
                Text(opponent.name)
                    .font(.system(size: 13, weight: .bold))
                HStack(spacing: 6) {
                    if let region = opponent.region {
                        PixelIconView(icon: region.pixelIcon, color: .secondary)
                            .frame(width: 12, height: 12)
                    } else if let type = opponent.leagueType,
                              let icon = PetSprite.icon(named: type.iconResourceName) {
                        Image(nsImage: icon).resizable().interpolation(.none).scaledToFit()
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "snowflake").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Text(opponent.subtitle)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16)).foregroundStyle(.secondary)
            }.buttonStyle(.plain)
        }
    }

    private var leaderSprite: some View {
        let lead = opponent.lead
        let extraScale: CGFloat = (lead.kind == .kingHuman) ? 1.4 : 1.0
        return ZStack {
            if let img = PetSprite.composedImage(for: lead.kind, action: .scan, frameIndex: 0,
                                                 skin: lead.skin, headwear: lead.headwear) {
                Image(nsImage: img)
                    .resizable().interpolation(.none).scaledToFit()
                    .frame(width: 40, height: 40)
                    .scaleEffect(x: lead.kind.defaultFacingLeft ? -extraScale : extraScale, y: extraScale)
            }
        }
        .frame(width: 48, height: 48)
    }

    // MARK: - Outcome (재생 완료 시 배너 아래 노출)

    private var outcomeCard: some View {
        outcomeCard(won: didWin, coins: rewardCoins, tickets: rewardTickets, titles: rewardTitles)
    }

    @ViewBuilder
    private func outcomeCard(won: Bool, coins rewardCoins: Int, tickets rewardTickets: Int, titles: [CardTitle] = []) -> some View {
        if won {
            VStack(spacing: 4) {
                Text(opponent.winHeadline(.init(coins: rewardCoins, premiumTickets: rewardTickets)))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.green)
                if rewardCoins > 0 || rewardTickets > 0 {
                    Text("🪙 +\(rewardCoins.formatted())" + (rewardTickets > 0 ? " · 프리미엄 가챠권 +\(rewardTickets)" : ""))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.orange)
                }
                ForEach(titles, id: \.rawValue) { title in
                    Label(title.displayName, systemImage: "medal.fill")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.yellow)
                }
                Text(opponent.dialogue(stage: 3))
                    .font(.system(size: 10)).italic()
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: AppRadius.md).fill(Color.green.opacity(0.10)))
        } else {
            VStack(spacing: 4) {
                Text(opponent.loseText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)
                Text(opponent.dialogue(stage: 0))
                    .font(.system(size: 10)).italic()
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: AppRadius.md).fill(Color.red.opacity(0.08)))
        }
    }

    // MARK: - 전투 방식 선택

    private var modeChooser: some View {
        VStack(spacing: 10) {
            if let win = manualWin {
                outcomeCard(won: true, coins: win.coins, tickets: win.premiumTickets, titles: win.newTitles)
            }
            Text("어떻게 싸울까요?").font(.system(size: 12, weight: .semibold))
            HStack(spacing: 10) {
                modeButton(title: "자동 전투", detail: "결과를 바로 확정하고\n전투를 관전합니다", icon: "play.circle.fill") {
                    attempt += 1; runBattle()
                }
                modeButton(title: manualSession.state != nil ? "직접 지휘 이어하기" : "직접 지휘",
                           detail: "기술·교체·방어를\n직접 고릅니다", icon: "gamecontroller.fill") { openManual() }
            }
            if !leagueReady {
                Text("타입 리그는 도전 조건을 충족한 뒤 전투 팀에 보유 펫 5종을 편성해야 합니다.")
                    .font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            Text("어느 쪽으로 이겨도 똑같이 인정됩니다. 재도전은 횟수 제한이 없습니다.")
                .font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 176)
    }

    private func modeButton(title: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(.tint)
                Text(title).font(.system(size: 12, weight: .bold))
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: AppRadius.md).fill(Color.secondary.opacity(0.10)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!leagueReady)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            // 자동전을 한 번 돌린 뒤에만 보인다 — 그 전에는 위의 방식 선택이 같은 역할을 한다.
            if result != nil {
                Button { attempt += 1; runBattle() } label: {
                    Label("다시 도전", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .medium))
                }.buttonStyle(.bordered)
                Button { openManual() } label: {
                    Label(manualSession.state != nil ? "직접 지휘 이어하기" : "직접 지휘", systemImage: "gamecontroller.fill")
                        .font(.system(size: 11, weight: .medium))
                }.buttonStyle(.bordered).help("기술·교체·방어를 직접 골라 관장과 싸웁니다. 이기면 자동전과 똑같이 인정됩니다.")
            }
            Spacer()
            Button { dismiss() } label: {
                Text(didWin || manualWin != nil ? "완료" : "닫기").font(.system(size: 11, weight: .semibold))
            }.buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Battle

    /// 서버 강화 상태 로드 — 내 진짜 전투력으로 싸우기 위해. 랭킹 미등록(=강화 불가)이면 no-op(강화 0).
    /// 아레나 `loadEnhanceState`와 동일 경로. 실패해도 강화 0으로 진행(배틀은 계속).
    private func loadEnhanceLevels() async {
        guard RankingAPI.isConfigured, settings.rankingRegistered,
              !settings.rankingDeviceID.isEmpty,
              let hmac = Keychain.loadRankingHmacKey() else { return }
        do {
            let st = try await RankingAPI.shared.fetchEnhanceState(
                deviceId: settings.rankingDeviceID, hmacKeyBase64: hmac)
            var lv: [PetKind: Int] = [:]
            for (k, v) in st.levels { if let pk = PetKind(rawValue: k) { lv[pk] = v } }
            enhanceLevels = lv
        } catch {
            DebugLog.log("Gym battle: 강화 레벨 로드 실패 — \(error) (강화 0으로 진행)")
        }
    }

    /// 내 파티(battleTeam 재활용) — 자동전·수동전 공용.
    private func myTeam() -> [BattlePetSnapshot] {
        var kinds = Array(settings.battleTeam.filter { settings.ownedPets[$0] != nil }.prefix(5))
        if kinds.isEmpty { kinds = Array(owned.prefix(5)) }   // 미설정 폴백 — 보유 상위 펫
        // 내 진짜 전투력 — 이로치(보유 최고 해금) + 실제 강화 레벨(서버 로드) 반영.
        return kinds.map { kind in
            let ownership = settings.ownedPets[kind]
            let mastery = opponent.leagueType == nil ? 0 : min(PetOwnership.overflowStartUnits,
                PetOwnership.progressUnits(count: ownership?.count ?? 0, usageSeconds: settings.petUsageSeconds[kind] ?? 0))
            return BattlePetSnapshot(kind: kind,
                                     variant: ownership?.unlockedVariants.max() ?? 0,
                                     enhanceLevel: enhanceLevels[kind] ?? 0,
                                     progressUnits: mastery)
        }
    }

    /// 다른 관장과 하던 수동전이 남아 있으면 버린다 — 그 승리가 이 관장의 뱃지로 인정되면 안 된다.
    private var leagueReady: Bool {
        guard let type = opponent.leagueType else { return true }
        let members = myTeam().map(\.kind)
        return members.count == 5 && Set(members).count == 5
            && TypeGymLeague.canChallenge(type, tier, settings: settings)
    }

    private func openManual() {
        guard leagueReady else { return }
        if let saved = manualSession.state, saved.teams[1].fighters.map(\.pet) != opponent.team().members {
            manualSession.discard()
        } else if let saved = manualSession.state, let outcome = saved.outcome,
                  outcome.winner == 0, outcome.reason == "knockout",
                  opponent.leagueType != nil {
            // 복구된 승리도 보상 원장이 중복을 막는다. 결과 저장 직후 앱이 종료된 경우를 처리한다.
            manualWin = opponent.onWin(playerTeam: saved.teams[0].fighters.map(\.pet))
        }
        showManual = true
    }

    /// 내 파티 vs 관장 팀 → 결정론 시뮬. 승리 시 즉시 뱃지·코인 지급.
    private func runBattle() {
        guard leagueReady else { return }
        let a = myTeam()
        let bTeam = opponent.team()
        aSnaps = a
        bSnaps = bTeam.members
        let r = BattleEngine.simulate(teamA: BattleTeam(a), teamB: bTeam, seed: .random(in: 1...UInt64.max))
        if r.winner == .a {
            didWin = true
            let o = opponent.onWin(playerTeam: a)
            rewardCoins = o.coins
            rewardTickets = o.premiumTickets
            rewardTitles = o.newTitles
        } else {
            didWin = false
            rewardCoins = 0
            rewardTickets = 0
            rewardTitles = []
        }
        result = r
    }
}
