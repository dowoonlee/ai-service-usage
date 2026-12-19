import SwiftUI

/// 타입 리그의 개별 뱃지. 기존 속성 아이콘을 활용하고 단계는 테두리/문자로 구분한다.
struct TypeLeagueBadgeCell: View {
    let type: BattleType
    let tier: BadgeTier
    let cleared: Bool
    var available = false

    var body: some View {
        VStack(spacing: 3) {
            if let image = PetSprite.icon(named: type.iconResourceName) {
                Image(nsImage: image)
                    .resizable().interpolation(.none).scaledToFit()
                    .frame(width: 23, height: 23)
                    .saturation(cleared || available ? 1 : 0)
                    .opacity(cleared || available ? 1 : 0.5)
            }
            Text(tier.displayName).font(.system(size: 8, weight: .medium)).lineLimit(1)
                .foregroundStyle(cleared ? Color.primary : Color.secondary)
            Image(systemName: cleared ? "checkmark.circle.fill" : (available ? "play.circle.fill" : "lock.fill"))
                .font(.system(size: 9)).foregroundStyle(cleared ? .green : (available ? .blue : .secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: AppRadius.md))
        .overlay(RoundedRectangle(cornerRadius: AppRadius.md)
            .stroke(GymView.strokeColor(for: tier).opacity(cleared || available ? 0.95 : 0.25), lineWidth: cleared || available ? 1.5 : 0.5))
        .accessibilityLabel("\(type.displayName) \(tier.displayName), \(cleared ? "획득" : (available ? "도전 가능" : "잠김"))")
    }
}

@MainActor
struct TypeGymLeagueView: View {
    @ObservedObject var settings: Settings
    let challenge: (GymOpponent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let progress = TypeGymLeague.progress(settings)
            HStack(alignment: .firstTextBaseline) {
                Text("타입 관장 리그").font(.headline)
                Spacer()
                Text("\(progress.cleared) / \(progress.total)").font(.callout.monospacedDigit())
                if TypeGymLeague.isChampion(settings) {
                    Label("챔피언", systemImage: "crown.fill").foregroundStyle(.yellow).font(.caption)
                }
            }
            Text("기존 지역 도장 한 곳을 마스터하면 입장할 수 있습니다. 해당 배틀 타입 펫을 5·10·15·20종씩 모아 단계를 열고 5마리 팀으로 도전하세요.")
                .font(.caption).foregroundStyle(.secondary)
            if !TypeGymLeague.isLeagueOpen(settings) {
                Label("기존 지역 마스터 1곳 필요", systemImage: "lock.fill").font(.caption)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 245), spacing: 12)], spacing: 12) {
                ForEach(TypeGymLeader.all, id: \.type) { leader in
                    leaderCard(leader)
                }
            }
            Text("production 최초 클리어마다 프리미엄 뽑기권 1장, 24개 뱃지 완성 시 5,000코인과 프리미엄 뽑기권 2장을 추가 지급합니다.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func leaderCard(_ leader: TypeGymLeader) -> some View {
        let type = leader.type
        let next = TypeGymLeague.nextTier(type, settings: settings)
        let owned = TypeGymLeague.ownedSpecies(type, settings: settings)
        let completed = BadgeTier.allCases.filter { TypeGymLeague.isCleared(type, $0, settings: settings) }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let img = PetSprite.image(for: leader.kind, action: .sit, frameIndex: 0) {
                    Image(nsImage: img).resizable().interpolation(.none).scaledToFit()
                        .frame(width: 48, height: 40)
                        .scaleEffect(x: leader.kind.defaultFacingLeft ? -1 : 1, y: 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(type.displayName).font(.caption.bold()).foregroundStyle(.secondary)
                    Text(leader.name).font(.system(size: 13, weight: .bold))
                    Text(leader.title).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("\(completed)/4").font(.caption.monospacedDigit())
            }
            Text(leader.dialogue(stage: completed == 4 ? 3 : min(2, completed))).font(.caption2)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                ForEach(BadgeTier.allCases, id: \.self) { tier in
                    Button {
                        challenge(.typeLeague(type, tier))
                    } label: {
                        TypeLeagueBadgeCell(type: type, tier: tier,
                                           cleared: TypeGymLeague.isCleared(type, tier, settings: settings),
                                           available: TypeGymLeague.canChallenge(type, tier, settings: settings))
                    }
                    .buttonStyle(.plain)
                    .disabled(!TypeGymLeague.canChallenge(type, tier, settings: settings))
                    .help("\(TypeGymLeague.requiredSpecies(tier))종 보유 · 최초 \(TypeGymLeague.coinReward(tier))코인"
                          + (tier == .production ? " · 프리미엄권 1장" : ""))
                }
            }
            if let next {
                let required = TypeGymLeague.requiredSpecies(next)
                HStack {
                    Text("\(type.displayName) 수집").font(.caption2)
                    Spacer()
                    Text("\(owned) / \(required)종").font(.caption2.monospacedDigit())
                }
                LeagueProgressBar(current: owned, target: required)
                if TypeGymLeague.canChallenge(type, next, settings: settings) {
                    Button("\(next.displayName) 도전") { challenge(.typeLeague(type, next)) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                Label("정복 완료 · 뱃지를 눌러 재도전", systemImage: "checkmark.seal.fill")
                    .font(.caption2).foregroundStyle(.green)
            }
        }
        .frame(minHeight: 195, alignment: .topLeading)
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: AppRadius.md))
    }
}

@MainActor
struct TypeLeagueHonorsView: View {
    @ObservedObject var settings: Settings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let progress = TypeGymLeague.progress(settings)
            Text("타입 리그 뱃지 \(progress.cleared) / \(progress.total)").font(.headline)
            if TypeGymLeague.isChampion(settings) {
                Label("타입 리그 챔피언", systemImage: "crown.fill").foregroundStyle(.yellow)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                ForEach(TypeGymLeader.all, id: \.type) { leader in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(leader.type.displayName) · \(leader.name)").font(.caption.bold())
                        HStack(spacing: 4) {
                            ForEach(BadgeTier.allCases, id: \.self) { tier in
                                TypeLeagueBadgeCell(type: leader.type, tier: tier,
                                                    cleared: TypeGymLeague.isCleared(leader.type, tier, settings: settings),
                                                    available: TypeGymLeague.canChallenge(leader.type, tier, settings: settings))
                            }
                        }
                    }
                }
            }
            Text("도장 전술 훈장").font(.subheadline.bold())
            ForEach(TypeLeagueTactic.allCases, id: \.title) { tactic in
                let earned = settings.ownedTitles.contains(tactic.title.rawValue)
                VStack(alignment: .leading, spacing: 3) {
                    Label(tactic.title.displayName, systemImage: earned ? "checkmark.seal.fill" : "lock")
                        .font(.callout).foregroundStyle(earned ? Color.primary : Color.secondary)
                    Text(tactic.condition).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}


/// Small deterministic bar that also renders in ImageRenderer exports and previews.
struct LeagueProgressBar: View {
    let current: Int
    let target: Int

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(Color.green.opacity(0.8))
                    .frame(width: geo.size.width * min(1, max(0, Double(current) / Double(max(1, target)))))
            }
        }
        .frame(height: 5)
        .accessibilityLabel("진행도 \(current) / \(target)")
    }
}
