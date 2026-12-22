import SwiftUI
import WebKit

struct ArenaCinematicPayload: Identifiable {
    static let autoplayKey = "settings.arena.mvpAutoplay"
    let id = UUID()
    let impact: ArenaImpact
    var career: ArenaCareer?
    var result: String = "me"
    var ratingDelta: Int?
    var mode: String = "mvp"
    var milestone: ArenaMilestone?
    var recordImpact: ArenaImpact?

    mutating func attachMilestone(from response: ArenaCareerResponse, matchId: String? = nil, battleId: String? = nil) {
        let eligible = response.pets.filter { record in
            guard let milestone = record.milestone else { return false }
            return (matchId != nil && milestone.matchId == matchId) ||
                (battleId != nil && milestone.battleId?.lowercased() == battleId?.lowercased())
        }
        let priority: (ArenaCareer) -> Int = { record in
            guard let milestone = record.milestone else { return 0 }
            return (milestone.metric == "wins" ? 1000 : milestone.metric == "mvp" ? 100 : 0) + milestone.value
        }
        guard let chosen = eligible.max(by: { priority($0) < priority($1) }) else { return }
        milestone = chosen.milestone
        recordImpact = chosen.impact
    }
}

/// Uses the same offline pixel-art canvas as the reviewed HTML demo, with actual game data and sprites.
@MainActor
struct ArenaCinematicSheet: View {
    let payload: ArenaCinematicPayload
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(payload.mode == "career" ? "펫 커리어 리캡" : "아레나 하이라이트", systemImage: "film")
                    .font(.headline)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ArenaCinematicWebView(payload: payload).frame(minHeight: 470)
        }
        .frame(width: 720, height: 550)
    }
}

@MainActor
struct ArenaCinematicWebView: NSViewRepresentable {
    let payload: ArenaCinematicPayload

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedID: UUID?
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            decisionHandler(url?.scheme == "about" || url?.isFileURL == true ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.underPageBackgroundColor = NSColor(calibratedRed: 17.0/255, green: 23.0/255, blue: 37.0/255, alpha: 1)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.loadedID != payload.id else { return }
        context.coordinator.loadedID = payload.id
        do {
            view.loadHTMLString(try ArenaCinematicDocument.html(payload), baseURL: nil)
        } catch {
            view.loadHTMLString("<body style='background:#111725;color:#fff;font:16px system-ui;padding:24px'>하이라이트를 불러올 수 없습니다.</body>", baseURL: nil)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        view.navigationDelegate = nil
    }
}

@MainActor
enum ArenaCinematicDocument {
    private struct Asset: Encodable { let uri: String; let w: Int; let h: Int; let left: Bool }
    private enum DocumentError: Error { case missingTemplate, missingPet }

    static func html(_ payload: ArenaCinematicPayload) throws -> String {
        let resourceBundle: Bundle = {
            if let url = Bundle.main.url(forResource: "ClaudeUsage_ClaudeUsage", withExtension: "bundle"), let bundle = Bundle(url: url) { return bundle }
            return .module
        }()
        guard let url = resourceBundle.url(forResource: "arena-highlights", withExtension: "html") else { throw DocumentError.missingTemplate }
        guard let kind = PetKind(rawValue: payload.impact.kind) else { throw DocumentError.missingPet }
        let template = try String(contentsOf: url, encoding: .utf8)
        var assets: [String: Asset] = [:]
        var pets: [String: [String: Any]] = [:]
        guard var hero = pet(kind, variant: payload.impact.variant, key: "hero", assets: &assets) else { throw DocumentError.missingPet }
        let impact = payload.impact
        let career = payload.career
        hero["games"] = career?.games ?? 1
        hero["wins"] = career?.wins ?? (payload.result == "me" ? 1 : 0)
        hero["losses"] = career?.losses ?? (payload.result == "opp" ? 1 : 0)
        hero["draws"] = career?.draws ?? (payload.result == "draw" ? 1 : 0)
        hero["streak"] = career?.bestStreak ?? 0
        hero["mvp"] = career?.mvp ?? 1
        hero["damage"] = impact.damage; hero["kills"] = impact.kills
        hero["ultimates"] = impact.ultimates
        hero["healing"] = impact.healing; hero["guards"] = impact.guards
        hero["rating"] = payload.ratingDelta.map { $0 as Any } ?? NSNull()
        hero["resultLabel"] = payload.result == "me" ? "전투 승리" : payload.result == "opp" ? "전투 패배" : "무승부"
        hero["hasPlay"] = false
        if let play = impact.bestPlay, let defender = PetKind(rawValue: play.defenderKind),
           let foe = pet(defender, variant: play.defenderVariant, key: "foe", assets: &assets) {
            pets["foe"] = foe
            hero["hasPlay"] = true; hero["knockout"] = play.knockout
            hero["highlightDamage"] = play.damage
            hero["highlightVariant"] = play.attackerVariant
            hero["highlightHue"] = WalkingCat.hueDegrees(for: play.attackerVariant)
            hero["attackName"] = moveName(play.moveID, kind: kind)
        }
        if let partner = career?.partner, let partnerKind = PetKind(rawValue: partner.kind),
           let model = pet(partnerKind, variant: partner.variant, key: "partner", assets: &assets) {
            pets["partner"] = model
            hero["partner"] = "partner"
            hero["partnerGames"] = partner.games
            hero["partnerWins"] = partner.wins
            hero["partnerRate"] = partner.games > 0 ? Int((Double(partner.wins) / Double(partner.games) * 100).rounded()) : 0
        }
        pets["hero"] = hero
        if let impact = payload.recordImpact, let kind = PetKind(rawValue: impact.kind),
           let model = pet(kind, variant: impact.variant, key: "recordHero", assets: &assets) {
            pets["recordHero"] = model
        }
        var modes = [payload.mode]
        let milestone = payload.milestone ?? career?.milestone
        if milestone != nil && payload.mode != "record" { modes.append("record") }
        let config: [String: Any] = ["mode": payload.mode, "availableModes": modes,
                                    "milestoneTitle": milestone?.title ?? "개인 기록",
                                    "autoRecord": payload.mode == "mvp" && milestone != nil]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let assetJSON = try encoder.encode(assets)
        let petsJSON = try JSONSerialization.data(withJSONObject: pets)
        let configJSON = try JSONSerialization.data(withJSONObject: config)
        // Replace from the end of the template so a pet display name cannot inject another placeholder.
        let html = NSMutableString(string: template)
        for (token, data) in [("__ARENA_CONFIG__", configJSON), ("__ARENA_PETS__", petsJSON), ("__ARENA_ASSETS__", assetJSON)] {
            let range = html.range(of: token)
            guard range.location != NSNotFound else { throw DocumentError.missingTemplate }
            html.replaceCharacters(in: range, with: safeJSON(data))
        }
        return html as String
    }

    private static func safeJSON(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
    }

    private static func pet(_ kind: PetKind, variant: Int, key: String, assets: inout [String: Asset]) -> [String: Any]? {
        func sprite(_ action: PetController.Action) -> Asset? {
            guard let image = PetSprite.icon(named: kind.resourceName(for: action)),
                  let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return nil }
            let size = kind.cellSize(for: action)
            guard rep.pixelsWide >= size.w, rep.pixelsHigh >= size.h else { return nil }
            return Asset(uri: "data:image/png;base64," + png.base64EncodedString(), w: size.w, h: size.h, left: kind.defaultFacingLeft)
        }
        guard let idle = sprite(.sit) else { return nil }
        let run = sprite(.run) ?? idle
        let attack = Mythic.spec(for: kind)?.specials[.special1] != nil ? (sprite(.special1) ?? run) : run
        assets[key + "Idle"] = idle; assets[key + "Run"] = run; assets[key + "Attack"] = attack
        let tone: String
        switch kind.battleType {
        case .beast: tone = "#b5d99b"
        case .warrior: tone = "#ffd47c"
        case .chaos: tone = "#f48b83"
        case .arcane: tone = "#c7a0ff"
        case .machine: tone = "#76f1da"
        case .mascot: tone = "#ffbfdd"
        }
        return ["name": PetMetaStore.shared.displayName(for: kind), "type": kind.battleType.displayName,
                "rarity": (PetKind.rarityFor(kind) ?? .common).displayName, "tone": tone,
                "idle": key + "Idle", "run": key + "Run", "attack": key + "Attack",
                "variant": variant, "hue": WalkingCat.hueDegrees(for: variant)]
    }

    private static func moveName(_ id: String, kind: PetKind) -> String {
        if let name = SkillCatalog.displayName(id: id) { return name }
        for branch in ManualBranch.allCases {
            let move = ManualBattleRules.ultimate(kind.battleType, branch: branch)
            if move.id == id { return move.name }
        }
        return BattleLines.moveName(collection: kind.collection, signature: id == "signature")
    }
}

@MainActor
struct ArenaCareerView: View {
    let initialKind: PetKind?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = Settings.shared
    @State private var records: [ArenaCareer] = []
    @State private var selectedKind = ""
    @State private var presentation: ArenaCinematicPayload?
    @State private var loading = true
    @State private var message: String?

    init(initialKind: PetKind? = nil) { self.initialKind = initialKind }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("펫 전투 기록", systemImage: "film").font(.headline)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            if loading { ProgressView("랭크전 기록을 불러오는 중…").frame(maxHeight: .infinity) }
            else if let message {
                VStack(spacing: 8) {
                    Text(message).foregroundStyle(.secondary)
                    Button("다시 확인") { Task { await load() } }
                }.frame(maxHeight: .infinity)
            } else {
                HStack {
                    Picker("펫", selection: $selectedKind) {
                        if !records.contains(where: { $0.kind == selectedKind }), let kind = PetKind(rawValue: selectedKind) {
                            Text("\(PetMetaStore.shared.displayName(for: kind)) · 전적 없음").tag(selectedKind)
                        }
                        ForEach(records, id: \.kind) { record in
                            if let kind = PetKind(rawValue: record.kind) {
                                Text("\(PetMetaStore.shared.displayName(for: kind)) · \(record.games)전 \(record.wins)승").tag(record.kind)
                            }
                        }
                    }.onChange(of: selectedKind) { _, _ in select() }
                    Spacer()
                    Text("랭크전 누적 기록").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                if let presentation { ArenaCinematicWebView(payload: presentation) }
                else { Text("아직 해당 펫의 랭크전 전적이 없습니다.").foregroundStyle(.secondary).frame(maxHeight: .infinity) }
            }
        }
        .frame(width: 720, height: 570)
        .task { await load() }
    }

    private func load() async {
        loading = true; message = nil; presentation = nil
        defer { loading = false }
        guard RankingAPI.isConfigured, settings.rankingRegistered, !settings.rankingDeviceID.isEmpty,
              let key = Keychain.loadRankingHmacKey() else {
            message = "펫 전투 기록은 랭킹 참여 후 확인할 수 있습니다."; return
        }
        let owner = settings.rankingDeviceID
        do {
            let result = try await RankingAPI.shared.fetchArenaCareer(deviceId: owner, hmacKeyBase64: key)
            guard !Task.isCancelled, settings.rankingDeviceID == owner else { return }
            records = result.pets.filter { PetKind(rawValue: $0.kind) != nil }
            selectedKind = initialKind?.rawValue ?? records.first?.kind ?? ""
            if records.isEmpty && initialKind == nil { message = "첫 랭크전에 도전하면 펫의 커리어가 시작됩니다." }
            select()
        } catch { message = error.friendlyDescription }
    }

    private func select() {
        guard let record = records.first(where: { $0.kind == selectedKind }) else { presentation = nil; return }
        presentation = ArenaCinematicPayload(impact: record.impact, career: record, mode: "career", milestone: record.milestone)
    }
}
