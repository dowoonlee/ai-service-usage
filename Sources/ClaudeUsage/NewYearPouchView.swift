import SwiftUI

@MainActor
final class NewYearPouchPreview: ObservableObject {
    static let shared = NewYearPouchPreview()
    static var enabled: Bool {
        #if DEBUG
        AppEnv.isSandboxed && CommandLine.arguments.contains("--new-year-preview")
        #else
        false
        #endif
    }
    enum Scenario: String, CaseIterable, Identifiable {
        case first = "첫 사용 전", firstDay = "첫 사용", nearGuarantee = "천장 직전", redeem = "개봉 기간"
        var id: Self { self }
        var streak: Int { switch self { case .first: 0; case .firstDay: 1; case .nearGuarantee: 7; case .redeem: 0 } }
        var issued: Int { switch self { case .first: 0; case .firstDay: 1; case .nearGuarantee: 7; case .redeem: 11 } }
        var prior: Int { switch self { case .first, .firstDay: 0; case .nearGuarantee: 6; case .redeem: 8 } }
    }
    @Published private(set) var scenario = Scenario.nearGuarantee
    @Published private(set) var pulled: [NewYearPouch.Result] = []
    @Published private(set) var unread = true
    private var owned: Set<NewYearPouch.Prize> = []
    var count: Int { scenario.prior + pulled.count }
    var tickets: Int { scenario.issued - count }
    var nextGuarantee: Int? { NewYearPouch.guarantees.first { $0 > count } }
    var nextMilestone: (Int, Int)? { NewYearPouch.milestones.first { $0.0 > scenario.streak } }

    func setScenario(_ scenario: Scenario) {
        self.scenario = scenario
        pulled = []
        owned = scenario == .redeem ? [.hat] : []
        unread = tickets > 0
    }

    func markRead() { unread = false }

    func open() -> NewYearPouch.Result? {
        guard tickets > 0 else { return nil }
        var rng = SystemRandomNumberGenerator()
        let result = NewYearPouch.draw(number: count + 1, owned: owned, using: &rng)
        if result.prize.limited { owned.insert(result.prize) }
        pulled.insert(result, at: 0)
        return result
    }
}

private enum Dawn {
    static let ink = Color(red: 0.12, green: 0.14, blue: 0.24)
    static let ridge = Color(red: 0.20, green: 0.24, blue: 0.36)
    static let snow = Color(red: 0.85, green: 0.88, blue: 0.92)
    static let sun = Color(red: 1, green: 0.78, blue: 0.51)
    static let silk = Color(red: 0.77, green: 0.26, blue: 0.35)
    static let pale = Color(red: 1, green: 0.93, blue: 0.82)
}

struct NewYearPouchEntry: View {
    @ObservedObject private var preview = NewYearPouchPreview.shared
    var compact = false
    let open: () -> Void

    var body: some View {
        if NewYearPouchPreview.enabled && (preview.scenario != .redeem || preview.tickets > 0) {
            Button(action: open) {
                HStack(spacing: 9) {
                    PouchPixel().frame(width: compact ? 18 : 29, height: compact ? 20 : 32)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("신년 복주머니").font(compact ? .caption.bold() : .subheadline.bold())
                        if !compact {
                            Text(preview.scenario == .redeem ? "2월 7일까지 개봉" : "1월 연속 사용 이벤트")
                                .font(.caption2).foregroundStyle(Dawn.pale.opacity(0.76))
                        }
                    }
                    Spacer(minLength: 4)
                    if preview.unread && preview.tickets > 0 {
                        Circle().fill(.red).frame(width: 6, height: 6)
                            .accessibilityLabel("새 뽑기권")
                    }
                    Text(preview.tickets > 0 ? "뽑기권 \(preview.tickets)장" : "이벤트 보기")
                        .font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Dawn.sun)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, compact ? 9 : 13)
                .padding(.vertical, compact ? 4 : 8)
                .foregroundStyle(Dawn.pale)
                .background(Dawn.ink, in: RoundedRectangle(cornerRadius: compact ? 6 : 9))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct NewYearPouchView: View {
    @ObservedObject private var preview = NewYearPouchPreview.shared
    @ObservedObject private var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveal: NewYearPouch.Result?
    @State private var pending: NewYearPouch.Result?
    @State private var step = 0
    @State private var animation: Task<Void, Never>?
    @State private var showsPrizes = false
    @State private var showsHistory = false

    var body: some View {
        ScrollView { page }
            .onAppear { preview.markRead() }
            .onDisappear { finishReveal() }
    }

    /// Kept outside ScrollView so ImageRenderer can capture the actual SwiftUI layout.
    var page: some View {
        VStack(alignment: .leading, spacing: 14) {
            stage
            controls
            if showsPrizes { prizeList }
            if showsHistory { history }
        }
        .padding(16)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
    }

    private var stage: some View {
        ZStack(alignment: .topLeading) {
            DawnLandscape()
            HStack(alignment: .bottom, spacing: 0) {
                Spacer(minLength: 0)
                if let sprite = PetSprite.image(for: settings.trainerCard.avatar.kind,
                                                action: step == 1 ? .walk : .sit,
                                                frameIndex: step == 1 ? 1 : 0) {
                    Image(nsImage: sprite).resizable().interpolation(.none).scaledToFit()
                        .frame(width: 92, height: 92)
                        .hueRotation(.degrees(WalkingCat.hueDegrees(for: settings.trainerCard.avatar.variant)))
                        .offset(x: step == 1 ? 16 : 0)
                }
                ZStack {
                    if let reveal {
                        resultSign(reveal)
                            .transition(reduceMotion ? .identity : .scale(scale: 0.80).combined(with: .opacity))
                    } else {
                        PouchPixel().frame(width: 97, height: 100)
                            .rotationEffect(.degrees(step == 1 ? -9 : step == 2 ? 9 : 0), anchor: .bottom)
                            .offset(y: step > 0 ? -10 : 0)
                    }
                }
                .frame(width: 170, height: 120, alignment: .bottom)
            }
            .padding(.trailing, 32).padding(.bottom, 21)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            VStack(alignment: .leading, spacing: 6) {
                Text("신년 복주머니").font(.system(size: 31, weight: .heavy, design: .rounded))
                Text("1월 1–31일 연속 사용 · 2월 7일까지 개봉")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Dawn.pale.opacity(0.88))
                Text("미리보기 · 실제 재화는 지급되지 않습니다")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Dawn.ink.opacity(0.76), in: RoundedRectangle(cornerRadius: 4))
            }
            .foregroundStyle(Dawn.pale)
            .padding(19)
        }
        .frame(height: 263)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .contain)
    }

    private func resultSign(_ result: NewYearPouch.Result) -> some View {
        let special = result.guaranteed || result.prize.limited
        return VStack(spacing: 7) {
            Image(systemName: result.prize.symbol).font(.system(size: 31, weight: .semibold))
            Text(result.prize.title).font(.caption.bold()).multilineTextAlignment(.center)
            if special { Text(result.guaranteed ? "천장 확정" : "신년 한정").font(.caption2.bold()) }
            if let flavorText = result.prize.flavorText {
                Text(flavorText)
                    .font(.caption2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Dawn.pale.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(width: 156)
        .foregroundStyle(special ? Dawn.sun : Dawn.pale)
        .background(Dawn.ink.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(special ? Dawn.sun : Dawn.snow.opacity(0.45)) }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 16) {
                metric("현재 연속", preview.scenario == .redeem ? "집계 종료" : "\(preview.scenario.streak)일")
                metric("다음 지급", nextPayment)
                metric("한정 확정", preview.nextGuarantee.map { "\($0 - preview.count)회 남음" } ?? "완료")
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: 8) {
                Button { draw() } label: {
                    Label("복주머니 열기 (\(preview.tickets)장)", systemImage: "gift.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Dawn.silk)
                .disabled(preview.tickets == 0 || pending != nil)
                if pending != nil { Button("결과 바로 보기") { finishReveal() } }
                Spacer(minLength: 0)
                Button("구성품·확률") { showsPrizes.toggle() }
                Button("개봉 내역") { showsHistory.toggle() }
            }
            Picker("미리보기 상태", selection: Binding(get: { preview.scenario }, set: { value in
                finishReveal()
                reveal = nil
                preview.setScenario(value)
            })) {
                ForEach(NewYearPouchPreview.Scenario.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
        }
    }

    private var nextPayment: String {
        guard preview.scenario != .redeem else { return "1월 지급 종료" }
        if preview.scenario == .first { return "첫 사용 시 1장" }
        return preview.nextMilestone.map { "\($0.0)일차에 +\($0.1)장" } ?? "완주"
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.bold()).monospacedDigit()
        }
    }

    private var prizeList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("복주머니 구성품").font(.headline)
            Text("7·14·21번째 개봉에서 미보유 한정 보상 확정. 한정 3종을 모두 보유한 경우 강화용 VP 1,200으로 대체합니다.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(NewYearPouch.Prize.allCases.filter { $0.weight > 0 }) { prize in
                HStack {
                    Label(prize.title, systemImage: prize.symbol)
                    if prize.limited { Text("한정").font(.caption2).foregroundStyle(.secondary) }
                    Spacer()
                    Text((Double(prize.weight) / 1000).formatted(.percent.precision(.fractionLength(0...1))))
                        .monospacedDigit()
                }.font(.callout)
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("이번 미리보기 개봉 내역").font(.headline)
            if preview.pulled.isEmpty { Text("아직 연 복주머니가 없습니다.").font(.caption).foregroundStyle(.secondary) }
            ForEach(preview.pulled) { result in
                Text("\(result.id)회 · \(result.prize.title)\(result.guaranteed ? " · 천장 확정" : "")").font(.callout)
            }
        }
    }

    private func draw() {
        guard pending == nil, let result = preview.open() else { return }
        reveal = nil
        pending = result
        guard !reduceMotion else { finishReveal(); return }
        animation = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.21)) { step = 1 }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.23)) { step = 2 }
            try? await Task.sleep(for: .milliseconds(270))
            guard !Task.isCancelled else { return }
            finishReveal()
        }
    }

    private func finishReveal() {
        animation?.cancel()
        animation = nil
        guard let pending else { return }
        var transaction = Transaction(animation: reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.17))
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) {
            self.reveal = pending
            self.pending = nil
            step = 0
        }
    }
}

/// Drawn on a coarse grid so the scene and the existing pet sprites share a visual language.
private struct DawnLandscape: View {
    var body: some View {
        Canvas { context, size in
            let columns = max(1, Int(size.width / 4))
            let rows = max(1, Int(size.height / 4))
            let dx = size.width / CGFloat(columns)
            let dy = size.height / CGFloat(rows)
            func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ color: Color) {
                context.fill(Path(CGRect(x: CGFloat(x) * dx, y: CGFloat(y) * dy,
                                         width: CGFloat(width) * dx, height: CGFloat(height) * dy)), with: .color(color))
            }
            rect(0, 0, columns, rows, Dawn.ink)
            rect(0, rows / 3, columns, rows * 2 / 3, Color(red: 0.27, green: 0.25, blue: 0.38))
            rect(0, rows / 2, columns, rows / 2, Color(red: 0.47, green: 0.33, blue: 0.39))
            for i in 0..<30 {
                let x = (i * 37 + 7) % columns
                let y = (i * 11 + 3) % max(1, rows / 2)
                rect(x, y, 1, 1, Dawn.pale.opacity(i.isMultiple(of: 5) ? 0.85 : 0.27))
            }
            let sunX = columns * 71 / 100
            for (y, w) in [8, 14, 18, 20, 22, 22, 20, 18, 14, 8].enumerated() {
                rect(sunX - w / 2, rows / 3 + y, w, 1, Dawn.sun)
            }
            for x in 0..<columns {
                let back = rows * 59 / 100 + Int(3 * sin(Double(x) / 13) + 2 * sin(Double(x) / 7))
                let front = rows * 74 / 100 + Int(2 * sin(Double(x) / 18))
                rect(x, back, 1, rows - back, Dawn.ridge)
                rect(x, front, 1, rows - front, Dawn.snow)
                if x.isMultiple(of: 9) { rect(x, front + 4, 2, 1, Dawn.ridge.opacity(0.16)) }
            }
            for (x, h) in [(5, 12), (11, 9), (19, 15), (columns - 12, 14), (columns - 6, 10)] {
                let y = rows * 77 / 100 - h
                for j in 0..<h {
                    let width = 1 + 2 * (j / 3)
                    rect(x - width / 2, y + j, width, 1, Dawn.ink)
                    if j % 4 == 2 { rect(x - width / 2, y + j, max(1, width / 3), 1, Dawn.snow) }
                }
                rect(x, y + h, 1, 2, Dawn.ridge)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PouchPixel: View {
    private let pattern = [
        "......WW......",
        ".....WYYW.....",
        "....W.YY.W....",
        ".....WYYW.....",
        "...WWYYYYWW...",
        "....ORRRO.....",
        "...ORRRRRO....",
        "..ORRSRRRRO...",
        ".ORRSRRRRRRO..",
        ".ORRRYYRRRRO..",
        ".ORRYYYYRRRO..",
        ".ORRRYYRRRRO..",
        "..ORRRRRRRO...",
        "...OOOOOOO...."
    ]
    var body: some View {
        Canvas { context, size in
            let u = min(size.width, size.height) / 14
            let x0 = (size.width - 14 * u) / 2
            let y0 = (size.height - 14 * u) / 2
            let colors: [Character: Color] = [
                "W": Dawn.pale, "Y": Dawn.sun, "O": Dawn.ink,
                "R": Dawn.silk, "S": Color(red: 0.94, green: 0.49, blue: 0.49)
            ]
            for (y, row) in pattern.enumerated() {
                for (x, cell) in row.enumerated() {
                    guard let color = colors[cell] else { continue }
                    context.fill(Path(CGRect(x: x0 + CGFloat(x) * u, y: y0 + CGFloat(y) * u,
                                             width: u, height: u)), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
