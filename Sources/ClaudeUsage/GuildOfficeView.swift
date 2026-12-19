import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 길드 사무실 씬 — 멤버 대표 펫들이 자기 스팟 주변을 오가는 공유 공간 (docs/plans/guild.md §5-1/5-2).
///
/// 렌더 순서는 전부 zIndex로 결정 (painter's algorithm): 배경(-3000) → 벽 장식(-2800) →
/// 벽 데코(-2500) → front 가구(baseline-1000, 펫이 항상 앞) → avoid 가구·펫(baseline y 그대로,
/// 아래쪽이 위를 가림) → behind 가구(baseline+1000, 펫을 가림) → 재배치 모드 가구(+3000,
/// 펫 위로 — 펫이 드래그를 가로채지 못하게 히트테스트도 차단) → 꾸미기 마커(5000).
///
/// 멤버 배치: 자동 랜덤 — `OfficeLayout.autoAssignments` 결정적 해시로 클라이언트에서 배정
/// (수동 자리 선택은 사용자 피드백으로 폐기. 서버 office_slot은 더 이상 읽지 않는다).
/// 재배치 모드(멤버 누구나 — 길드장 전용이던 것을 열었다. 동시 편집은 서버 revision 충돌로 막는다):
/// 가구를 **마우스 드래그**로 자유 이동 — 놓으면 가장 가까운 레인에 스냅
/// 후 서버 저장 (레포트 탭 악세서리 드래그와 동일한 감각. 스왑 클릭 방식은 사용자 피드백으로 폐기).
/// 내 펫은 **WASD**로 직접 움직이고 **F**로 대사+액션을 한다 (`OfficeKeyCapture` → `OfficeSimulation`).
/// 상점(OfficeShopSheet): 가구(바닥/벽)·장식·테마를 카테고리 탭으로 통합 구매 —
/// 꾸미기 모드는 사용자 피드백으로 폐기, 장식은 빈 슬롯 자동 선택 + 미리보기로 단순화.
struct GuildOfficeView: View {
    let info: RankingAPI.GuildInfoResponse
    @Binding var rearrangeMode: Bool
    /// 테마 미리보기 (상점 테마 탭이 구동, 구매 확인 전) — nil이면 서버 값.
    @Binding var previewFloorTheme: Int?
    @Binding var previewWallTheme: Int?
    /// 가구·보관함·프리셋을 한 번에 저장한다. 실패 시 throw로 작업 사본을 원복한다.
    let onSaveStudio: (OfficeStudioSave) async throws -> Void
    /// 로고 드래그 종료 시 — 씬 논리 좌표의 로고 중심.
    let onSetLogoPos: (Int, Int) -> Void
    /// 데코 구매 (slot, item) — 호출 측이 코인 검증·서버 반영.
    let onPlaceDecor: (Int, OfficeLayout.DecorItem) -> Void
    let onRemoveDecor: (Int) -> Void
    /// 테마 미리보기 구매 확정 — 호출 측이 코인 검증·서버 반영 + 미리보기 해제.
    let onApplyTheme: () -> Void
    /// 방문객 — 남의 사무실에 놀러온 내 대표 펫 (`GuildVisitView`). nil이면 멤버만 그린다.
    var guest: OfficeSimulation.Guest? = nil
    var onMoveDecor: ((RankingAPI.GuildFurnitureItem, CGPoint) async throws -> RankingAPI.GuildDecorPosition)? = nil

    @StateObject private var sim = OfficeSimulation()
    @State private var popoverPetID: String?
    /// 드래그 중 작업 사본 — nil이면 서버 값 사용. 드롭 후 서버 값이 따라오면 자동 해제.
    @State private var draftPlacements: [OfficeLayout.FurniturePlacement]?
    /// 편집 도중 새로고침돼도 저장 기준은 편집을 시작했을 때의 원문으로 유지한다.
    @State private var draftExpectedLayout: String?
    @State private var draftExpectedRevision: Int?
    @State private var draftBaseStudio: OfficeStudioState?
    @State private var draftStudio: OfficeStudioState?
    @State private var history = OfficeStudioHistory()
    @State private var studioTab = OfficeStudioPanel.Tab.placed
    @State private var lastSavedRevision: Int?
    @State private var photoMode = false
    @State private var photoBubbles = false
    @State private var photoMessage: String?
    /// 현재 드래그 중인 가구 인스턴스 uid (하이라이트용).
    @State private var draggingUid: Int?
    @State private var draftDecor: [RankingAPI.GuildFurnitureItem]?
    @State private var decorDragOrigin: RankingAPI.GuildFurnitureItem?
    /// 로고 드래그 작업 사본 — nil이면 서버 값. 드롭 후 서버 값이 따라오면 해제된다.
    @State private var draftLogoPos: CGPoint?
    @State private var draggingLogo = false
    /// 데코 구매 확인 전 미리보기 — 씬에는 보이지만 아직 결제 안 됨 (구매/취소로 해소).
    @State private var previewDecor: (slot: Int, kind: String)?
    /// 가구 구매 popover 열림 — 컨트롤 행의 "가구 구매" 버튼이 재배치 진입과 함께 열 수
    /// 있도록 바인딩으로 노출 (진입점 발견성 피드백).
    @Binding var purchaseSheetOpen: Bool
    /// 가구 구매 확인 전 미리보기 인스턴스 — 반투명 렌더, 구매 확정 시 직렬화에 합류.
    @State private var pendingPurchase: OfficeLayout.FurniturePlacement?
    /// 액자 문구 편집 popover가 열린 인스턴스 uid (재배치 모드에서 액자 클릭).
    @State private var editingTextUid: Int?
    private enum FurnitureAlert {
        case delete(OfficeStudioState.Item)
        case overwritePreset(OfficeStudioState.Preset)
        case deletePreset(OfficeStudioState.Preset)
        case failure(String)
        var title: String {
            switch self {
            case .delete: return "가구를 삭제하시겠습니까?"
            case .overwritePreset: return "프리셋을 덮어쓰시겠습니까?"
            case .deletePreset: return "프리셋을 삭제하시겠습니까?"
            case .failure: return "꾸미기 안내"
            }
        }
    }
    @State private var furnitureAlert: FurnitureAlert?
    @State private var savingFurniture = false
    @State private var purchaseUnavailableReason: String?

    private var scene: CGSize { OfficeLayout.sceneSize }
    private var serverStudio: OfficeStudioState {
        info.guild.officeStudio ?? OfficeStudioState(legacyLayout: info.guild.officeFurniture)
    }
    private var studio: OfficeStudioState { draftStudio ?? serverStudio }
    private var serverPlacements: [OfficeLayout.FurniturePlacement] { studio.placements }
    private var canEdit: Bool { rearrangeMode && !photoMode }
    /// 시뮬레이션·직렬화에 쓰는 유효 배치 — 드래그 중이면 작업 사본.
    private var placements: [OfficeLayout.FurniturePlacement] {
        draftPlacements ?? serverPlacements
    }
    /// 렌더용 배치 — 구매 미리보기 인스턴스 포함 (결제 전이라 시뮬레이션에는 미반영).
    private var renderPlacements: [OfficeLayout.FurniturePlacement] {
        pendingPurchase.map { placements + [$0] } ?? placements
    }
    private var placedDecor: [RankingAPI.GuildFurnitureItem] { draftDecor ?? info.furniture }
    /// 렌더용 데코 — 미리보기 중이면 해당 슬롯을 미리보기 아이템으로 치환.
    /// 시뮬레이션(충돌)은 실제 배치(placedDecor) 기준 유지 — 결제 전 동선 변경 방지.
    private var effectiveDecor: [RankingAPI.GuildFurnitureItem] {
        guard let pv = previewDecor else { return placedDecor }
        return placedDecor.filter { $0.slotId != pv.slot }
            + [RankingAPI.GuildFurnitureItem(slotId: pv.slot, itemKind: pv.kind, donorNickname: nil)]
    }
    /// 자동 배치 — 기여자·VP 우선 12명을 결정적 해시로 포지션에 배정. isMe 등 클라이언트마다
    /// 다른 값은 정렬에 쓰지 않는다 (모두가 같은 씬을 봐야 하므로).
    private var assignments: [String: Int] {
        let ordered = info.members.sorted {
            if $0.isTopContributor != $1.isTopContributor { return $0.isTopContributor }
            if $0.monthlyVP != $1.monthlyVP { return $0.monthlyVP > $1.monthlyVP }
            return $0.nickname < $1.nickname
        }.map(\.nickname)
        return OfficeLayout.autoAssignments(memberIds: ordered, seed: info.guild.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(photoMode ? "사무실 사진" : "길드 사무실", systemImage: photoMode ? "camera" : "building.2")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                Spacer()
                if sim.hasControllablePet && !photoMode {
                    Label("WASD 이동 · F 액션", systemImage: "keyboard")
                        .foregroundStyle(.secondary)
                        .help("W/A/S/D 키로 내 펫을 직접 움직이고, F 키로 대사와 액션을 합니다. 창이 활성화된 상태에서 동작하고, 손을 떼면 잠시 후 알아서 돌아다닙니다.")
                }
                if photoMode {
                    Toggle("말풍선", isOn: $photoBubbles).toggleStyle(.checkbox)
                    Button("PNG 저장", action: savePhoto)
                    Button("돌아가기") { photoMode = false }
                } else {
                    Button { photoMode = true; purchaseSheetOpen = false; clearShopPreviews() } label: {
                        Label("사진", systemImage: "camera")
                    }
                }
            }
            .font(.system(size: 10)).controlSize(.small).disabled(savingFurniture)
            officeScene
            if let message = photoMessage, photoMode {
                Text(message).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if canEdit {
                Text("가구와 장식을 드래그해 이동하세요.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                OfficeStudioPanel(state: studio, canUndo: !history.undo.isEmpty, canRedo: !history.redo.isEmpty,
                                  tab: $studioTab, onAction: studioAction)
                    .disabled(savingFurniture)
            }
        }
    }

    private var officeScene: some View {
        GeometryReader { geo in
            let scale = geo.size.width / scene.width
            officeCanvas(scale: scale, editing: canEdit, showBubbles: !photoMode || photoBubbles)
            .frame(width: geo.size.width, height: scene.height * scale)
            .coordinateSpace(name: "officeScene")   // 가구 드래그 좌표 기준
        }
        .aspectRatio(scene.width / scene.height, contentMode: .fit)
        // WASD — 이 뷰가 붙은 창이 key일 때만 가로챈다 (텍스트 입력 중에는 통과).
        .background(OfficeKeyCapture(
            onKey: { key, pressed in sim.setControlKey(key, pressed: pressed) },
            onEmote: { sim.triggerEmote() },
            onReleaseAll: { sim.releaseAllControlKeys() }))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md)
                .strokeBorder(canEdit ? Color.orange.opacity(0.6) : Color.gray.opacity(0.25),
                              lineWidth: canEdit ? 1.5 : 1)
        )
        // 사무실 상점 (가구·장식·테마 통합) — 항목 선택 = 씬 미리보기, 구매 확정 시 결제.
        // 앵커는 재배치 모드에서만 버튼으로 보이고, 그 외에는 투명 앵커 (컨트롤 행 버튼이 연다).
        .overlay(alignment: .topTrailing) {
            Group {
                if canEdit {
                    Button {
                        purchaseSheetOpen = true
                    } label: {
                        Label("상점", systemImage: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(Color(NSColor.windowBackgroundColor).opacity(0.9)))
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 1, height: 1)
                }
            }
            .popover(isPresented: Binding(
                get: { purchaseSheetOpen },
                set: { open in
                    purchaseSheetOpen = open
                    if !open { clearShopPreviews() }   // 확인 없이 닫으면 미리보기 전부 원복
                }
            ), arrowEdge: .bottom) {
                OfficeShopSheet(
                    placedDecor: placedDecor,
                    furnitureCount: placements.count,
                    inventoryCount: studio.items.count,
                    furnitureUnavailableReason: purchaseUnavailableReason,
                    canBuyFurniture: pendingPurchase != nil && !savingFurniture,
                    currentFloorTheme: info.guild.floorTheme,
                    currentWallTheme: info.guild.wallTheme,
                    previewFloorTheme: $previewFloorTheme,
                    previewWallTheme: $previewWallTheme,
                    onPreviewFurniture: { kind in setPendingPurchase(kind) },
                    onBuyFurniture: { kind in commitPurchase(kind) },
                    onBuyStoredFurniture: buyIntoStorage,
                    onPreviewDecor: { selection in previewDecor = selection },
                    onBuyDecor: { slot, item in
                        previewDecor = nil
                        onPlaceDecor(slot, item)
                    },
                    onRemoveDecor: { slot in onRemoveDecor(slot) },
                    onApplyTheme: {
                        purchaseSheetOpen = false
                        onApplyTheme()
                    }
                )
            }
            .padding(6)
        }
        .disabled(savingFurniture)
        .overlay(alignment: .bottomLeading) {
            if savingFurniture {
                Text("가구 저장 중…")
                    .font(.system(size: 10)).padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .alert(furnitureAlert?.title ?? "", isPresented: Binding(
            get: { furnitureAlert != nil },
            set: { if !$0 { furnitureAlert = nil } }
        ), presenting: furnitureAlert) { alert in
            switch alert {
            case .delete(let item):
                Button("영구 삭제", role: .destructive) { commitDelete(item.id) }
                Button("취소", role: .cancel) { furnitureAlert = nil }
            case .overwritePreset(let preset):
                Button("덮어쓰기") { commitPresetOverwrite(preset) }
                Button("취소", role: .cancel) { furnitureAlert = nil }
            case .deletePreset(let preset):
                Button("삭제", role: .destructive) {
                    furnitureAlert = nil
                    var updated = studio
                    updated.presets.removeAll { $0.id == preset.id }
                    saveStudio(updated, operation: .presets, historyAction: .none)
                }
                Button("취소", role: .cancel) { furnitureAlert = nil }
            case .failure:
                Button("확인") { furnitureAlert = nil }
            }
        } message: { alert in
            switch alert {
            case .delete(let item):
                Text("\(OfficeLayout.furnitureKind(id: item.kind)?.name ?? "가구") 1개를 영구 삭제합니다. 코인은 환불되지 않습니다. 다시 쓰려면 삭제 대신 보관을 선택하세요.")
            case .overwritePreset(let preset): Text("‘\(preset.name)’에 현재 가구 위치를 저장합니다.")
            case .deletePreset(let preset): Text("‘\(preset.name)’만 삭제합니다. 보유 가구와 현재 배치는 유지됩니다.")
            case .failure(let message): Text(message)
            }
        }
        .onAppear { reconfigureSim() }
        .onDisappear { sim.stop() }
        .onChange(of: membersKey) { _ in reconfigureSim() }
        .onChange(of: rearrangeMode) { on in
            draftPlacements = nil
            draftExpectedLayout = nil
            draftExpectedRevision = nil
            draftBaseStudio = nil
            draggingUid = nil
            draftDecor = nil
            decorDragOrigin = nil
            pendingPurchase = nil
            editingTextUid = nil
            // 진입 시에는 유지 — 컨트롤 행 "가구 구매" 버튼이 재배치 진입과 동시에 연다.
            if !on { purchaseSheetOpen = false }
        }
        .onChange(of: info.guild.officeRevision ?? 0) { revision in
            if case .failure = furnitureAlert {} else { furnitureAlert = nil }
            editingTextUid = nil
            if !savingFurniture && revision != lastSavedRevision { history.clear() }
            if draggingUid == nil && !savingFurniture {
                draftPlacements = nil
                draftExpectedLayout = nil
                draftExpectedRevision = nil
                draftBaseStudio = nil
                if let pending = pendingPurchase { setPendingPurchase(OfficeLayout.furnitureKind(id: pending.kind)) }
            }
        }
    }

    private func officeCanvas(scale: CGFloat, editing: Bool, showBubbles: Bool, pets: [OfficeSimulation.PetState]? = nil) -> some View {
        ZStack(alignment: .topLeading) {
            background(scale: scale).zIndex(-3000)
            guildLogoPlaque(scale: scale, editing: editing).zIndex(editing ? 3600 : -2900)
            furnitureLayer(scale: scale, editing: editing)
            decorLayer(scale: scale, editing: editing && onMoveDecor != nil)
            petLayer(scale: scale, showBubbles: showBubbles, pets: pets).allowsHitTesting(!editing && !photoMode)
        }
        .frame(width: scene.width * scale, height: scene.height * scale)
        .clipped()
    }

    @MainActor
    func photoPNG(pets: [OfficeSimulation.PetState]? = nil) -> Data? {
        let renderer = ImageRenderer(content: officeCanvas(scale: 4, editing: false,
            showBubbles: photoBubbles, pets: pets ?? sim.pets))
        renderer.scale = 1
        guard let cgImage = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }

    @MainActor
    private func savePhoto() {
        guard let data = photoPNG() else {
            furnitureAlert = .failure("사진을 만들지 못했습니다. 잠시 후 다시 시도해 주세요.")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "길드-사무실.png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                photoMessage = "사진을 저장했습니다. (1120 × 600 PNG)"
            } catch { furnitureAlert = .failure("사진을 저장하지 못했습니다: \(error.localizedDescription)") }
        }
    }

    /// 상점 닫힘 시 미결제 미리보기 전부 원복 (가구·장식·테마).
    private func clearShopPreviews() {
        pendingPurchase = nil
        previewDecor = nil
        previewFloorTheme = nil
        previewWallTheme = nil
    }

    private func reconfigureSim() {
        sim.configure(members: info.members, assignments: assignments, placements: placements,
                      decor: placedDecor.map(\.placement),
                      guest: guest)
    }

    // MARK: - 가구 구매 (미리보기 → 확정)

    /// 카탈로그 선택 → 빈 지점에 미리보기 인스턴스 생성 (nil = 미리보기 해제).
    private func setPendingPurchase(_ kind: OfficeLayout.FurnitureKind?) {
        pendingPurchase = nil
        purchaseUnavailableReason = nil
        guard let kind else { return }
        guard studio.items.count < OfficeStudioState.inventoryLimit else {
            purchaseUnavailableReason = OfficeStudioState.StudioError.inventoryFull.localizedDescription
            return
        }
        guard placements.count < OfficeLayout.furnitureMaxInstances else {
            purchaseUnavailableReason = "가구는 최대 \(OfficeLayout.furnitureMaxInstances)개까지 배치할 수 있습니다. 기존 가구를 삭제해 주세요."
            return
        }
        guard let pos = freePlacementPosition(for: kind) else {
            purchaseUnavailableReason = "배치할 공간이 없습니다. 기존 가구를 이동하거나 삭제해 주세요."
            return
        }
        let uid = studio.items.count
        pendingPurchase = OfficeLayout.FurniturePlacement(
            uid: uid, kind: kind.id, x: pos.x, lane: pos.lane, text: nil,
            wallY: pos.wallY)
    }

    /// 구매 확정 — 미리보기 인스턴스를 배치에 합류시켜 즉시 렌더하고, 결제·서버 반영은
    /// 호출 측(onBuyFurniture)에 위임. 구매 후 드래그로 원하는 위치로 옮기면 된다.
    private func commitPurchase(_ kind: OfficeLayout.FurnitureKind) {
        guard let pending = pendingPurchase, pending.kind == kind.id else { return }
        var updated = studio
        do {
            try updated.purchase(pending)
            pendingPurchase = nil
            purchaseSheetOpen = false
            saveStudio(updated, operation: .purchase, purchase: kind.id, historyAction: .clear)
        } catch { furnitureAlert = .failure(error.localizedDescription) }
    }

    private func buyIntoStorage(_ kind: OfficeLayout.FurnitureKind) {
        var updated = studio
        let p = OfficeLayout.FurniturePlacement(uid: updated.items.count, kind: kind.id, x: 140,
            lane: kind.mount == .wall ? 3 : 2, text: nil,
            wallY: kind.mount == .wall ? OfficeLayout.wallFurnitureBaselineY : nil)
        do {
            try updated.purchase(p, stored: true)
            pendingPurchase = nil
            purchaseSheetOpen = false
            saveStudio(updated, operation: .purchase, purchase: kind.id, historyAction: .clear)
            studioTab = .storage
        } catch { furnitureAlert = .failure(error.localizedDescription) }
    }

    private func freePlacementPosition(for kind: OfficeLayout.FurnitureKind) -> OfficeLayout.FurniturePlacement? {
        OfficeLayout.freePlacement(kind: kind.id, uid: studio.items.count, others: placements)
    }

    /// 액자 문구 저장 — 드래그와 같은 즉시 저장 경로 (draft 갱신 + set_furniture).
    private func applyFrameText(_ id: String, text: String) {
        var working = draftPlacements ?? serverPlacements
        guard let itemIndex = studio.items.firstIndex(where: { $0.id == id }),
              let idx = working.firstIndex(where: { $0.uid == itemIndex }) else { return }
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(OfficeLayout.furnitureTextMax))
        working[idx].text = trimmed.isEmpty ? nil : trimmed
        saveFurniture(working)
    }

    private func saveFurniture(_ placements: [OfficeLayout.FurniturePlacement]) {
        var updated = draftBaseStudio ?? studio
        updated.move(placements)
        saveStudio(updated, operation: .arrange)
    }

    private enum HistoryAction { case record, undo, redo, none, clear }
    private func saveStudio(_ updated: OfficeStudioState, operation: OfficeStudioState.Operation,
                            purchase: Int? = nil, historyAction: HistoryAction = .record) {
        guard !savingFurniture else { return }
        let before = (draftBaseStudio ?? serverStudio).items
        let revision = draftExpectedRevision ?? info.guild.officeRevision ?? 0
        let request = OfficeStudioSave(state: updated, expectedRevision: revision,
            expectedLayout: draftExpectedLayout ?? info.guild.officeFurniture ?? "",
            operation: operation, purchaseKind: purchase)
        savingFurniture = true
        draftStudio = updated
        draftPlacements = nil
        Task { @MainActor in
            defer {
                draftStudio = nil
                draftPlacements = nil
                draftExpectedLayout = nil
                draftExpectedRevision = nil
                draftBaseStudio = nil
                savingFurniture = false
            }
            do {
                try await onSaveStudio(request)
                lastSavedRevision = revision + 1
                switch historyAction {
                case .record: if before != updated.items { history.record(before) }
                case .undo: history.didUndo(current: before)
                case .redo: history.didRedo(current: before)
                case .clear: history.clear()
                case .none: break
                }
            } catch {
                history.clear()
                furnitureAlert = .failure(error.localizedDescription)
            }
        }
    }

    private func studioAction(_ action: OfficeStudioPanel.Action) {
        guard canEdit, !savingFurniture else { return }
        var updated = studio
        do {
            switch action {
            case .store(let id): try updated.store(id)
            case .restore(let id): try updated.restore(id)
            case .delete(let id):
                if let item = updated.items.first(where: { $0.id == id }) { furnitureAlert = .delete(item) }
                return
            case .savePreset(let name):
                try updated.savePreset(name: name)
                saveStudio(updated, operation: .presets, historyAction: .none)
                return
            case .overwritePreset(let id):
                if let preset = updated.presets.first(where: { $0.id == id }) { furnitureAlert = .overwritePreset(preset) }
                return
            case .deletePreset(let id):
                if let preset = updated.presets.first(where: { $0.id == id }) { furnitureAlert = .deletePreset(preset) }
                return
            case .applyPreset(let id): try updated.applyPreset(id)
            case .undo:
                guard let items = history.undo.last else { return }
                updated.items = items
                saveStudio(updated, operation: .arrange, historyAction: .undo)
                return
            case .redo:
                guard let items = history.redo.last else { return }
                updated.items = items
                saveStudio(updated, operation: .arrange, historyAction: .redo)
                return
            }
            saveStudio(updated, operation: .arrange)
        } catch { furnitureAlert = .failure(error.localizedDescription) }
    }

    private func commitDelete(_ id: String) {
        furnitureAlert = nil
        var updated = studio
        do {
            try updated.delete(id)
            saveStudio(updated, operation: .delete, historyAction: .clear)
        } catch { furnitureAlert = .failure(error.localizedDescription) }
    }

    private func commitPresetOverwrite(_ preset: OfficeStudioState.Preset) {
        furnitureAlert = nil
        var updated = studio
        do {
            try updated.savePreset(name: preset.name, replacing: preset.id)
            saveStudio(updated, operation: .presets, historyAction: .none)
        } catch { furnitureAlert = .failure(error.localizedDescription) }
    }

    /// 멤버·자동 배치·가구 배치·데코 변경 감지 키 — 순서 무관.
    private var membersKey: String {
        let assigned = assignments
        return info.members.map {
            "\($0.nickname):\(assigned[$0.nickname] ?? -1):\($0.isTopContributor):\($0.monthlyVP > 0)"
        }
            .sorted().joined(separator: ",")
            + "|furniture:" + OfficeLayout.serializePlacements(placements)
            + "|decor:" + placedDecor.map { $0.placement.signature }.sorted().joined(separator: ",")
            + "|guest:" + (guest.map { "\($0.name):\($0.kind.rawValue):\($0.variant)" } ?? "")
    }

    // MARK: - 길드 로고 간판

    /// 벽에 걸린 길드 로고. 재배치 모드에서는 **가구와 똑같이 드래그로 이동**한다.
    /// 고정 위치였을 땐 창문·액자와 겹쳐 배치가 어색했다.
    ///
    /// 좌표는 씬 논리 좌표(280×150)의 **중심** 기준이고 벽 밴드 안으로 클램프한다.
    /// 가구(x=중심 / y=baseline)와 규칙이 다른 이유는 벽에 걸린 판이라 중심이 다루기 쉬워서다.
    private func guildLogoPlaque(scale: CGFloat, editing: Bool) -> some View {
        let size = Self.logoSceneSize
        let pos = draftLogoPos ?? Self.logoPosition(info.guild)
        let dragging = draggingLogo
        return GuildLogoBanner(logo: info.guild.logo, guildID: info.guild.id,
                               width: size.width * scale)
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.sm)
                    .strokeBorder(Color.black.opacity(0.45), lineWidth: max(1, 1.5 * scale))
            )
            .overlay {
                if editing {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(style: StrokeStyle(lineWidth: dragging ? 2 : 1, dash: [3]))
                        .foregroundStyle(dragging ? Color.orange : Color.accentColor)
                }
            }
            .shadow(color: .black.opacity(0.35), radius: 2 * scale, y: 1.5 * scale)
            .modifier(LogoDragModifier(enabled: editing, scale: scale,
                                       onChanged: { p in
                                           draggingLogo = true
                                           draftLogoPos = Self.clampLogo(p)
                                       },
                                       onEnded: {
                                           draggingLogo = false
                                           if let p = draftLogoPos {
                                               onSetLogoPos(Int(p.x.rounded()), Int(p.y.rounded()))
                                           }
                                       }))
            .position(x: pos.x * scale, y: pos.y * scale)
            .help(editing ? "드래그해서 로고 위치를 옮기세요" : "길드 로고")
    }

    /// 로고의 씬 논리 크기. 벽 밴드(높이 60)에 여유를 두고 들어가는 값.
    static let logoSceneSize = CGSize(width: 52, height: 52 * CGFloat(GuildLogo.pixelHeight)
                                                        / CGFloat(GuildLogo.pixelWidth))

    /// 서버 좌표 → 씬 좌표. 값이 없으면 벽 좌측 기본 자리.
    static func logoPosition(_ guild: RankingAPI.GuildInfo) -> CGPoint {
        if let x = guild.logoX, let y = guild.logoY {
            return clampLogo(CGPoint(x: CGFloat(x), y: CGFloat(y)))
        }
        return clampLogo(CGPoint(x: 46, y: 26))
    }

    /// 벽 밴드 안으로 가둔다 — 로고가 화면 밖이나 바닥으로 내려가지 않게.
    static func clampLogo(_ p: CGPoint) -> CGPoint {
        let half = CGSize(width: logoSceneSize.width / 2, height: logoSceneSize.height / 2)
        let minX = half.width + 2, maxX = OfficeLayout.sceneSize.width - half.width - 2
        let minY = half.height + 2, maxY = OfficeLayout.wallBottom - half.height
        return CGPoint(x: min(max(p.x, minX), max(minX, maxX)),
                       y: min(max(p.y, minY), max(minY, maxY)))
    }

    // MARK: - 배경 (floorTheme + wall 틴트 — P2b 인테리어 테마)

    @ViewBuilder
    private func background(scale: CGFloat) -> some View {
        let floorTheme = previewFloorTheme ?? info.guild.floorTheme
        let wallTheme = previewWallTheme ?? info.guild.wallTheme
        if let bg = OfficeLayout.backgroundImage(floorTheme: floorTheme) {
            Image(nsImage: bg)
                .interpolation(.none)
                .resizable()
                .frame(width: scene.width * scale, height: scene.height * scale)
        } else {
            // 리소스 로드 실패 fallback — 단색 벽/바닥.
            VStack(spacing: 0) {
                Color(red: 0.85, green: 0.83, blue: 0.78)
                    .frame(height: OfficeLayout.wallBottom * scale)
                Color(red: 0.65, green: 0.63, blue: 0.60)
            }
        }
        // 벽지 틴트 — 벽 밴드 위 반투명 오버레이 (0 = 기본, 오버레이 없음).
        if wallTheme > 0, wallTheme < OfficeLayout.wallTints.count {
            OfficeLayout.wallTints[wallTheme]
                .opacity(0.18)
                .frame(width: scene.width * scale, height: OfficeLayout.wallBottom * scale)
                .allowsHitTesting(false)
        }
    }

    // MARK: - 데코 (배치된 기부 아이템 — 항상 표시, 호버 시 기부자 명판)

    @ViewBuilder
    private func decorLayer(scale: CGFloat, editing: Bool) -> some View {
        ForEach(effectiveDecor, id: \.slotId) { placed in
            if let item = OfficeLayout.decorItem(kind: placed.itemKind) {
                let isPreview = previewDecor?.slot == placed.slotId
                let position = placed.placement.resolvedPosition
                let movable = editing && !isPreview
                Group {
                    if item.animationFrames.isEmpty {
                        decorArt(item.imageName)
                    } else {
                        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                            decorArt(item.imageName(at: ctx.date))
                        }
                    }
                }
                    .frame(width: item.size.width * scale, height: item.size.height * scale)
                    .contentShape(Rectangle())
                    .overlay {
                        if movable {
                            Rectangle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3]))
                                .foregroundStyle(decorDragOrigin?.slotId == placed.slotId ? Color.orange : Color.accentColor)
                        }
                    }
                    // .position 이전에 붙여 장식의 실제 크기만 드래그 히트 영역으로 쓴다.
                    .gesture(decorDrag(placed, scale: scale), including: movable ? .all : .none)
                    .position(x: position.x * scale, y: (position.y - item.size.height / 2) * scale)
                    .opacity(isPreview ? 0.75 : 1)
                    .help(placed.donorNickname.map { "\(item.name) — \($0) 기부" } ?? item.name)
                    .zIndex(movable ? 4000 + Double(position.y) + (decorDragOrigin?.slotId == placed.slotId ? 500 : 0)
                        : decorZ(position: position, item: item))
            }
        }
    }

    @ViewBuilder
    private func decorArt(_ name: String) -> some View {
        if let image = OfficeLayout.officeImage(name) {
            Image(nsImage: image).interpolation(.none).resizable()
        }
    }

    private func decorDrag(_ placed: RankingAPI.GuildFurnitureItem, scale: CGFloat) -> some Gesture {
        DragGesture(coordinateSpace: .named("officeScene"))
            .onChanged { value in
                guard !savingFurniture, onMoveDecor != nil else { return }
                if decorDragOrigin == nil { decorDragOrigin = placed }
                guard let origin = decorDragOrigin, origin.slotId == placed.slotId else { return }
                let start = origin.placement.resolvedPosition
                let next = OfficeLayout.clampDecorPosition(kind: placed.itemKind,
                    position: CGPoint(x: start.x + value.translation.width / scale,
                                      y: start.y + value.translation.height / scale))
                let candidate = OfficeLayout.DecorPlacement(slotId: placed.slotId, kind: placed.itemKind, position: next)
                guard !OfficeLayout.decorPlacementCollides(candidate, furniture: placements, decor: placedDecor.map(\.placement)) else { return }
                var draft = placedDecor
                guard let i = draft.firstIndex(where: { $0.slotId == placed.slotId }) else { return }
                draft[i].x = Int(next.x); draft[i].y = Int(next.y)
                draftDecor = draft
            }
            .onEnded { _ in
                guard let origin = decorDragOrigin else { return }
                decorDragOrigin = nil
                guard let moved = draftDecor?.first(where: { $0.slotId == origin.slotId }),
                      moved.placement.resolvedPosition != origin.placement.resolvedPosition,
                      let save = onMoveDecor else { draftDecor = nil; return }
                savingFurniture = true
                Task { @MainActor in
                    defer { draftDecor = nil; savingFurniture = false }
                    do { _ = try await save(origin, moved.placement.resolvedPosition) }
                    catch { furnitureAlert = .failure(error.localizedDescription) }
                }
            }
    }

    /// 데코 zIndex — 벽은 배경 바로 위, 바닥은 통행 특성별 (furnitureZ와 동일 규칙).
    private func decorZ(position: CGPoint, item: OfficeLayout.DecorItem) -> Double {
        guard item.category == .floor else { return -2500 }
        let baseline = Double(position.y)
        switch item.passing {
        case .front: return baseline - 1000
        case .avoid, .through: return baseline
        case .behind: return baseline + 1000
        }
    }

    // MARK: - 가구

    @ViewBuilder
    private func furnitureLayer(scale: CGFloat, editing: Bool) -> some View {
        // 벽 장식 — 붙박이 (재배치 무관).
        ForEach(Array(OfficeLayout.wallDecor.enumerated()), id: \.offset) { _, decor in
            itemView(imageName: decor.imageName, drawKind: decor.drawKind, size: decor.size,
                     anchorX: decor.anchorX, baselineY: decor.baselineY, scale: scale)
                .zIndex(-2800)
        }
        // 가구 인스턴스 — 자유 배치 좌표 (+ 구매 미리보기). 앞뒤 관계는 전부 zIndex가 결정.
        ForEach(renderPlacements) { placement in
            furnitureView(placement, scale: scale, editing: editing)
                .zIndex(furnitureZ(placement, editing: editing))
        }
        // 데스크의 모니터 — 데스크 바로 위 z. 가장 가까운 자리 점유자가 working이면 ON 애니.
        ForEach(renderPlacements.filter {
            OfficeLayout.furnitureKind(id: $0.kind)?.hasPC == true
        }) { placement in
            pcView(for: placement, scale: scale)
                .zIndex(furnitureZ(placement, editing: editing) + 0.01)
        }
    }

    /// 가구 zIndex — 통행 특성이 앞뒤 통과 연출을 만든다: front는 펫(y=76..146)보다 항상
    /// 아래, avoid/through는 baseline y로 펫과 상호 가림, behind는 항상 위. 벽 가구는 배경
    /// 바로 위, 상판에 올려진 소품은 표면 가구(+PC)보다 살짝 위. 재배치 모드에서는 전부
    /// 펫 위(+3000)로 올려 드래그가 펫에 가로막히지 않게 한다 (드래그 중인 건 최상단).
    private func furnitureZ(_ placement: OfficeLayout.FurniturePlacement, editing: Bool) -> Double {
        let onWall = placement.lane == OfficeLayout.wallLane
        let baseline = onWall ? Double(OfficeLayout.wallFurnitureBaselineY)
            : Double(OfficeLayout.lanes[min(max(placement.lane, 0), 2)])
        if editing {
            return 3000 + baseline + (draggingUid == placement.uid ? 500 : 0)
        }
        if onWall { return -2500 }
        guard let kind = OfficeLayout.furnitureKind(id: placement.kind) else { return baseline }
        if OfficeLayout.mountedSurface(of: placement, in: renderPlacements) != nil {
            return baseline + 0.02   // 상판 위 소품 — 표면(baseline)·PC(+0.01)보다 위
        }
        switch kind.passing {
        case .front: return baseline - 1000
        case .avoid, .through: return baseline
        case .behind: return baseline + 1000
        }
    }

    /// 가구 1점 — 재배치 모드(길드장)에서는 드래그로 이동(벽 가구는 벽 밴드 안), 놓으면
    /// 스냅 후 서버 저장. 액자는 클릭으로 문구 편집. 구매 미리보기 인스턴스는 반투명 +
    /// 조작 불가 (구매 확정 후 이동).
    /// 제스처/하이라이트는 반드시 .position 앞에 (히트 영역 전체 확장 버그 방지 — spotMarker 참조).
    @ViewBuilder
    private func furnitureView(_ placement: OfficeLayout.FurniturePlacement, scale: CGFloat, editing: Bool) -> some View {
        if let kind = OfficeLayout.furnitureKind(id: placement.kind) {
            let isDragging = draggingUid == placement.uid
            let isPending = pendingPurchase?.uid == placement.uid
            let body = Group {
                if kind.supportsText {
                    TextFrameView(text: placement.text ?? "")
                } else if let name = kind.imageName, let img = OfficeLayout.officeImage(name) {
                    Image(nsImage: img).interpolation(.none).resizable()
                } else if let draw = kind.drawKind {
                    CodeDrawnFurniture(kind: draw)
                }
            }
            .frame(width: kind.size.width * scale, height: kind.size.height * scale)
            .opacity(isPending ? 0.75 : 1)   // 구매 확인 전 미리보기
            .overlay {
                if editing && !isPending {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(style: StrokeStyle(lineWidth: isDragging ? 2 : 1, dash: [3]))
                        .foregroundStyle(isDragging ? Color.orange : Color.accentColor)
                }
            }
            let baseline = OfficeLayout.baselineY(for: placement, in: renderPlacements)
            let itemID = studio.items.indices.contains(placement.uid) ? studio.items[placement.uid].id : "pending"
            let positionX = placement.x * scale
            // artBottomInset — 아트 하단 투명 여백만큼 내려 가시 하단을 baseline에 정렬 ("떠 보임" 방지).
            let positionY = (baseline - kind.size.height / 2 + kind.artBottomInset) * scale
            if editing && !isPending {
                // 탭(문구 편집)은 액자에만 — 다른 가구에 TapGesture가 붙어 드래그 인식을
                // 방해하지 않도록 조건부로 분기한다.
                if kind.supportsText {
                    body
                        .contentShape(Rectangle())
                        .onTapGesture { editingTextUid = placement.uid }
                        .popover(isPresented: Binding(
                            get: { editingTextUid == placement.uid },
                            set: { if !$0 { editingTextUid = nil } }
                        ), arrowEdge: .bottom) {
                            FrameTextEditor(initial: placement.text ?? "") { newText in
                                editingTextUid = nil
                                applyFrameText(itemID, text: newText)
                            }
                        }
                        .gesture(furnitureDrag(placement, scale: scale))
                        .contextMenu {
                            Button("보관함으로 이동") { studioAction(.store(studio.items[placement.uid].id)) }
                            Button("영구 삭제…", role: .destructive) { studioAction(.delete(studio.items[placement.uid].id)) }
                        }
                        .position(x: positionX, y: positionY)
                } else {
                    body
                        .contentShape(Rectangle())
                        .gesture(furnitureDrag(placement, scale: scale))
                        .contextMenu {
                            Button("보관함으로 이동") { studioAction(.store(studio.items[placement.uid].id)) }
                            Button("영구 삭제…", role: .destructive) { studioAction(.delete(studio.items[placement.uid].id)) }
                        }
                        .position(x: positionX, y: positionY)
                }
            } else {
                body.position(x: positionX, y: positionY)
            }
        }
    }

    /// 드래그 제스처 — 이동 중 작업 사본 갱신(펫 충돌 범위도 실시간 추종), 종료 시 서버 저장.
    /// 다른 가구와 겹치는 위치는 반영하지 않는다(장애물에 걸려 멈추는 감각) — 단 탁상 소품은
    /// 데스크류 위로 올라간다 (placementCollides의 canStack×isSurface 예외).
    private func furnitureDrag(_ placement: OfficeLayout.FurniturePlacement,
                               scale: CGFloat) -> some Gesture {
        DragGesture(coordinateSpace: .named("officeScene"))
            .onChanged { value in
                guard !savingFurniture else { return }
                if draftExpectedLayout == nil {
                    draftExpectedLayout = info.guild.officeFurniture ?? ""
                    draftExpectedRevision = info.guild.officeRevision ?? 0
                    draftBaseStudio = studio
                }
                draggingUid = placement.uid
                var working = draftPlacements ?? serverPlacements
                guard let idx = working.firstIndex(where: { $0.uid == placement.uid }) else { return }
                // 벽 가구는 x·y 자유, 바닥 가구는 x 자유 + 레인 스냅 (dragY = 커서 논리 y).
                let snapped = OfficeLayout.clampPlacement(kind: placement.kind,
                                                          x: value.location.x / scale,
                                                          dragY: value.location.y / scale)
                guard !OfficeLayout.placementCollides(uid: placement.uid, kind: placement.kind,
                                                      x: snapped.x, lane: snapped.lane,
                                                      wallY: snapped.wallY, others: working) else { return }
                var candidate = working[idx]
                candidate.x = snapped.x
                candidate.lane = snapped.lane
                candidate.wallY = snapped.wallY
                guard !placedDecor.contains(where: {
                    OfficeLayout.decorPlacementCollides($0.placement, furniture: [candidate], decor: [])
                }) else { return }
                working[idx] = candidate
                draftPlacements = working
            }
            .onEnded { _ in
                draggingUid = nil
                if let working = draftPlacements {
                    saveFurniture(working)
                } else {
                    draftExpectedLayout = nil
                    draftExpectedRevision = nil
                    draftBaseStudio = nil
                }
            }
    }

    @ViewBuilder
    private func itemView(imageName: String?, drawKind: OfficeLayout.DrawKind?, size: CGSize,
                          anchorX: CGFloat, baselineY: CGFloat, scale: CGFloat) -> some View {
        let w = size.width * scale
        let h = size.height * scale
        Group {
            if let imageName, let img = OfficeLayout.officeImage(imageName) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
            } else if let drawKind {
                CodeDrawnFurniture(kind: drawKind)
            }
        }
        .frame(width: w, height: h)
        .position(x: anchorX * scale, y: (baselineY - size.height / 2) * scale)
    }

    /// 데스크 위 모니터 — 데스크가 어느 자리(스팟) 근처에 있으면 그 자리 점유자의 working
    /// 여부로 ON/OFF. 가구가 자유 이동하므로 "같은 레인 + 24px 이내" 근접 기준.
    @ViewBuilder
    private func pcView(for placement: OfficeLayout.FurniturePlacement, scale: CGFloat) -> some View {
        let lane = min(max(placement.lane, 0), 2)
        let nearSpot = OfficeLayout.spots
            .filter { $0.lane == lane && abs($0.anchorX - placement.x) < 24 }
            .min { abs($0.anchorX - placement.x) < abs($1.anchorX - placement.x) }
        let assigned = assignments
        let working = nearSpot.map { spot in
            info.members.contains {
                assigned[$0.nickname] == spot.id && $0.isTopContributor && $0.monthlyVP > 0
            }
        } ?? false
        let baseline = OfficeLayout.pcBaselineY(deskBaselineY: OfficeLayout.lanes[lane])
        let size = OfficeLayout.pcSize
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let name: String = {
                guard working else { return "PC_FRONT_OFF" }
                let idx = Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 3 + 1
                return "PC_FRONT_ON_\(idx)"
            }()
            if let img = OfficeLayout.officeImage(name) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: size.width * scale, height: size.height * scale)
                    .position(x: placement.x * scale,
                              y: (baseline - size.height / 2) * scale)
            }
        }
        // 장식 전용 — 데스크보다 위에 그려지므로(z+0.01) 히트테스트를 차단하지 않으면
        // "데스크+PC"를 PC 부분으로 잡았을 때 드래그가 삼켜진다 (재배치 불가 피드백의 원인).
        .allowsHitTesting(false)
    }

    // MARK: - 펫

    @ViewBuilder
    private func petLayer(scale: CGFloat, showBubbles: Bool, pets: [OfficeSimulation.PetState]? = nil) -> some View {
        // zIndex = 발 y — 아래(앞)의 펫이 뒤를 가리고, avoid 가구(baseline z)와도
        // 자연스럽게 상호 가림 (가구 뒤를 스치면 가구가 발을 가린다).
        ForEach(pets ?? sim.pets) { pet in
            OfficePetView(
                pet: pet,
                scale: scale,
                showBubbles: showBubbles,
                showPopover: Binding(
                    get: { popoverPetID == pet.id },
                    set: { if !$0 { popoverPetID = nil } }
                ),
                onTap: { popoverPetID = pet.id },
                member: info.members.first { $0.nickname == pet.id },
                guildFlag: GuildLogo.flagImage(for: info.guild.logo, guildID: info.guild.id)
            )
            .zIndex(Double(pet.y))
        }
    }
}

// MARK: - 펫 1마리 렌더

@MainActor
private struct OfficePetView: View {
    /// 창이 안 보이면 프레임 루프를 멈춘다 (WindowVisibility.swift).
    @Environment(\.windowIsVisible) private var windowIsVisible
    let pet: OfficeSimulation.PetState
    let scale: CGFloat
    var showBubbles = true
    @Binding var showPopover: Bool
    let onTap: () -> Void
    let member: RankingAPI.GuildMember?
    /// 이 사무실 길드의 깃발. 여기 있는 펫은 전원 그 길드 소속이라 깃발 이펙트를 장착한
    /// 멤버에게 그대로 걸어줄 수 있다 (남의 길드 로고를 모르는 다른 화면과 다른 점).
    let guildFlag: NSImage?

    var body: some View {
        // 펫 바닥선을 가구보다 4논리px 앞(아래)에 — 책상 "위"에 올라간 것처럼 보이는 겹침 방지.
        // y는 시뮬레이션 상태 — 커피 방문(레인 간 이동) 중에는 자기 레인을 벗어난다.
        let laneY = pet.y + 4
        let isMythicPet = Mythic.isMythic(pet.kind)
        let height = OfficeLayout.petHeight * (isMythicPet ? 1.5 : 1.0) * scale
        let centerX = pet.x * scale
        let centerY = (laneY * scale) - height / 2

        TimelineView(.animation(minimumInterval: 1.0 / 8, paused: !windowIsVisible)) { ctx in
            // 액션은 FSM이 결정 (walk/sit/scan/special) — 프레임 없는 액션은 sit으로 폴백.
            let preferred = PetSprite.frames(for: pet.kind, action: pet.displayAction)
            let frames = preferred.isEmpty ? PetSprite.frames(for: pet.kind, action: .sit) : preferred
            let frameIdx = frames.isEmpty ? 0 : Int(ctx.date.timeIntervalSinceReferenceDate * 8) % frames.count
            ZStack {
                // Mythic 오라 + 구매 이펙트 backdrop — 스프라이트 뒤.
                PetEffectOverlay(
                    effects: pet.equippedEffects,
                    placement: .backdrop,
                    center: CGPoint(x: centerX, y: centerY),
                    footY: laneY * scale,
                    petHeight: height,
                    facingRight: pet.facingRight,
                    isMoving: pet.isWalking,
                    mythicBase: isMythicPet,
                    mythicAuraStyle: Mythic.spec(for: pet.kind)?.aura ?? .crimsonGold,
                    guildFlag: guildFlag
                )
                if !frames.isEmpty {
                    // hopOffset — F 액션의 제자리 점프 (시뮬레이션이 틱마다 갱신, 평소 0).
                    petSprite(frames[frameIdx], height: height)
                        .position(x: centerX, y: centerY - pet.hopOffset * scale)
                }
                PetEffectOverlay(
                    effects: pet.equippedEffects,
                    placement: .particles,
                    center: CGPoint(x: centerX, y: centerY),
                    footY: laneY * scale,
                    petHeight: height,
                    facingRight: pet.facingRight,
                    isMoving: pet.isWalking
                )
                if showBubbles, let bubble = pet.bubble {
                    bubbleView(bubble)
                        .position(x: centerX, y: centerY - height / 2 - 9)
                }
                // 히트 영역 — 펫 몸통 크기의 투명 rect에만 툴팁/탭/popover를 건다.
                // TimelineView 전체에 걸면 씬 전체가 마지막 펫의 탭 타깃이 되는 버그
                // (spotMarker의 .position 순서 버그와 동일 계열).
                Color.clear
                    .frame(width: max(20, height), height: height)
                    .contentShape(Rectangle())
                    .help(pet.isGuest ? "\(pet.displayName) · 방문객 (나)"
                          : "\(pet.id) · 이번 달 \(pet.monthlyVP) VP · \(pet.spot.name)")
                    .onTapGesture { onTap() }
                    .popover(isPresented: $showPopover, arrowEdge: .top) { popoverContent }
                    .position(x: centerX, y: centerY)
            }
        }
    }

    private func petSprite(_ frame: NSImage, height: CGFloat) -> some View {
        let isRainbow = pet.variant == PetOwnership.prestigeVariant
        // 스프라이트 원본 방향 보정 — 오른쪽 보기 = 원본이 왼쪽 보기인 팩만 flip.
        let xScale: CGFloat = (pet.facingRight != pet.kind.defaultFacingLeft) ? 1 : -1
        return Image(nsImage: frame)
            .interpolation(.none)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(height: height)
            .hueRotation(.degrees(isRainbow ? 0 : WalkingCat.hueDegrees(for: pet.variant)))
            .colorMultiply(isRainbow
                ? WalkingCat.prestigeTint(at: Date().timeIntervalSinceReferenceDate) : .white)
            .saturation(pet.variant > 0 ? 1.15 : 1.0)
            .scaleEffect(x: xScale, y: 1)
    }

    private func bubbleView(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color(NSColor.windowBackgroundColor).opacity(0.92)))
            .overlay(Capsule().stroke(Color.gray.opacity(0.3), lineWidth: 0.5))
            .fixedSize()
    }

    @ViewBuilder
    private var popoverContent: some View {
        if let member, let profile = member.profileJson {
            TrainerCardView(
                card: profile.card,
                trainerID: profile.trainerID,
                trainerName: member.nickname,
                stats: profile.stats,
                badges: profile.badgeRowsForRender(),
                collections: profile.collectionRowsForRender(),
                    leagueTypes: profile.leagueTypesForRender,
                showWatermark: false,
                guildFlag: guildFlag,
                width: 460,
                medals: nil,
                animatedAvatar: true,
                equippedEffects: Set((profile.equippedEffects ?? []).compactMap { EffectKind(rawValue: $0) }),
                guildName: profile.guildName
            )
            .padding(8)
        } else {
            VStack(spacing: 4) {
                Text(pet.displayName).font(.system(size: 13, weight: .semibold))
                Text(pet.isGuest ? "방문객 (나)" : "\(pet.monthlyVP) VP")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }
}

// MARK: - 사무실 상점 시트 (가구·장식·테마 통합 — 꾸미기 모드 폐기 후 단일 진입점)

/// 카테고리 탭: 바닥 가구 / 벽 설치 / 장식 / 테마(길드장). 어느 탭이든 항목 클릭 =
/// 씬 미리보기, 확인 바의 "구매"를 눌러야 결제. 닫기/취소는 미리보기 원복.
/// 가구·테마는 길드장 전용(서버 권한과 쌍), 장식은 멤버 누구나 기부 가능.
@MainActor
private struct OfficeShopSheet: View {
    enum Tab: Hashable { case floorFurniture, wallFurniture, decor, theme }

    let placedDecor: [RankingAPI.GuildFurnitureItem]
    let furnitureCount: Int
    let inventoryCount: Int
    let furnitureUnavailableReason: String?
    let canBuyFurniture: Bool
    let currentFloorTheme: Int
    let currentWallTheme: Int
    @Binding var previewFloorTheme: Int?
    @Binding var previewWallTheme: Int?
    let onPreviewFurniture: (OfficeLayout.FurnitureKind?) -> Void
    let onBuyFurniture: (OfficeLayout.FurnitureKind) -> Void
    let onBuyStoredFurniture: (OfficeLayout.FurnitureKind) -> Void
    let onPreviewDecor: ((slot: Int, kind: String)?) -> Void
    let onBuyDecor: (Int, OfficeLayout.DecorItem) -> Void
    let onRemoveDecor: (Int) -> Void
    let onApplyTheme: () -> Void

    @ObservedObject var settings = Settings.shared
    @State private var tab: Tab
    @State private var pendingFurniture: OfficeLayout.FurnitureKind?
    @State private var pendingDecor: (slot: Int, item: OfficeLayout.DecorItem)?

    init(placedDecor: [RankingAPI.GuildFurnitureItem],
         furnitureCount: Int, inventoryCount: Int, furnitureUnavailableReason: String?, canBuyFurniture: Bool,
         currentFloorTheme: Int, currentWallTheme: Int,
         previewFloorTheme: Binding<Int?>, previewWallTheme: Binding<Int?>,
         onPreviewFurniture: @escaping (OfficeLayout.FurnitureKind?) -> Void,
         onBuyFurniture: @escaping (OfficeLayout.FurnitureKind) -> Void,
         onBuyStoredFurniture: @escaping (OfficeLayout.FurnitureKind) -> Void,
         onPreviewDecor: @escaping ((slot: Int, kind: String)?) -> Void,
         onBuyDecor: @escaping (Int, OfficeLayout.DecorItem) -> Void,
         onRemoveDecor: @escaping (Int) -> Void,
         onApplyTheme: @escaping () -> Void) {
        self.placedDecor = placedDecor
        self.furnitureCount = furnitureCount
        self.inventoryCount = inventoryCount
        self.furnitureUnavailableReason = furnitureUnavailableReason
        self.canBuyFurniture = canBuyFurniture
        self.currentFloorTheme = currentFloorTheme
        self.currentWallTheme = currentWallTheme
        _previewFloorTheme = previewFloorTheme
        _previewWallTheme = previewWallTheme
        self.onPreviewFurniture = onPreviewFurniture
        self.onBuyFurniture = onBuyFurniture
        self.onBuyStoredFurniture = onBuyStoredFurniture
        self.onPreviewDecor = onPreviewDecor
        self.onBuyDecor = onBuyDecor
        self.onRemoveDecor = onRemoveDecor
        self.onApplyTheme = onApplyTheme
        // 가구·장식·테마 모두 멤버 누구나 구매 가능 (길드장 전용이던 가구/테마를 열었다).
        _tab = State(initialValue: .floorFurniture)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("사무실 상점").font(.system(size: 12, weight: .semibold))
                Spacer()
                CoinIcon(size: 12)
                Text("\(settings.coins)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppColors.gold)
            }
            Picker("", selection: $tab) {
                Text("바닥 가구").tag(Tab.floorFurniture)
                Text("벽 설치").tag(Tab.wallFurniture)
                Text("장식").tag(Tab.decor)
                Text("테마").tag(Tab.theme)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .onChange(of: tab) { _ in clearPending() }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    switch tab {
                    case .floorFurniture: furnitureRows(mount: .floor)
                    case .wallFurniture: furnitureRows(mount: .wall)
                    case .decor: decorTab
                    case .theme: themeTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            pendingBar
            footer
        }
        .padding(12)
        // 높이 고정 — 항목 선택으로 확인 바가 생길 때 popover 창이 커지면, 늘어난 영역(= 구매 버튼)의
        // 클릭이 창을 통과해 뒤의 앱으로 넘어가는 일이 있었다. 창 크기는 열릴 때 한 번만 정해지게 한다.
        .frame(width: 260, height: 450)
    }

    /// 구매 확인 바 — 목록(ScrollView) 밖 하단 고정. 나타나도 목록만 줄고 창 크기는 그대로.
    @ViewBuilder
    private var pendingBar: some View {
        switch tab {
        case .floorFurniture, .wallFurniture:
            if let pending = pendingFurniture {
                confirmBar(price: pending.price, available: canBuyFurniture) {
                    pendingFurniture = nil
                    onPreviewFurniture(nil)
                } buy: {
                    onBuyFurniture(pending)
                }
                Button("보관함으로 구매 (\(pending.price) 코인)") { onBuyStoredFurniture(pending) }
                    .font(.system(size: 10)).controlSize(.small)
                    .disabled(settings.coins < pending.price || inventoryCount >= OfficeStudioState.inventoryLimit)
            }
        case .decor:
            if let pending = pendingDecor {
                confirmBar(price: pending.item.price) {
                    pendingDecor = nil
                    onPreviewDecor(nil)
                } buy: {
                    let slot = pending.slot
                    let item = pending.item
                    pendingDecor = nil
                    onBuyDecor(slot, item)
                }
            }
        case .theme:
            let purchaseCount = (previewFloorTheme != nil ? 1 : 0) + (previewWallTheme != nil ? 1 : 0)
            if purchaseCount > 0 {
                confirmBar(price: OfficeLayout.themePrice * purchaseCount) {
                    previewFloorTheme = nil
                    previewWallTheme = nil
                } buy: {
                    onApplyTheme()
                }
            }
        }
    }

    /// 탭 전환 시 미결제 선택 원복 — 씬 미리보기도 함께 해제.
    private func clearPending() {
        if pendingFurniture != nil {
            pendingFurniture = nil
            onPreviewFurniture(nil)
        }
        if pendingDecor != nil {
            pendingDecor = nil
            onPreviewDecor(nil)
        }
    }

    // MARK: 가구 탭 (바닥/벽 — 길드장)

    @ViewBuilder
    private func furnitureRows(mount: OfficeLayout.FurnitureMount) -> some View {
        Text("배치된 가구 \(furnitureCount)/\(OfficeLayout.furnitureMaxInstances)개 · 기본 가구 포함")
            .font(.system(size: 10)).foregroundStyle(.secondary)
        if let reason = furnitureUnavailableReason {
            Text(reason).font(.system(size: 10)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(OfficeLayout.furnitureCatalog.filter { $0.mount == mount }) { kind in
            let affordable = settings.coins >= kind.price
            let selected = pendingFurniture?.id == kind.id
            let buyable = affordable && canBuyFurniture
            shopRow(selected: selected, dimmed: !affordable && !selected) {
                // 첫 클릭 = 미리보기, 선택된 행을 다시 클릭 = 구매 (행 전체가 구매 버튼).
                if selected {
                    if buyable { onBuyFurniture(kind) }
                    return
                }
                pendingFurniture = kind
                onPreviewFurniture(kind)
            } content: {
                catalogIcon(kind)
                Text(kind.name).font(.system(size: 11))
                if kind.supportsText {
                    badge("문구", color: .blue)
                }
                Spacer()
                if selected {
                    buyTag(kind.price, enabled: buyable)
                } else {
                    priceTag(kind.price, affordable: affordable)
                }
            }
        }
    }

    // MARK: 장식 탭 (멤버 누구나 — 기부 모델, 빈 슬롯 자동 선택)

    @ViewBuilder
    private var decorTab: some View {
        ForEach(OfficeLayout.decorCatalog.filter { settings.shopVisible($0, owned: false) }) { item in
            let freeSlot = firstFreeSlot(category: item.category)
            let affordable = settings.coins >= item.price
            let selected = pendingDecor?.item.kind == item.kind
            shopRow(selected: selected,
                    dimmed: (freeSlot == nil || !affordable) && !selected) {
                // 선택된 행을 다시 클릭 = 구매 (가구 탭과 동일).
                if selected, let pending = pendingDecor {
                    guard affordable else { return }
                    pendingDecor = nil
                    onBuyDecor(pending.slot, pending.item)
                    return
                }
                guard let slot = freeSlot else { return }
                pendingDecor = (slot: slot, item: item)
                onPreviewDecor((slot: slot, kind: item.kind))
            } content: {
                if let img = OfficeLayout.officeImage(item.imageName) {
                    Image(nsImage: img)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20, height: 20)
                }
                Text(item.name).font(.system(size: 11))
                badge(item.category == .wall ? "벽" : "바닥",
                      color: item.category == .wall ? .pink : .orange)
                Spacer()
                if selected {
                    buyTag(item.price, enabled: affordable)
                } else if freeSlot == nil {
                    Text("자리 없음").font(.system(size: 9)).foregroundStyle(.secondary)
                } else {
                    priceTag(item.price, affordable: affordable)
                }
            }
        }
        // 배치된 장식 관리 — 제거는 기부자 본인 또는 길드장.
        if !placedDecor.isEmpty {
            Divider()
            Text("배치된 장식").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(placedDecor, id: \.slotId) { placed in
                if let item = OfficeLayout.decorItem(kind: placed.itemKind) {
                    HStack(spacing: 6) {
                        Text(item.name).font(.system(size: 10))
                        if let donor = placed.donorNickname {
                            Text("· \(donor) 기부").font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        // 제거도 멤버 누구나 — 서버(guild-office remove_decor)와 동일 기준.
                        Button("제거", role: .destructive) { onRemoveDecor(placed.slotId) }
                            .font(.system(size: 9)).controlSize(.mini)
                    }
                }
            }
        }
    }

    /// 카테고리(벽/바닥)에서 비어 있는 첫 데코 슬롯 — 없으면 nil (행 비활성).
    private func firstFreeSlot(category: OfficeLayout.DecorCategory) -> Int? {
        let occupied = Set(placedDecor.map(\.slotId))
        return OfficeLayout.decorSlots
            .first { $0.category == category && !occupied.contains($0.id) }?.id
    }

    // MARK: 테마 탭 (길드장 — 바닥재/벽지, 회당 themePrice)

    @ViewBuilder
    private var themeTab: some View {
        let effFloor = previewFloorTheme ?? currentFloorTheme
        let effWall = previewWallTheme ?? currentWallTheme
        Text("바닥재").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        HStack(spacing: 6) {
            ForEach(0..<OfficeLayout.floorThemeCount, id: \.self) { i in
                Button {
                    previewFloorTheme = (i == currentFloorTheme) ? nil : i
                } label: {
                    Group {
                        if let img = OfficeLayout.officeImage("floor_\(i)") {
                            Image(nsImage: img).interpolation(.none).resizable()
                        } else {
                            Color.gray
                        }
                    }
                    .frame(width: 18, height: 18)
                    .overlay(Rectangle().stroke(
                        effFloor == i ? Color.accentColor : Color.gray.opacity(0.4),
                        lineWidth: effFloor == i ? 2 : 0.5))
                }
                .buttonStyle(.plain)
                .help("바닥재 \(i + 1) 미리보기")
            }
        }
        Text("벽지").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        HStack(spacing: 6) {
            ForEach(0..<OfficeLayout.wallTints.count, id: \.self) { i in
                Button {
                    previewWallTheme = (i == currentWallTheme) ? nil : i
                } label: {
                    Circle()
                        .fill(i == 0 ? Color(NSColor.windowBackgroundColor) : OfficeLayout.wallTints[i])
                        .frame(width: 16, height: 16)
                        .overlay(Circle().stroke(
                            effWall == i ? Color.accentColor : Color.gray.opacity(0.4),
                            lineWidth: effWall == i ? 2 : 0.5))
                }
                .buttonStyle(.plain)
                .help(i == 0 ? "기본 벽지 미리보기" : "벽지 틴트 \(i) 미리보기")
            }
        }
        if previewFloorTheme == nil && previewWallTheme == nil {
            Text("스와치를 누르면 씬에 미리보기가 적용됩니다 (항목당 \(OfficeLayout.themePrice)코인)")
                .font(.system(size: 9)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 공통 조각

    private func shopRow(selected: Bool, dimmed: Bool, action: @escaping () -> Void,
                         @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 8) { content() }
                .contentShape(Rectangle())
                .padding(.horizontal, 4).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4)
                    .fill(selected ? Color.accentColor.opacity(0.15) : Color.clear))
        }
        .buttonStyle(.plain)
        .opacity(dimmed ? 0.6 : 1)
    }

    private func confirmBar(price: Int, available: Bool = true, cancel: @escaping () -> Void,
                            buy: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Text("미리보기 중").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button("취소", action: cancel)
                    .font(.system(size: 11)).controlSize(.small)
                Button(action: buy) {
                    HStack(spacing: 3) {
                        CoinIcon(size: 11)
                        Text("\(price) 구매")
                    }
                }
                .font(.system(size: 11)).controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(settings.coins < price || !available)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 8, weight: .semibold))
            .padding(.horizontal, 3).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.2)))
    }

    /// 선택된 행의 가격 자리 — 행을 다시 누르면 결제된다는 표시.
    private func buyTag(_ price: Int, enabled: Bool) -> some View {
        HStack(spacing: 3) {
            CoinIcon(size: 11)
            Text("\(price) 구매").font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .foregroundStyle(.white)
        .background(Capsule().fill(enabled ? Color.accentColor : Color.gray.opacity(0.5)))
    }

    private func priceTag(_ price: Int, affordable: Bool) -> some View {
        HStack(spacing: 3) {
            CoinIcon(size: 11)
            Text("\(price)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(affordable ? AppColors.gold : .secondary)
        }
    }

    private var footer: some View {
        Text(tab == .decor
             ? "구매한 장식은 길드에 기부됩니다 (제거는 기부자/길드장)"
             : "가구는 길드 소유입니다. 보관함에서 무료로 꺼낼 수 있으며, 영구 삭제는 환불되지 않습니다.")
            .font(.system(size: 9)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func catalogIcon(_ kind: OfficeLayout.FurnitureKind) -> some View {
        Group {
            if kind.supportsText {
                TextFrameView(text: "···")
            } else if let name = kind.imageName, let img = OfficeLayout.officeImage(name) {
                Image(nsImage: img).interpolation(.none).resizable().aspectRatio(contentMode: .fit)
            } else if let draw = kind.drawKind {
                CodeDrawnFurniture(kind: draw)
            }
        }
        .frame(width: 20, height: 20)
    }
}

// MARK: - 액자 (문구 가구 — 사용자 요청 §6)

/// 코드 드로잉 액자 + 사용자 문구 (≤10자). 문구가 없으면 "···" 플레이스홀더.
struct TextFrameView: View {
    let text: String

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(red: 0.45, green: 0.32, blue: 0.20))
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.93, green: 0.89, blue: 0.80))
                    .padding(geo.size.width * 0.07)
                Text(text.isEmpty ? "···" : text)
                    .font(.system(size: max(5, geo.size.height * 0.30), weight: .medium))
                    .minimumScaleFactor(0.4)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(red: 0.30, green: 0.25, blue: 0.20))
                    .padding(geo.size.width * 0.12)
            }
        }
    }
}

/// 액자 문구 편집 popover (재배치 모드에서 액자 클릭 — 길드장 전용 경로).
@MainActor
private struct FrameTextEditor: View {
    @State private var text: String
    let onSave: (String) -> Void

    init(initial: String, onSave: @escaping (String) -> Void) {
        _text = State(initialValue: initial)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("액자 문구 (최대 \(OfficeLayout.furnitureTextMax)자)")
                .font(.system(size: 11, weight: .semibold))
            TextField("문구 입력", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .frame(width: 170)
                .onChange(of: text) { t in
                    if t.count > OfficeLayout.furnitureTextMax {
                        text = String(t.prefix(OfficeLayout.furnitureTextMax))
                    }
                }
                .onSubmit { onSave(text) }
            HStack {
                Text("\(text.count)/\(OfficeLayout.furnitureTextMax)")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                Spacer()
                Button("저장") { onSave(text) }
                    .font(.system(size: 11)).controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
    }
}

/// 재배치 모드에서만 드래그를 붙이는 모디파이어.
/// 조건부로 `.gesture`를 다는 이유: 평소에도 제스처가 붙어 있으면 로고가 펫 클릭·스크롤을 가로챈다.
private struct LogoDragModifier: ViewModifier {
    let enabled: Bool
    let scale: CGFloat
    let onChanged: (CGPoint) -> Void
    let onEnded: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.gesture(
                DragGesture(coordinateSpace: .named("officeScene"))
                    .onChanged { v in
                        onChanged(CGPoint(x: v.location.x / scale, y: v.location.y / scale))
                    }
                    .onEnded { _ in onEnded() }
            )
        } else {
            content
        }
    }
}

// MARK: - DEBUG 데모 (`AIUSAGE_OFFICE_DEMO=1 swift run`)

#if DEBUG
/// 서버 없이 mock 멤버로 사무실 씬을 확인하는 로컬 미리보기. 배치/애니/충돌 범위·Mythic
/// 오라·이로치·수면/작업 모드를 한 화면에서 검증한다. 릴리스 빌드 미포함.
@MainActor
enum GuildOfficeDemo {
    private static var window: NSWindow?

    static func present() {
        func member(_ nick: String, kind: PetKind, variant: Int = 0,
                    vp: Int, top: Bool, me: Bool = false,
                    effects: [String] = []) -> RankingAPI.GuildMember {
            var card = TrainerCard.default
            card.avatar = PetSelection(kind: kind, variant: variant)
            let profile = ProfileState(
                card: card, trainerID: "DEMO", stats: TrainerStats.compute(from: Settings.shared),
                clearedBadges: [], completedCollections: [], backup: nil,
                equippedEffects: effects, integrityViolation: false,
                guildName: "데드락클럽")
            return RankingAPI.GuildMember(
                nickname: nick, monthlyVP: vp, isTopContributor: top, officeSlot: nil,
                isLeader: me, isMe: me, joinedAt: Date(), githubLogin: nil,
                profileJson: profile, deviceId: nil,
                petKind: nil, petVariant: nil, equippedEffects: nil)
        }
        let members = [
            member("dowoon", kind: .fox, variant: 1, vp: 3120, top: true, me: true),
            member("kimcoder", kind: .warrior, vp: 2400, top: true, effects: ["glow"]),
            member("vibewolf", kind: .wolf, variant: 4, vp: 1800, top: true),
            member("nightowl", kind: .whale, vp: 700, top: true),
            member("lurker42", kind: .ninjaFrog, vp: 400, top: true),
            member("ghostdev", kind: .slime, vp: 0, top: false),
            member("newbie", kind: .pawn, vp: 120, top: false),
            member("자동배치멤버", kind: .fox, vp: 50, top: false),
        ]
        // `=visit`이면 확률 이벤트(커피 방문·Mythic 특수 모션)를 가속 — 스크린샷 검증용.
        if ProcessInfo.processInfo.environment["AIUSAGE_OFFICE_DEMO"] == "visit" {
            OfficeSimulation.debugAccelerate = true
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: DemoWrapper(members: members)))
        w.title = "길드 사무실 데모"
        w.setFrameTopLeftPoint(NSPoint(x: 80, y: (NSScreen.main?.frame.height ?? 900) - 60))
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        // 캡처 자동화용 — `screencapture -l<이 번호>`. 파이프 실행에서도 즉시 흐르게 flush.
        print("OFFICE_DEMO_WINDOW=\(w.windowNumber)")
        fflush(stdout)
    }

    private struct DemoWrapper: View {
        let members: [RankingAPI.GuildMember]
        // 캡처 자동화 편의 — `AIUSAGE_OFFICE_DEMO=rearrange`면 재배치 모드,
        // `=swapped`면 커스텀 배치, `=decor`면 데코/테마 프리필로 시작.
        @State private var rearrange =
            ProcessInfo.processInfo.environment["AIUSAGE_OFFICE_DEMO"] == "rearrange"
        @State private var purchaseOpen = false
        @State private var previewFloor: Int?
        @State private var previewWall: Int?
        /// 재배치(드래그)·구매를 로컬에서 즉시 반영 — 서버 없이 동작 확인.
        @State private var demoStudio: OfficeStudioState?
        @State private var demoRevision = 0
        @State private var furnitureLayout: String = {
            if ProcessInfo.processInfo.environment["AIUSAGE_OFFICE_DEMO"] == "swapped" {
                // 구매 가구 포함 샘플 — 소파/화분/커피머신(데스크 위 마운트)/문구 액자.
                var p = OfficeLayout.defaultPlacements
                p.append(OfficeLayout.FurniturePlacement(uid: 5, kind: 4, x: 60, lane: 2, text: nil))
                p.append(OfficeLayout.FurniturePlacement(uid: 6, kind: 6, x: 115, lane: 1, text: nil))
                p.append(OfficeLayout.FurniturePlacement(uid: 7, kind: 3, x: 110, lane: 0, text: nil))
                p.append(OfficeLayout.FurniturePlacement(uid: 8, kind: 9, x: 140,
                                                         lane: OfficeLayout.wallLane, text: "정신차려"))
                return OfficeLayout.serializePlacements(p)
            }
            return ""
        }()
        /// 데코 구매/제거를 로컬에서 즉시 반영 — 서버 없이 기부 흐름 확인.
        @State private var decorItems: [RankingAPI.GuildFurnitureItem] = {
            guard ProcessInfo.processInfo.environment["AIUSAGE_OFFICE_DEMO"] == "decor" else { return [] }
            return [
                RankingAPI.GuildFurnitureItem(slotId: 0, itemKind: "SMALL_PAINTING", donorNickname: "kimcoder"),
                RankingAPI.GuildFurnitureItem(slotId: 3, itemKind: "HANGING_PLANT", donorNickname: "vibewolf"),
                RankingAPI.GuildFurnitureItem(slotId: 6, itemKind: "CACTUS", donorNickname: "dowoon"),
                RankingAPI.GuildFurnitureItem(slotId: 8, itemKind: "COFFEE_TABLE", donorNickname: "nightowl"),
            ]
        }()

        /// 데모에서 로고를 실제로 옮겨볼 수 있게 상태로 둔다 (서버 없이 좌표만 갱신).
        @State private var logoPos: (Int, Int) = (46, 26)

        private var isDecorDemo: Bool {
            ProcessInfo.processInfo.environment["AIUSAGE_OFFICE_DEMO"] == "decor"
        }

        private var info: RankingAPI.GuildInfoResponse {
            let guild = RankingAPI.GuildInfo(
                id: "demo", name: "데드락클럽", inviteCode: "AB3F9K2M", isLeader: true,
                floorTheme: isDecorDemo ? 4 : 0, wallTheme: isDecorDemo ? 1 : 0,
                officeFurniture: furnitureLayout, officeStudio: demoStudio, officeRevision: demoRevision, logo: GuildLogo.encode(sample: 2),
                logoX: logoPos.0, logoY: logoPos.1,
                createdAt: Date(),
                score: 8420, rank: 3, memberCount: members.count)
            return RankingAPI.GuildInfoResponse(guild: guild, members: members,
                                                furniture: decorItems, sentInvites: nil,
                                                joinRequests: nil, guestbook: nil,
                                                guestbookDeleteWindowSec: nil,
                                                guestbookCanInteract: nil)
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                GuildOfficeView(
                    info: info,
                    rearrangeMode: $rearrange,
                    previewFloorTheme: $previewFloor,
                    previewWallTheme: $previewWall,
                    onSaveStudio: { request in
                        demoStudio = request.state
                        demoRevision += 1
                        furnitureLayout = OfficeLayout.serializePlacements(request.state.placements)
                    },
                    onSetLogoPos: { x, y in
                        logoPos = (x, y)
                        print("OFFICE_DEMO_LOGO_POS=\(x),\(y)")
                        fflush(stdout)
                    },
                    onPlaceDecor: { slot, item in
                        decorItems.removeAll { $0.slotId == slot }
                        decorItems.append(RankingAPI.GuildFurnitureItem(
                            slotId: slot, itemKind: item.kind, donorNickname: "dowoon"))
                        print("OFFICE_DEMO_DECOR place slot=\(slot) kind=\(item.kind)")
                        fflush(stdout)
                    },
                    onRemoveDecor: { slot in
                        decorItems.removeAll { $0.slotId == slot }
                        print("OFFICE_DEMO_DECOR remove slot=\(slot)")
                        fflush(stdout)
                    },
                    onApplyTheme: {
                        print("OFFICE_DEMO_THEME floor=\(previewFloor.map(String.init) ?? "-") wall=\(previewWall.map(String.init) ?? "-")")
                        fflush(stdout)
                        previewFloor = nil
                        previewWall = nil
                    },
                    onMoveDecor: { item, position in
                        let saved = RankingAPI.GuildDecorPosition(x: Int(position.x), y: Int(position.y), version: UUID().uuidString)
                        if let i = decorItems.firstIndex(where: { $0.slotId == item.slotId }) {
                            decorItems[i].x = saved.x; decorItems[i].y = saved.y
                            decorItems[i].positionVersion = saved.version
                        }
                        return saved
                    },
                    purchaseSheetOpen: $purchaseOpen
                )
                HStack {
                    Toggle("가구 재배치", isOn: $rearrange).font(.system(size: 11))
                    Toggle("상점", isOn: $purchaseOpen).font(.system(size: 11))
                }
            }
            .padding(12)
            // NSHostingController fitting-size 패스는 (nil,nil) 제안이라 aspectRatio가 ideal(10pt)로
            // 붕괴한다 — 실사용(GachaView 고정 560×640 + ScrollView)처럼 크기를 명시해 재현 환경을 맞춘다.
            .frame(width: 560, height: 420)
        }
    }
}
#endif

// MARK: - 코드 드로잉 가구 (에셋 공백 3종 — research/office-assets.md)

/// 서버랙·스탠딩 데스크·창문 — CC0 팩에 없는 3종을 단순 도형으로. 씬 좌표 체계만 유지하면
/// 추후 에셋 교체 비용이 낮다 (기획 §5-2 fallback 원칙).
private struct CodeDrawnFurniture: View {
    let kind: OfficeLayout.DrawKind

    var body: some View {
        switch kind {
        case .serverRack: serverRack
        case .standingDesk: standingDesk
        case .window: window
        }
    }

    /// 수직 랙 + 점멸 LED — 형태가 단순해 코드 드로잉 리스크가 가장 낮은 소품.
    private var serverRack: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(red: 0.16, green: 0.17, blue: 0.20))
                RoundedRectangle(cornerRadius: 1.5)
                    .strokeBorder(Color.black.opacity(0.7), lineWidth: 1)
                VStack(spacing: h * 0.06) {
                    ForEach(0..<4, id: \.self) { row in
                        HStack(spacing: w * 0.08) {
                            TimelineView(.periodic(from: .now, by: 0.8)) { ctx in
                                let on = (Int(ctx.date.timeIntervalSinceReferenceDate / 0.8) + row) % 3 != 0
                                Circle().fill(on ? Color.green : Color.green.opacity(0.25))
                                    .frame(width: w * 0.12, height: w * 0.12)
                            }
                            Rectangle().fill(Color.white.opacity(0.12))
                                .frame(width: w * 0.5, height: h * 0.05)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, w * 0.15)
                    }
                }
            }
        }
    }

    private var standingDesk: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                // 상판
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.55, green: 0.38, blue: 0.24))
                    .frame(height: h * 0.18)
                    .position(x: w / 2, y: h * 0.12)
                // 다리 2개
                ForEach([0.2, 0.8], id: \.self) { fx in
                    Rectangle()
                        .fill(Color(red: 0.35, green: 0.35, blue: 0.38))
                        .frame(width: w * 0.07, height: h * 0.8)
                        .position(x: w * fx, y: h * 0.6)
                }
                // 노트북 실루엣
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color(red: 0.75, green: 0.76, blue: 0.78))
                    .frame(width: w * 0.3, height: h * 0.14)
                    .position(x: w / 2, y: h * 0.02)
            }
        }
    }

    private var window: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let snowing = SeasonRegistry.active()?.officeWindowParticles == true
            let frameColor = Color(red: 0.45, green: 0.35, blue: 0.25)
            ZStack {
                // 눈 오는 시즌엔 창밖을 밤으로 — 맑은 하늘색 위의 흰 눈송이는 대비가 없어 안 보였다.
                RoundedRectangle(cornerRadius: 1)
                    .fill(LinearGradient(
                        colors: snowing
                            ? [Color(red: 0.05, green: 0.07, blue: 0.17), Color(red: 0.13, green: 0.17, blue: 0.33)]
                            : [Color(red: 0.55, green: 0.75, blue: 0.95), Color(red: 0.75, green: 0.88, blue: 0.98)],
                        startPoint: .top, endPoint: .bottom))
                if snowing {
                    // 시즌 — 창밖에 눈이 쏟아진다. 창틀보다 먼저 그려 눈이 창살 뒤로 지나가게 한다.
                    TimelineView(.animation(minimumInterval: 1.0 / 15)) { ctx in
                        Canvas { g, size in
                            WindowSnow.draw(in: &g, size: size, time: ctx.date.timeIntervalSinceReferenceDate)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 1))
                } else {
                    // 구름 한 점
                    Capsule().fill(Color.white.opacity(0.8))
                        .frame(width: w * 0.3, height: h * 0.15)
                        .position(x: w * 0.35, y: h * 0.3)
                }
                RoundedRectangle(cornerRadius: 1)
                    .strokeBorder(frameColor, lineWidth: 1.5)
                Rectangle().fill(frameColor)
                    .frame(width: 1.5)
                Rectangle().fill(frameColor)
                    .frame(height: 1.5)
            }
        }
    }
}

/// 오피스 창밖 눈 — 에셋 없이 사각 눈송이를 세 겹(먼 것은 작고 느리고 흐리게, 가까운 것은 크고 빠르게)으로
/// 내리고, 창 아래에 쌓인 눈과 밤하늘의 달을 둔다. 위치는 시각의 순수 함수라 상태가 없고 프리뷰·테스트에서 재현된다.
enum WindowSnow {
    struct Flake: Equatable {
        let x: Double       // 0...1 (창 폭 기준)
        let y: Double       // 0...1 (창 높이 기준)
        let size: Double    // 씬 픽셀 단위
        let opacity: Double
    }

    /// 겹별 (개수, 한 번 떨어지는 데 걸리는 초, 크기, 불투명도). 합계 46개 — 26×20px 창이 꽉 차 보이는 양.
    static let layers: [(count: Int, fallSeconds: Double, size: Double, opacity: Double)] = [
        (20, 3.6, 1.0, 0.55),
        (16, 2.4, 1.5, 0.85),
        (10, 1.5, 2.0, 1.0),
    ]
    static var flakeCount: Int { layers.reduce(0) { $0 + $1.count } }

    /// 0..<1 고정 난수 — 눈송이마다 열·위상·흔들림이 다르되 매 프레임 같은 값.
    private static func hash(_ a: Int, _ b: Int) -> Double {
        var v = UInt64(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        v = (v ^ (v >> 30)) &* 0xBF58_476D_1CE4_E5B9
        v = (v ^ (v >> 27)) &* 0x94D0_49BB_1331_11EB
        v ^= v >> 31
        return Double(v % 10_000) / 10_000
    }

    static func flakes(at time: Double) -> [Flake] {
        var out: [Flake] = []
        out.reserveCapacity(flakeCount)
        for (li, layer) in layers.enumerated() {
            for i in 0..<layer.count {
                let speed = (0.8 + 0.4 * hash(li, i &* 3 + 1)) / layer.fallSeconds
                // 위에서 아래로: 창 위(-0.1)에서 들어와 아래(1.1)로 빠진다.
                let p = (time * speed + hash(li, i &* 3)).truncatingRemainder(dividingBy: 1)
                let phase = p < 0 ? p + 1 : p
                // 바람에 비스듬히 + 좌우 흔들림. 가까운 겹일수록 더 밀린다.
                let drift = 0.10 * Double(li + 1) * phase
                let sway = 0.03 * sin(time * (1.2 + hash(li, i &* 3 + 2)) + Double(i))
                let x0 = (Double(i) + hash(li, i &* 7 + 5)) / Double(layer.count)
                var x = (x0 + drift + sway).truncatingRemainder(dividingBy: 1)
                if x < 0 { x += 1 }
                out.append(Flake(x: x, y: -0.1 + 1.2 * phase, size: layer.size, opacity: layer.opacity))
            }
        }
        return out
    }

    static func draw(in g: inout GraphicsContext, size: CGSize, time: Double) {
        let unit = size.width / 26          // 창은 씬 26px 폭 — 1 unit = 씬 1픽셀
        // 달 — 오른쪽 위 칸. 눈송이보다 먼저 그려 눈이 달 앞을 지나간다.
        let moon = CGRect(x: (size.width * 0.70).rounded(), y: (size.height * 0.14).rounded(),
                          width: (3 * unit).rounded(), height: (3 * unit).rounded())
        g.fill(Path(ellipseIn: moon.insetBy(dx: -unit, dy: -unit)),
               with: .color(Color(red: 1.0, green: 0.95, blue: 0.75).opacity(0.18)))
        g.fill(Path(ellipseIn: moon), with: .color(Color(red: 1.0, green: 0.95, blue: 0.78)))
        for f in flakes(at: time) {
            let side = max(1, (f.size * unit).rounded())
            // 픽셀 격자에 맞춰 찍는다 — 반 픽셀에 걸치면 도트가 뭉개진다.
            let rect = CGRect(x: (f.x * size.width).rounded(), y: (f.y * size.height).rounded(),
                              width: side, height: side)
            g.fill(Path(rect), with: .color(.white.opacity(f.opacity)))
        }
        // 창턱에 쌓인 눈 — 가운데가 살짝 높은 둔덕.
        let base = size.height - 2 * unit
        var drift = Path()
        drift.move(to: CGPoint(x: 0, y: size.height))
        drift.addLine(to: CGPoint(x: 0, y: base + unit))
        for step in 0...13 {
            let fx = Double(step) / 13
            let bump = sin(fx * .pi * 3) * 0.5 + sin(fx * .pi) * 0.8
            drift.addLine(to: CGPoint(x: fx * size.width, y: (base - bump * unit).rounded()))
        }
        drift.addLine(to: CGPoint(x: size.width, y: size.height))
        drift.closeSubpath()
        g.fill(drift, with: .color(.white.opacity(0.95)))
    }

}
