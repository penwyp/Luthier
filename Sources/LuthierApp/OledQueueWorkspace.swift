import KeyboardKit
import OledStudio
import SwiftUI

/// Local preview and keyboard display are two different selections.
struct OledQueueCards: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let standby: String
    let trigger: String
    var stacked = false
    @State private var focusedSlot: String?
    @State private var showingQueue = false
    @State private var clearingSlot: String?

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            card(standby, icon: "moon")
            card(trigger, icon: "bolt")
        }
        .sheet(isPresented: $showingQueue) {
            OledPlaylistSheet(studio: studio, spec: spec)
        }
        .onChange(of: studio.selection) {
            focusedSlot = nil
            showingQueue = false
        }
        .confirmationDialog("清除本地分配？", isPresented: Binding(
            get: { clearingSlot != nil },
            set: { if !$0 { clearingSlot = nil } }
        ), presenting: clearingSlot) { slot in
            Button("清除本地分配", role: .destructive) { studio.unassignOledSlot(slot) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("不会删除素材或清空键盘上现有内容。")
        }
        .accessibilityIdentifier("oled-queue-cards")
    }

    private func card(_ slot: String, icon: String) -> some View {
        let role = studio.playbackRoleTitle(slot)
        let status = studio.oledSlotPresentation(slot)
        let name = studio.oledSlotAssetName(slot)
        let count = studio.playlist(for: slot).assetIDs.count
        let previewing = focusedSlot == slot && studio.oledPreviewSlot == slot
        let displaying = studio.activeOledSlot == slot && studio.activeNativePreset == nil && !studio.isUploading
        let receipt = studio.interruptedSlots.contains(slot) ? nil : studio.mirror?.oledReceipts[slot]
        let confirmedName = receipt.flatMap { receipt in
            studio.assets.first { $0.id == receipt.assetID }?.name
                ?? (receipt.assetID.hasPrefix(OledPlaybackPlan.receiptPrefix) ? "已写入的整列" : nil)
        }
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                focusedSlot = slot
                if studio.assignedAsset(slot) != nil {
                    studio.previewOledSlot(slot)
                } else {
                    studio.selectPlaylist(slot)
                    showingQueue = true
                }
            } label: {
                HStack(spacing: 6) {
                    Label(role, systemImage: icon).font(.caption.weight(.semibold)).fixedSize()
                    Spacer(minLength: 8)
                    Text(name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(Rectangle())
            }
            .oledToolButton()
            .help(studio.assignedAsset(slot) != nil ? "在本机预览「\(name)」，不写入键盘" : "查看\(role)的播放队列")
            .contextMenu {
                Button("在键盘上显示\(role)", systemImage: "play.fill") { studio.showSlot(slot) }
                    .disabled(!studio.canWriteHardware || !status.allowsDisplaySelection || status == .unassigned)
                Button("清除本地分配…", systemImage: "xmark.circle", role: .destructive) { clearingSlot = slot }
                    .disabled(studio.isUploading || studio.slotAssignments[slot] == nil || status == .interrupted)
            }
            .accessibilityAddTraits(previewing ? .isSelected : [])
            .accessibilityIdentifier(slot == standby ? "oled-standby-preview" : "oled-trigger-preview")

            HStack(spacing: 7) {
                if displaying {
                    Label(status == .synced ? "键盘正显示" : "设备：\(confirmedName ?? "内容待确认")", systemImage: "display")
                        .font(.caption2).foregroundStyle(theme.accentText).lineLimit(1)
                } else if previewing {
                    Text("本机预览").font(.caption2).foregroundStyle(theme.muted)
                }
                OledSlotStatusLabel(status: status)
                Spacer(minLength: 0)
                Button("队列 · \(count)", systemImage: "list.bullet") {
                    studio.selectPlaylist(slot)
                    showingQueue = true
                }
                .oledToolButton()
                .accessibilityLabel("编辑\(role)队列，\(count) 项")
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .inspectorCard(theme, selected: previewing)
    }
}

struct OledRotationScopePicker: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        if let id = studio.effectiveRotationSlot(for: studio.visibleMatrixRotationPlan),
           let slots = studio.template?.oled?.slots, let target = slots.first(where: { $0.id == id }) {
            let title = "换片目标：\(target.label ?? id)"
            if slots.count > 1 && !studio.matrixRotating {
                Menu {
                    ForEach(slots, id: \.id) { slot in
                        Button { studio.matrixRotationDraft.slot = slot.id } label: {
                            if slot.id == id { Label(slot.label ?? slot.id, systemImage: "checkmark") }
                            else { Text(slot.label ?? slot.id) }
                        }
                    }
                } label: {
                    OledToolMenuLabel(title: title, icon: "display")
                }.oledToolMenu()
            } else {
                Label(title, systemImage: "display").font(.caption.weight(.semibold)).lineLimit(1)
            }
        } else if let running = studio.matrixRotationSettings {
            Label("运行中 · \(running.scope.title)", systemImage: "timer")
                .font(.caption.weight(.semibold)).foregroundStyle(theme.accentText)
                .lineLimit(1).frame(minHeight: 28)
                .help("\(running.random ? "随机" : "顺序") · 每 \(running.minutes) 分钟")
                .accessibilityIdentifier("oled-running-rotation")
        } else {
            Menu {
                Picker("换哪些画面", selection: Binding(
                    get: { studio.visibleMatrixRotationPlan.scope },
                    set: { studio.matrixRotationDraft.scope = $0 }
                )) {
                    Text("两边一起").tag(OledMatrixScope.pair)
                    Text("仅待机").tag(OledMatrixScope.a)
                    Text("仅触发").tag(OledMatrixScope.b)
                }
            } label: {
                OledToolMenuLabel(title: "换片范围：\(studio.visibleMatrixRotationPlan.scope.title)", icon: "rectangle.split.2x1")
            }.oledToolMenu().accessibilityLabel("换哪些画面")
        }
    }
}

struct OledTimedReplacement: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    var editsRoster = false
    @State private var showingEditor = false

    var body: some View {
        let running = studio.matrixRotationSettings
        let plan = studio.visibleMatrixRotationPlan
        let count = studio.rotationCandidateCount(for: plan)
        let locked = running != nil
        let timerBlocker = OledMatrixRotationSettings.timerBlocker(candidateCount: count, canWrite: studio.canApplyRotation)
        VStack(alignment: .leading, spacing: 8) {
            if editsRoster {
                OledRotationRoster(studio: studio, scope: plan.scope, locked: locked || studio.isUploading, showsScope: true)
                Divider()
            } else {
                OledRotationScopePicker(studio: studio)
                Button("管理轮播 · \(count) 项可用", systemImage: "list.number") { showingEditor = true }
                    .oledToolButton()
                    .accessibilityIdentifier("oled-roster-add")
            }

            let controls = editsRoster
                ? AnyLayout(HStackLayout(alignment: .center, spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            if locked {
                controls {
                    if let date = studio.nextMatrixRotationDate {
                        HStack(spacing: 4) {
                            Text("下次换片")
                            Text(date, style: .time).monospacedDigit()
                        }
                        .font(.caption).foregroundStyle(theme.muted)
                    }
                    if editsRoster { Spacer(minLength: 0) }
                    Button("停止轮播", systemImage: "stop.fill") { studio.stopMatrixRotation() }
                        .oledToolButton()
                }
            } else {
                controls {
                    HStack(spacing: 6) {
                        OledToolSegments(options: [false, true], selection: draftBinding(\.random)) { $0 ? "随机" : "顺序" }
                            .frame(width: 107)
                            .accessibilityLabel("选择换片顺序")
                        if !editsRoster { Spacer(minLength: 0) }
                        Menu {
                            ForEach(OledMatrixRotationSettings.intervals, id: \.self) { value in
                                Button {
                                    studio.matrixRotationDraft.minutes = value
                                } label: {
                                    if plan.minutes == value { Label("每 \(value) 分钟", systemImage: "checkmark") }
                                    else { Text("每 \(value) 分钟") }
                                }
                            }
                        } label: {
                            OledToolMenuLabel(title: "每 \(plan.minutes) 分钟", icon: "clock")
                        }
                        .oledToolMenu()
                    }
                    Text(timerBlocker ?? (plan.random ? "每次独立真随机 · 开启后立即抽取" : "按名单顺序 · 开启后先换一次"))
                        .font(.caption).foregroundStyle(theme.muted)
                        .lineLimit(editsRoster ? 2 : nil)
                        .accessibilityIdentifier("oled-rotation-start-hint")
                    if editsRoster { Spacer(minLength: 0) }
                    HStack(spacing: 6) {
                        Button("换一次") { studio.runVisibleMatrixRotationPlan(timed: false) }
                            .oledToolButton().disabled(!studio.canApplyRotation || count == 0)
                        Button("开始轮播", systemImage: "timer") { studio.runVisibleMatrixRotationPlan(timed: true) }
                            .oledToolButton(.primary).disabled(timerBlocker != nil)
                    }.fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            OledRotationRosterSheet(studio: studio)
        }
    }

    private func draftBinding<Value>(_ key: WritableKeyPath<OledMatrixRotationSettings, Value>) -> Binding<Value> {
        Binding(
            get: { studio.matrixRotationDraft[keyPath: key] },
            set: { studio.matrixRotationDraft[keyPath: key] = $0 }
        )
    }
}

/// Reads the same current transaction in both the inspector and the asset workspace.
struct OledSyncProgressRows: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        let ids = Set(studio.currentOledSyncSlotIDs)
        let items = studio.syncJob?.items.filter { ids.contains($0.slotID) } ?? []
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Label(studio.isUploading ? "同步到键盘" : "本次同步", systemImage: "arrow.down.to.line")
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 4)
                    if studio.isUploading {
                        Button("取消同步") { studio.stopMatrixRotation(); studio.cancelUpload() }
                            .oledToolButton()
                    }
                }
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        Text(studio.playbackRoleTitle(item.slotID)).font(.caption.weight(.semibold)).fixedSize()
                        Text(item.assetName).lineLimit(1).truncationMode(.middle).foregroundStyle(theme.muted)
                        Spacer(minLength: 2)
                        status(item.state, interrupted: studio.interruptedSlots.contains(item.slotID))
                    }
                    .font(.caption.monospacedDigit())
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier("oled-sync-progress")
        }
    }

    @ViewBuilder private func status(_ state: OledSlotSyncItem.State, interrupted: Bool) -> some View {
        switch state {
        case .pending: Text("等待同步").foregroundStyle(theme.muted)
        case let .uploading(progress, _):
            if progress.totalPackets > 0 {
                let fraction = min(1, max(0, progress.fraction))
                ProgressView(value: fraction).progressViewStyle(.linear).tint(theme.accent).frame(width: 45)
                Text(fraction < 1 ? "\(Int(fraction * 100))%" : "正在确认").fixedSize()
                    .accessibilityLabel(fraction < 1 ? "同步进度 \(Int(fraction * 100))%" : "等待键盘确认")
            } else {
                ProgressView().controlSize(.small)
                Text("正在准备").fixedSize()
            }
        case .succeeded:
            Label("已同步", systemImage: "checkmark.circle.fill").foregroundStyle(theme.accentText).fixedSize()
        case .cancelled:
            Text(interrupted ? "传输中断" : "已取消")
                .foregroundStyle(interrupted ? theme.emphasisText : theme.muted)
        case let .failed(reason):
            Label(interrupted ? "传输中断" : "同步失败", systemImage: "exclamationmark.triangle").foregroundStyle(theme.emphasisText)
                .fixedSize().help(reason)
        }
    }
}

private struct OledVisiblePreviews: PreferenceKey {
    static let defaultValue = Set<String>()
    static func reduce(value: inout Set<String>, nextValue: () -> Set<String>) {
        value.formUnion(nextValue())
    }
}

/// Only previews intersecting the scroll viewport can take an autoplay slot.
struct OledPreviewViewport<Content: View>: View {
    let keys: [String]
    let autoplay: Bool
    let content: (UUID, CGFloat, Set<String>) -> Content
    @State private var coordinateID = UUID()
    @State private var visible = Set<String>()

    var body: some View {
        GeometryReader { viewport in
            let playing = autoplay ? Set(keys.lazy.filter { visible.contains($0) }.prefix(2)) : []
            ScrollView {
                content(coordinateID, viewport.size.height, playing)
            }
            .coordinateSpace(name: coordinateID)
            .onPreferenceChange(OledVisiblePreviews.self) { [binding = $visible] in binding.wrappedValue = $0 }
        }
    }
}

extension View {
    func oledPreviewVisibility(_ key: String, space: UUID, height: CGFloat, track: Bool) -> some View {
        background {
            if track {
                GeometryReader { proxy in
                    let bounds = proxy.frame(in: .named(space))
                    let overlap = min(height, bounds.maxY) - max(0, bounds.minY)
                    Color.clear.preference(key: OledVisiblePreviews.self,
                                           value: overlap >= min(bounds.height / 2, height / 2) && overlap > 0 ? [key] : [])
                }
            }
        }
    }
}

struct OledPreviewAutoplayToggle: View {
    @Binding var enabled: Bool

    var body: some View {
        Toggle("自动预览", isOn: $enabled)
            .toggleStyle(.switch).controlSize(.small).font(.caption)
            .help("开启后同时播放可见的前两张缩略图；关闭时仅悬停播放。不会写入键盘。")
            .accessibilityIdentifier("oled-preview-autoplay")
    }
}
