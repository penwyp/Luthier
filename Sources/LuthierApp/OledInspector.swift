import AppKit
import KeyboardKit
import OledStudio
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class OledPreviewPlayer {
    var matrixFrame: OledFrame?
    private(set) var image: CGImage?
    private(set) var index = 0
    private(set) var isLoading = false
    var error: String?
    private(set) var seekID = UUID()
    private(set) var adjustment: OledRecipe?
    private var generation = UUID()
    private var assetID: String?
    @ObservationIgnored private var redraw: AsyncStream<Void>.Continuation?
    var playing = true

    func invalidateFrame() { redraw?.yield(()) }

    func play(asset: OledAssetSummary?, spec: OledSpec, renderer: OledRenderCoordinator,
              currentRecipe: (() -> OledRecipe?)? = nil) async {
        guard !Task.isCancelled else { return }
        let token = UUID()
        generation = token
        redraw?.finish()
        error = nil
        guard var asset, let range = asset.recipe.frameRange(count: asset.frameCount) else {
            image = nil
            assetID = nil
            isLoading = false
            return
        }
        if assetID != asset.id {
            assetID = asset.id
            image = nil
            index = range.lowerBound
        }
        index = min(range.upperBound, max(range.lowerBound, index))
        let steps = asset.timeline(for: spec)
        guard !steps.isEmpty else { isLoading = false; return }
        // A playhead is a source index. Multiple output steps can share the same source.
        var position = steps.firstIndex { $0.sourceIndex >= index } ?? steps.count - 1
        if playing && adjustment == nil { index = steps[position].sourceIndex }
        isLoading = image == nil

        // Edits and the playback clock wake the same renderer. Keeping only one
        // outstanding redraw prevents rapid input from starving a slow frame.
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        redraw = signal
        var tick: Task<Void, Never>?
        var deadline: ContinuousClock.Instant?
        var prefetch: Task<Void, Never>?
        defer {
            tick?.cancel()
            prefetch?.cancel()
            signal.finish()
            if generation == token { redraw = nil }
        }
        signal.yield(())
        do {
            for await _ in events {
                guard !Task.isCancelled, token == generation else { return }
                prefetch?.cancel()
                let previousDeadline = deadline
                if let due = deadline, due <= .now {
                    position = (position + 1) % steps.count
                    index = steps[position].sourceIndex
                    deadline = nil
                }
                if let latest = adjustment ?? currentRecipe?() { asset.recipe = latest }
                let current = index
                let result = try await renderer.frame(asset, index: current, spec: spec)
                guard !Task.isCancelled, token == generation, current == index else { return }
                image = result.image
                isLoading = false
                guard adjustment == nil else { return }
                if playing && steps.count > 1 {
                    if deadline == nil {
                        let delay = Duration.milliseconds(steps[position].delayMs)
                        let due = max(.now, (previousDeadline ?? .now).advanced(by: delay))
                        deadline = due
                        tick = Task {
                            do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
                            signal.yield(())
                        }
                    }
                } else if currentRecipe == nil {
                    return
                }
                if steps.count > 1 {
                    let wait = min(35, steps[position].delayMs / 3)
                    prefetch = Task(priority: .utility) { [asset] in
                        do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                        await renderer.prefetch(asset, after: current, spec: spec)
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if generation == token && !Task.isCancelled {
                self.error = error.localizedDescription
                image = nil
                isLoading = false
            }
        }
    }

    func adjust(_ value: OledRecipe?) {
        guard adjustment != value else { return }
        generation = UUID()
        redraw?.finish()
        adjustment = value
    }

    func seek(to frame: Int) {
        generation = UUID()
        redraw?.finish()
        playing = false
        index = frame
        seekID = UUID()
    }
}

struct OledPreviewBinding: ViewModifier {
    let studio: StudioModel
    let spec: OledSpec

    private struct PreviewKey: Equatable {
        let assetID: String?
        let revision: UInt64?
        let range: ClosedRange<Int>?
        let fps: Int?
        let targetFPS: Int?
        let speed: Double?
        let spec: OledSpec
        let adjustment: OledRecipe?
        let playing: Bool
        let seek: UUID
        let active: Bool
    }

    func body(content: Content) -> some View {
        let player = studio.oledPreview
        let asset = studio.selectedOledAsset
        let key = PreviewKey(assetID: asset?.id, revision: asset?.contentRevision,
                             range: asset.flatMap { $0.recipe.frameRange(count: $0.frameCount) },
                             fps: asset?.recipe.fpsOverride, targetFPS: asset?.recipe.targetFPS,
                             speed: asset?.recipe.playbackSpeed, spec: spec, adjustment: player.adjustment,
                             playing: player.playing, seek: player.seekID, active: studio.shouldAnimateUI)
        content.task(id: key) {
            guard key.active else { return }
            if spec.kind == .dotMatrix {
                await studio.playPixelFrames()
            } else {
                await player.play(asset: asset, spec: spec, renderer: studio.renderer) {
                    studio.selectedOledAsset?.recipe
                }
            }
        }
        .onChange(of: asset?.recipe) { player.invalidateFrame() }
    }
}

struct OledFilmstrip: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let asset: OledAssetSummary
    let spec: OledSpec

    var body: some View {
        let player = studio.oledPreview
        let range = asset.recipe.frameRange(count: asset.frameCount) ?? 0...0
        let count = range.count
        let displayed = min(count, 12)
        let indices = displayed <= 1 ? Array(0..<displayed)
            : (0..<displayed).map { $0 * (count - 1) / (displayed - 1) }
        return ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(indices, id: \.self) { index in
                    Button { player.seek(to: range.lowerBound + index) } label: {
                        VStack(spacing: 3) {
                            OledThumbnail(asset: asset, index: range.lowerBound + index, spec: spec,
                                          renderer: studio.renderer, paused: player.isLoading || player.adjustment != nil)
                            Text("帧 \(range.lowerBound + index + 1)").font(.caption2)
                        }
                        .padding(4)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(player.index == range.lowerBound + index ? theme.accent : theme.line) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

private struct ThumbnailKey: Equatable {
    let assetID: String
    let revision: UInt64
    let recipe: OledRecipe
    let paused: Bool
    let index: Int
    let spec: OledSpec
}

private struct OledThumbnail: View {
    let asset: OledAssetSummary
    let index: Int
    let spec: OledSpec
    let renderer: OledRenderCoordinator
    let paused: Bool
    @State private var image: CGImage?

    var body: some View {
        let key = ThumbnailKey(assetID: asset.id, revision: asset.contentRevision, recipe: asset.recipe,
                               paused: paused, index: index, spec: spec)
        Color.black.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit() }
        }
        .frame(width: 61, height: 32)
        .task(id: key, priority: .background) {
            guard !paused else { return }
            do {
                try await Task.sleep(for: .milliseconds(180))
                let result = try await renderer.frame(asset, index: index, spec: spec)
                if !Task.isCancelled { image = result.image }
            } catch { return }
        }
    }
}

struct OledPoster: View {
    let cache: PosterCache
    let asset: OledAssetSummary
    let spec: OledSpec
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
            }
        }
        .aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
        .clipShape(.rect(cornerRadius: 7))
        .task(id: ThumbnailKey(assetID: asset.id, revision: asset.contentRevision, recipe: asset.recipe,
                               paused: false, index: asset.recipe.trimStart, spec: spec), priority: .utility) {
            if image != nil {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            let poster = try? await cache.poster(asset, spec: spec)
            if !Task.isCancelled { image = poster }
        }
        .accessibilityHidden(true)
    }
}

struct OledInspector: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let spec: OledSpec
    @State private var draggingBrightness = false
    @State private var hardwareBrightness: Double = 100

    private var supportsSlots: Bool { studio.capability((any OledSlots).self) != nil }
    private var hasEvents: Bool { studio.capability((any KeyEventSource).self) != nil }

    var body: some View {
        VStack(spacing: 9) {
            if spec.kind == .dotMatrix {
                if let preset = studio.previewNativePreset {
                    Text("键盘正在显示「\(preset.title)」").font(.caption).foregroundStyle(theme.muted)
                    StudioChip(title: "打开本地画板", icon: "pencil") {
                        if let first = studio.displayAssets.first { studio.previewOledAsset(first.id) }
                        else { studio.createPixelAsset() }
                    }
                } else {
                    PixelEditorView(studio: studio, spec: spec).disabled(studio.isUploading)
                }
            } else {
                OledPreviewSurface(studio: studio, spec: spec)
                    .transaction { $0.animation = nil }
            }
            previewActions
        }
        if supportsSlots && !spec.slots.isEmpty {
            OledPlaybackSection(studio: studio, spec: spec).id(studio.selection)
        }
        if supportsSlots && spec.nativePresets > 0 {
            InspectorSection("键盘内置显示", icon: "sparkles.tv") {
                Text("点按即在键盘上显示 · 不属于自定义素材")
                    .font(.system(size: 11)).foregroundStyle(theme.muted)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 8) {
                    ForEach(0..<spec.nativePresets, id: \.self) { index in
                        NativePresetCard(preset: spec.presetDescriptor(at: index), selected: studio.showingNative(index),
                                         dotMatrix: spec.kind == .dotMatrix, animating: studio.shouldAnimateUI && !reduceMotion) {
                            studio.showNative(UInt8(index))
                        }
                    }
                }
                .disabled(studio.isUploading)
            }
        }
        if supportsSlots && !spec.slots.isEmpty {
            InspectorSection("自定义槽位", icon: "rectangle.split.2x1") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                    ForEach(spec.slots, id: \.id) { slot in
                        OledSlotCard(studio: studio, spec: spec, slot: slot.id)
                    }
                }
            }
        }
        if supportsSlots, let roles = spec.dualSlotRoles(swapped: studio.dualSlotSwapped) {
            ThemedCollapsibleSection("双槽播放", icon: "arrow.triangle.2.circlepath",
                                     status: studio.isRotating ? "定时切换中" : studio.isInteractionActive ? "互动中" :
                                        studio.rotation.selected ? "定时切换" : "按键互动",
                                     active: studio.isRotating || studio.isInteractionActive) {
                OledInteractionControls(studio: studio, spec: spec, idle: roles.idle, active: roles.active)
            }
        }
        recentMaterials
        if supportsSlots, !spec.slots.isEmpty {
            OledPlaylistButton(studio: studio, spec: spec, compact: true)
        }
        if supportsSlots, spec.kind != .dotMatrix, !spec.slots.isEmpty {
            ThemedCollapsibleSection("槽位速度校准", icon: "speedometer") {
                OledCalibrationRows(studio: studio, spec: spec).id(studio.selection)
            }
        }
        if studio.capability((any OledOverlays).self) != nil {
            ThemedCollapsibleSection("屏幕设置", icon: "display") { hardwareControls }
        }
    }

    private var recentMaterials: some View {
        InspectorSection("最近素材", icon: "photo.on.rectangle") {
            let items = OledAssetSort.newest.sorted(studio.displayAssets).prefix(4)
            if items.isEmpty {
                Text("从上方「OLED 素材管理」导入图片、动图、视频或素材包。")
                    .font(.caption).foregroundStyle(theme.muted)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(items) { asset in
                        Button {
                            studio.previewOledAsset(asset.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                OledPoster(cache: studio.posters, asset: asset, spec: spec)
                                Text(asset.name).font(.caption).lineLimit(1)
                            }
                            .padding(5).inspectorCard(theme, selected: studio.selectedOledAsset?.id == asset.id
                                                     && studio.oledPreviewSlot == nil)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("预览 \(asset.name)")
                        .help("只在本机预览；完整素材从上方进入")
                    }
                }
            }
        }
    }

    private var previewActions: some View {
        let synced = supportsSlots ? spec.slots.filter { studio.isOledSynced($0.id) } : []
        return HStack(spacing: 6) {
            if let spectrum = studio.capability((any OledSpectrum).self), hasEvents {
                StudioChip(title: "实时频谱", icon: "waveform", selected: studio.isSpectrumActive) {
                    studio.setInteraction(studio.isSpectrumActive ? nil : .spectrum(style: spectrum.defaultStyle))
                }
            }
            if !synced.isEmpty {
                Spacer(minLength: 0)
                Text("在键盘显示").font(.caption).foregroundStyle(theme.muted)
                ForEach(synced, id: \.id) { slot in
                    let active = studio.activeOledSlot == slot.id
                    StudioChip(title: slot.id, icon: active ? "checkmark" : "play.fill", selected: active, compact: true) {
                        studio.showSlot(slot.id)
                    }
                    .accessibilityLabel("在键盘显示槽位 \(slot.id)")
                }
            }
        }
        .disabled(studio.isUploading)
    }

    private var hardwareControls: some View {
        InspectorFormGrid {
            FormRow("屏幕开关") {
                Toggle("屏幕", isOn: Binding(get: { studio.mirror?.settings["oledPower"] != 0 }, set: { enabled in
                    studio.changeOledSettings { try await $0.setOledPower(enabled) }
                }))
            }
            FormRow("硬件亮度") {
                HStack {
                    Slider(value: $hardwareBrightness, in: 0...100, step: 1) { editing in
                        draggingBrightness = editing
                        if !editing {
                            let value = UInt8(hardwareBrightness)
                            studio.changeOledSettings { try await $0.setOledBrightness(value) }
                        }
                    }
                    Text("\(Int(hardwareBrightness))%").monospacedDigit().frame(width: 38)
                }
            }
            FormRow("同步时间") { ThemedSecondaryButton("同步 Mac 时间", icon: "clock") { studio.syncClock() } }
        }
        .onChange(of: studio.mirror?.settings["oledBrightness"], initial: true) {
            if !draggingBrightness, let value = studio.mirror?.settings["oledBrightness"] { hardwareBrightness = Double(value) }
        }
    }
}

struct OledCalibrationRows: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(spec.slots, id: \.id) { slot in
                if slot.id != spec.slots.first?.id { theme.line.frame(height: 1) }
                OledSlotCalibrationView(studio: studio, slot: slot)
            }
            if studio.isInteractionActive {
                Text("关闭互动后可修改校准").font(.caption).foregroundStyle(theme.muted)
            }
        }
    }
}

struct OledInteractionControls: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let idle: String
    let active: String

    var body: some View {
        @Bindable var studio = studio
        let triggers = studio.availableDualSlotTriggers
        let trigger = studio.effectiveDualSlotTrigger
        let cycleMs = studio.uploadedCycleMs(active)
        let hasEvents = studio.capability((any KeyEventSource).self) != nil
        let mode = studio.configuredDualSlotMode
        return VStack(alignment: .leading, spacing: 9) {
            SegmentedControlRow(options: [false, true], selection: $studio.rotation.selected) {
                $0 ? "定时切换" : "按键互动"
            }
            .accessibilityLabel("双槽播放方式")
            .disabled(studio.busy || studio.isUploading)
            HStack {
                Text(studio.isRotating ? "正在播放 · \(studio.activeOledSlot ?? "…")" :
                     studio.isInteractionActive ? "运行中" : "自动启用")
                Spacer()
                Toggle(studio.rotation.selected ? "定时切换" : "按键互动",
                       isOn: Binding(get: { studio.dualSlotEnabled }, set: studio.setDualSlotEnabled))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(studio.busy || studio.isUploading)
            }
            if !hasEvents && !studio.rotation.selected {
                Text("按键事件通道不可用。请检查输入监控权限并重新连接键盘。")
                    .foregroundStyle(theme.accentText)
            } else if studio.isInteractionActive || studio.isRotating {
                Text("关闭后可修改设置").foregroundStyle(theme.muted)
            } else if mode == nil {
                let pending = [idle, active].filter { !studio.isOledSynced($0) }.joined(separator: "、")
                Text("待同步槽位 \(pending)" + (studio.dualSlotEnabled ? " · 同步后自动开启" : ""))
                    .foregroundStyle(theme.muted)
            } else if studio.dualSlotRecoveryPending {
                Text("等待键盘连接后自动恢复").foregroundStyle(theme.muted)
            } else if studio.dualSlotEnabled {
                StudioChip(title: "已暂停 · 恢复播放", icon: "play.fill", compact: true) {
                    studio.setDualSlotEnabled(true)
                }.disabled(studio.busy || studio.isUploading)
            }
            if studio.rotation.selected {
                VStack(spacing: 9) {
                    SegmentedControlRow(options: [false, true], selection: $studio.rotation.random) {
                        $0 ? "随机" : "顺序循环"
                    }
                    HStack {
                        Text("切换间隔").foregroundStyle(theme.muted)
                        Spacer()
                        ThemedSelectMenu("切换间隔", options: SlotRotationSettings.intervals,
                                         selection: $studio.rotation.seconds, compact: true) {
                            $0 < 60 ? "\($0) 秒" : "\($0 / 60) 分钟"
                        }
                    }
                }
                .disabled(studio.isRotating || studio.busy || studio.isUploading)
                Text(studio.rotation.random ? "每次随机选 A 或 B，抽到当前槽就继续播放。只切换已同步的槽位。" :
                     "按 A → B → A 循环。只切换已同步的槽位，后台运行时也会播放。")
                    .font(.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                interactionSettings(trigger: trigger, triggers: triggers, cycleMs: cycleMs)
            }
        }
        .font(.system(size: 12))
    }

    private func interactionSettings(trigger: DualSlotInteractionEngine.Trigger,
                                     triggers: [DualSlotInteractionEngine.Trigger], cycleMs: Int?) -> some View {
        @Bindable var studio = studio
        return VStack(alignment: .leading, spacing: 9) {
            Group {
                HStack {
                    Text("待机 \(idle) → 触发 \(active)").lineLimit(1)
                    Spacer()
                    StudioChip(title: "互换", icon: "arrow.left.arrow.right", compact: true) {
                        studio.dualSlotSwapped.toggle()
                    }
                    .accessibilityLabel("互换待机与触发槽")
                }
                SegmentedControlRow(options: DualSlotPlaybackMode.allCases, selection: $studio.dualSlotPlaybackMode) {
                    $0 == .continuous ? "持续互动" : "单次播放"
                }.accessibilityLabel("互动模式")
                HStack {
                    Text("触发方式").foregroundStyle(theme.muted)
                    Spacer()
                    ThemedSelectMenu("触发方式", options: triggers, selection: Binding(
                        get: { trigger }, set: { studio.dualSlotTrigger = $0 }
                    ), compact: true) {
                        switch $0 {
                        case .typing: "任意按键"
                        case .enter: "Enter"
                        case .screen: "双击小屏"
                        case .knob: "按下旋钮"
                        case .any: "全部"
                        }
                    }
                }
                playbackSettings(cycleMs: cycleMs)
            }
            .disabled(studio.isInteractionActive || studio.busy)
            Text("固件无播完回执，轮次时长按活跃槽位快照与校准推算。")
                .font(.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func playbackSettings(cycleMs: Int?) -> some View {
        @Bindable var studio = studio
        let continuous = studio.dualSlotPlaybackMode == .continuous
        let seconds = cycleMs.map { Double($0) / 1000 }
        if !continuous {
            HStack {
                Text("再次触发").foregroundStyle(theme.muted)
                Spacer()
                ThemedSelectMenu("再次触发", options: OneShotRetriggerPolicy.allCases,
                                 selection: $studio.dualSlotOneShotRetrigger, compact: true) {
                    $0 == .ignore ? "忽略" : "排队多播 1 轮"
                }
            }
        }
        if !continuous, let seconds {
            HStack {
                Text("预计单轮时长").foregroundStyle(theme.muted)
                Spacer()
                Text("\(seconds.formatted(.number.precision(.fractionLength(1...3)))) 秒")
                    .monospacedDigit().foregroundStyle(theme.accentText)
            }
        } else {
            HStack(spacing: 6) {
                Text(continuous ? "保持时长" : "单次时长").foregroundStyle(theme.muted)
                Spacer()
                TextField("持续时间", value: $studio.dualSlotDurationSeconds,
                          format: .number.precision(.fractionLength(1...3)))
                    .textFieldStyle(ThemedTextFieldStyle()).multilineTextAlignment(.trailing)
                    .monospacedDigit().frame(width: 72)
                Text("秒")
                Stepper("持续时间", value: $studio.dualSlotDurationSeconds, in: OledSpec.dualSlotDurationRange, step: 0.5)
                    .labelsHidden().controlSize(.small)
            }
        }
        if continuous {
            if let seconds, OledSpec.dualSlotDurationRange.contains(seconds) {
                let label = seconds.formatted(.number.precision(.fractionLength(1...3)))
                StudioChip(title: "匹配触发槽时长 · \(label) 秒", icon: "timer", compact: true) {
                    studio.dualSlotDurationSeconds = seconds
                }
            }
            Toggle("播完本轮再返回待机", isOn: $studio.dualSlotFinishCycle)
                .toggleStyle(.switch).controlSize(.small).disabled(seconds == nil)
        }
    }
}

extension OledSpec {
    static let dualSlotDurationRange = 0.5...30.0

    func dualSlotRoles(swapped: Bool) -> (idle: String, active: String)? {
        guard slots.count >= 2 else { return nil }
        return swapped ? (slots[1].id, slots[0].id) : (slots[0].id, slots[1].id)
    }

    func dualSlotMode(durationSeconds: Double, trigger: DualSlotInteractionEngine.Trigger, swapped: Bool = false,
                      options: DualSlotOptions = .init(),
                      synced: (String) -> Bool) -> DualSlotInteractionEngine.Mode? {
        guard Self.dualSlotDurationRange.contains(durationSeconds), let roles = dualSlotRoles(swapped: swapped),
              synced(roles.idle), synced(roles.active) else { return nil }
        return .dualSlot(active: roles.active, idle: roles.idle,
                         duration: .milliseconds(Int((durationSeconds * 1000).rounded())), trigger: trigger, options: options)
    }

    func dualSlotMode(duration: Int, trigger: DualSlotInteractionEngine.Trigger,
                      synced: (String) -> Bool) -> DualSlotInteractionEngine.Mode? {
        guard slots.count >= 2, (1...15).contains(duration), synced(slots[0].id), synced(slots[1].id) else { return nil }
        return .dualSlot(active: slots[1].id, idle: slots[0].id, duration: .seconds(duration), trigger: trigger)
    }
}

private struct NativePresetCard: View {
    @Environment(\.studioTheme) private var theme
    let preset: OledPresetDescriptor
    let selected: Bool
    let dotMatrix: Bool
    let animating: Bool
    let action: () -> Void
    @State private var hovered = false

    @ViewBuilder private var artwork: some View {
        if dotMatrix {
            // Matrix presets have their own expression descriptors.
            Color.black.overlay {
                Image(systemName: preset.symbol).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white).shadow(color: theme.accent, radius: 4)
            }
            .accessibilityHidden(true)
        } else {
            NativePresetArtwork(preset: preset, animating: animating)
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                artwork
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        Text("#\(preset.id)").font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.white.opacity(0.12), in: Capsule()).padding(3)
                    }
                    .clipShape(.rect(cornerRadius: 6))
                Text(preset.title).font(.system(size: 11, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(selected ? theme.accentText : theme.text)
                VStack(spacing: 0) {
                    if let subtitle = preset.subtitle {
                        Text(subtitle).foregroundStyle(theme.muted)
                            .lineLimit(selected ? 1 : 2, reservesSpace: true).minimumScaleFactor(0.85)
                    }
                    if selected || preset.subtitle == nil {
                        Text("● 正在显示").foregroundStyle(theme.accentText)
                            .opacity(selected ? 1 : 0).accessibilityHidden(!selected)
                    }
                }
                .font(.system(size: 10))
            }
            .padding(4).padding(.bottom, 2)
            .background(theme.accent.opacity(hovered ? 0.1 : 0), in: .rect(cornerRadius: 9))
            .inspectorCard(theme, selected: selected, radius: 9)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help([preset.title, preset.subtitle].compactMap { $0 }.joined(separator: " · "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct OledPreviewSurface: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let spec: OledSpec

    private var mode: String {
        if studio.isSpectrumActive { return "实时频谱" }
        if let preset = studio.previewNativePreset { return "键盘内置 #\(preset.id) · \(preset.title)" }
        return studio.previewSlotLabel ?? "素材预览"
    }

    var body: some View {
        VStack(spacing: 6) {
            Color.black
                .aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
                .frame(maxWidth: CGFloat(spec.width))
                .overlay { screen }
                .clipShape(.rect(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.16)) }
                .shadow(color: theme.accent.opacity(0.16), radius: 12, y: 3)
                .overlay(alignment: .top) {
                    Text(mode).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(.black.opacity(0.86), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.18)) }
                        .offset(y: -9)
                }
                .overlay(alignment: .bottom) {
                    if studio.previewNativePreset != nil, !studio.isSpectrumActive {
                        HStack(spacing: 4) {
                            Circle().fill(theme.accent).frame(width: 5, height: 5)
                            Text("正在键盘显示").font(.system(size: 10, weight: .medium)).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.86), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.18)) }
                        .offset(y: 9)
                    }
                }
                .accessibilityLabel("OLED 实时预览 · \(mode)")
            if let error = studio.oledPreview.error, studio.previewNativePreset == nil, !studio.isSpectrumActive {
                Text(error).font(.caption).foregroundStyle(theme.pink)
            }
        }
        .padding(.vertical, 19)
        .frame(maxWidth: .infinity)
        .background(theme.plate.opacity(0.62), in: .rect(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(theme.line) }
    }

    @ViewBuilder private var screen: some View {
        if studio.isSpectrumActive {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(studio.oledSpectrumLevels.enumerated()), id: \.offset) { bar in
                    Capsule().fill(LinearGradient(colors: [theme.pink, theme.accent], startPoint: .top, endPoint: .bottom))
                        .frame(height: max(2, Double(bar.element) * 0.78))
                }
            }
            .padding(8)
            .frame(maxHeight: .infinity, alignment: .bottom)
        } else if let preset = studio.previewNativePreset {
            NativePresetArtwork(preset: preset, large: true, animating: studio.shouldAnimateUI && !reduceMotion)
        } else if let image = studio.oledPreview.image {
            Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
        } else if studio.oledPreview.isLoading {
            ProgressView().tint(.white).controlSize(.small)
        } else {
            Text("OLED 预览").foregroundStyle(.white.opacity(0.65)).font(.caption)
        }
    }
}

private struct OledSlotCard: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let slot: String

    private var title: String {
        let label = "槽位 \(slot)"
        guard studio.dualSlotEnabled, !studio.rotation.selected, let roles = spec.dualSlotRoles(swapped: studio.dualSlotSwapped) else { return label }
        if slot == roles.idle { return label + " · 待机" }
        if slot == roles.active { return label + " · 触发" }
        return label
    }

    var body: some View {
        if let asset = studio.assignedAsset(slot) {
            let selected = studio.oledPreviewSlot == slot
            Button { studio.previewOledSlot(slot) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.trailing, studio.isOledSynced(slot) ? 49 : 24)
                        .frame(height: 21)
                    OledPoster(cache: studio.posters, asset: asset, spec: spec)
                        .overlay(alignment: .bottomLeading) { statusBadge.padding(4) }
                    Text(asset.name).lineLimit(1).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? theme.accentText : theme.text).help(asset.name)
                }
                .padding(7).inspectorCard(theme, selected: selected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览槽位 \(slot) · \(asset.name)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 3) {
                    if studio.isOledSynced(slot) {
                        slotAction("play.fill", title: "在键盘显示槽位 \(slot)") { studio.showSlot(slot) }
                            .disabled(studio.isUploading)
                    }
                    if !studio.isUploading {
                        slotAction("xmark", title: "清除槽位 \(slot) 的本地分配") { studio.unassignOledSlot(slot) }
                    }
                }
                .padding(7)
            }
        } else if studio.isPlaylistSlot(slot) {
            let stored = studio.slotAssignments[slot] == studio.mirror?.oledReceipts[slot]?.assetID
                && !studio.interruptedSlots.contains(slot)
            VStack(spacing: 5) {
                HStack(spacing: 3) {
                    Text("槽位 \(slot)").font(.system(size: 11, weight: .semibold))
                    Spacer(minLength: 0)
                    if stored {
                        slotAction("play.fill", title: "显示槽位 \(slot) 的已上传列表") { studio.showSlot(slot) }
                    }
                    slotAction("xmark", title: "清除槽位 \(slot) 的本地分配") { studio.unassignOledSlot(slot) }
                }.disabled(studio.isUploading)
                Color.black.aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 7))
                    .overlay { Image(systemName: "list.bullet.rectangle").font(.title).foregroundStyle(.white) }
                    .overlay(alignment: .bottomLeading) {
                        statusBadge.padding(4)
                    }
                Text("播放列表").font(.system(size: 11, weight: .medium))
            }
            .padding(7).inspectorCard(theme, selected: stored && studio.activeOledSlot == slot)
        } else {
            VStack(spacing: 5) {
                Text(title).font(.system(size: 11, weight: .semibold)).frame(height: 21)
                Color.clear.aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
                    .overlay {
                        Text("槽位 \(slot)").font(.system(size: 12, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(theme.text.opacity(0.06), in: Capsule())
                    }
                Text("拖入文件或点选素材").font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(theme.muted).padding(7)
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(theme.muted.opacity(0.42),
                                                               style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .contentShape(Rectangle())
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard !studio.isUploading else { return false }
                return receiveMediaDrop(providers, studio: studio, crop: .cover, slot: slot)
            }
        }
    }

    private func slotAction(_ icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold))
                .foregroundStyle(theme.text).frame(width: 21, height: 21)
                .background(theme.surface.opacity(0.9), in: Circle())
                .overlay { Circle().strokeBorder(theme.line) }
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var statusBadge: some View {
        let status = studio.oledSlotPresentation(slot)
        return badge(status.title, color: status.color(theme)).help(status.detail)
    }

    private func badge(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).foregroundStyle(.white).font(.system(size: 10, weight: .medium).monospacedDigit())
        }
        .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.78), in: Capsule())
    }
}

enum OledAssetSort: String, CaseIterable {
    case newest, oldest, nameAscending, nameDescending

    var title: String {
        switch self {
        case .newest: "最新导入"
        case .oldest: "最早导入"
        case .nameAscending: "名称升序"
        case .nameDescending: "名称降序"
        }
    }

    func sorted(_ assets: [OledAssetSummary]) -> [OledAssetSummary] {
        assets.sorted { lhs, rhs in
            switch self {
            case .newest, .oldest:
                guard let left = lhs.importedAt else { return false }
                guard let right = rhs.importedAt else { return true }
                return self == .newest ? left > right : left < right
            case .nameAscending, .nameDescending:
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == (self == .nameAscending ? .orderedAscending : .orderedDescending)
            }
        }
    }
}

@MainActor
func chooseOledMedia(studio: StudioModel, crop: OledCropMode = .cover, packagesOnly: Bool = false) {
    guard let window = NSApp.keyWindow else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = !packagesOnly
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = packagesOnly ? [.oledPackage] : UTType.oledMedia + [.folder]
    panel.prompt = "导入"
    if !packagesOnly { panel.message = "选择文件或文件夹，自动扫描子文件夹" }
    let device = studio.selection
    Task {
        guard await panel.beginSheetModal(for: window) == .OK, device == studio.selection else { return }
        studio.importMedia(panel.urls, crop: crop)
    }
}

struct OledAssetGrid: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    var expanded = false
    var onEditAsset: ((String) -> Void)? = nil
    @AppStorage("luthier.oledAssetSort") private var sort = OledAssetSort.newest
    @AppStorage("luthier.oledPlayAll") private var playAll = false
    @State private var targetDrop = false
    @State private var crop = OledCropMode.cover
    @State private var showCleanup = false
    @State private var renameID: String?
    @State private var title = ""
    @State private var query = ""
    @State private var preview: OledAssetSummary?

    var body: some View {
        let items = studio.displayAssets
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = keyword.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(keyword) }
        let selectedID = studio.oledPreviewSlot == nil ? studio.selectedOledAsset?.id : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionTitle(title: "素材库", icon: "photo.on.rectangle")
                Spacer()
                if expanded {
                    TextField("搜索素材", text: $query).textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320).accessibilityIdentifier("oled-assets-search")
                    if !query.isEmpty {
                        Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                if spec.kind == .dotMatrix {
                    ThemedSelectMenu("缩放", options: OledCropMode.allCases, selection: $crop, compact: true) {
                        $0.fitTitle
                    }
                    .help("导入时的缩放方式")
                }
                StudioChip(title: "去重", compact: true) { showCleanup = true }
                    .disabled(!studio.canCleanDuplicates || items.isEmpty)
                    .help("检查当前素材库，清理完整帧、时长和编辑参数相同的副本")
                Menu {
                    Button("导入文件或文件夹…") { chooseOledMedia(studio: studio, crop: crop) }
                    Button("导入素材包…") { chooseOledMedia(studio: studio, crop: crop, packagesOnly: true) }
                } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .fixedSize().disabled(studio.importMediaTask != nil)
                .help("也可以将文件或文件夹拖入素材库")
                Button("导出素材包", systemImage: "square.and.arrow.up") { studio.exportOledPackage() }
                    .fixedSize().disabled(studio.assets.isEmpty)
                    .help("导出完整素材库，不包含设备状态")
            }
            if studio.importMediaTask != nil { OledImportProgress(studio: studio) }
            if items.isEmpty {
                Button { chooseOledMedia(studio: studio, crop: crop) } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.plus").font(.title2).foregroundStyle(theme.accent)
                        Text("拖入文件或文件夹\n支持图片、GIF、APNG、MP4、MOV、M4V、WebM 或 .luthier-oled 素材包")
                            .font(.caption).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(theme.muted.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(studio.importMediaTask != nil)
            } else {
                HStack {
                    ThemedSelectMenu("素材排序", options: OledAssetSort.allCases, selection: $sort,
                                     icon: "arrow.up.arrow.down", compact: true) { $0.title }
                    Spacer(minLength: 0)
                    Toggle("缩略图动画", isOn: $playAll)
                        .toggleStyle(.switch).controlSize(.small).font(.caption)
                        .help("仅播放素材卡片动画，不影响主预览和键盘")
                }
            }
            if !items.isEmpty, visible.isEmpty {
                ContentUnavailableView("没有匹配的素材", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            LazyVGrid(columns: expanded ? [GridItem(.adaptive(minimum: 172), spacing: 12)]
                      : [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 10) {
                ForEach(sort.sorted(visible)) { asset in
                    OledAssetCard(studio: studio, spec: spec, asset: asset, selected: !expanded && selectedID == asset.id,
                                  playAll: playAll, onPreview: {
                        if expanded { preview = asset }
                        else { studio.previewOledAsset(asset.id) }
                    }, onEdit: onEditAsset.map { edit in { edit(asset.id) } }) {
                        title = asset.name
                        renameID = asset.id
                    }
                }
            }
        }
        .overlay {
            if targetDrop {
                RoundedRectangle(cornerRadius: 12).fill(theme.surface.opacity(0.85))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 4])) }
                    .overlay { Label("松开以导入素材", systemImage: "plus.circle.fill") }.allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targetDrop) { providers in
            receiveMediaDrop(providers, studio: studio, crop: crop)
        }
        .alert("重命名素材", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } }),
               presenting: renameID) { id in
            TextField("素材名称", text: $title)
            Button("取消", role: .cancel) {}
            Button("保存") { studio.renameAsset(id, to: title) }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .sheet(isPresented: $showCleanup) { OledDuplicateCleanup(studio: studio) }
        .sheet(item: $preview) { asset in
            OledLibraryPreview(studio: studio, asset: asset, spec: spec)
        }
    }
}

private struct OledLibraryPreview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let asset: OledAssetSummary
    let spec: OledSpec
    @State private var playing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StudioSectionTitle(title: asset.name, icon: "photo.on.rectangle").lineLimit(1)
                Spacer()
                ThemedSecondaryButton("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            OledAssetCover(studio: studio, asset: asset, spec: spec, animating: playing && !reduceMotion)
            HStack {
                Label("仅本机预览，不改变槽位", systemImage: "eye").font(.caption).foregroundStyle(theme.muted)
                Spacer()
                if asset.frameCount > 1, !reduceMotion {
                    Button(playing ? "暂停预览" : "播放预览") { playing.toggle() }
                }
            }
        }
        .padding(18).frame(width: 430).background(theme.surface)
    }
}

/// A single presentation host shared by the regular library and the expanded matrix.
struct OledMediaImportSheets: ViewModifier {
    let studio: StudioModel

    func body(content: Content) -> some View {
        @Bindable var folder = studio.folderImport
        @Bindable var video = studio.videoImport
        content
            .sheet(item: $folder.batch, onDismiss: folder.dismissed) { batch in
                OledFolderImportSheet(batch: batch, confirm: folder.confirm)
            }
            .sheet(item: $video.batch, onDismiss: video.dismissed) { batch in
                OledVideoImportSheet(batch: batch) { video.confirm(($0, $1)) }
            }
    }
}

private struct OledImportProgress: View {
    let studio: StudioModel

    var body: some View {
        HStack {
            ProgressView().controlSize(.small)
            Text(studio.importProgress ?? "正在准备…").font(.caption).monospacedDigit()
            Spacer()
            StudioChip(title: "取消", compact: true) { studio.importMediaTask?.cancel() }
        }
    }
}

@MainActor
private func receiveMediaDrop(_ providers: [NSItemProvider], studio: StudioModel, crop: OledCropMode,
                              slot: String? = nil) -> Bool {
    guard !providers.isEmpty else { return false }
    let device = studio.selection
    Task {
        var urls: [URL] = []
        for provider in providers {
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                urls.append(url)
            }
        }
        if device == studio.selection && !urls.isEmpty { studio.importMedia(urls, crop: crop, assigning: slot) }
    }
    return true
}

private struct OledAssetCard: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let spec: OledSpec
    let asset: OledAssetSummary
    let selected: Bool
    let playAll: Bool
    let onPreview: () -> Void
    let onEdit: (() -> Void)?
    let rename: () -> Void

    @ViewBuilder private var actions: some View {
        if let onEdit {
            Button("在屏幕工作区编辑", systemImage: "slider.horizontal.3", action: onEdit)
        } else if spec.kind != .dotMatrix {
            Button("精修编辑", systemImage: "slider.horizontal.3") {
                studio.previewOledAsset(asset.id)
                studio.showOledProEditor = true
            }
        }
        Button("导出 PNG/GIF…", systemImage: "photo") { studio.exportOledMedia(asset, spec: spec) }
        Button("导出素材包…", systemImage: "shippingbox") { studio.exportOledPackage(asset) }
        Divider()
        Button("重命名", systemImage: "pencil", action: rename)
        Button("删除", systemImage: "trash", role: .destructive) { studio.deleteAsset(asset.id) }
            .disabled(studio.isUploading)
    }

    var body: some View {
        let steps = asset.timeline(for: spec)
        let durationMs = steps.reduce(0) { $0 + $1.delayMs }
        let animating = steps.count > 1 && playAll && studio.shouldAnimateUI && !reduceMotion
        VStack(spacing: 7) {
            Button(action: onPreview) {
                VStack(alignment: .leading, spacing: 4) {
                    OledAssetCover(studio: studio, asset: asset, spec: spec, animating: animating)
                        .overlay(alignment: .bottomLeading) {
                            if steps.count > 1 {
                                Text("\(steps.count) 帧")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.black.opacity(0.76), in: Capsule()).padding(4)
                            }
                        }
                    Text(asset.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(selected ? theme.accentText : theme.text).help(asset.name)
                    Text(steps.count > 1 ? String(format: "%.1fs", Double(durationMs) / 1000) : "静态图片")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(theme.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                Menu { actions } label: {
                    Image(systemName: "ellipsis").frame(width: 23, height: 21).foregroundStyle(.white)
                        .background(.black.opacity(0.65), in: Capsule())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(4)
                .accessibilityLabel("素材操作")
            }
            if !spec.slots.isEmpty, studio.capability((any OledSlots).self) != nil {
                Button {
                    studio.oledPlaylist.assetIDs.append(asset.id)
                } label: {
                    Label("加入播放列表", systemImage: "plus")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accentText)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .background(theme.accent.opacity(0.12), in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).disabled(studio.isUploading || studio.displayPreferenceKey == nil)
                HStack(spacing: 4) {
                    ForEach(spec.slots, id: \.id) { slot in
                        let assigned = studio.assignedAsset(slot.id)?.id == asset.id
                        Button {
                            if !assigned { studio.assignAsset(asset.id, to: slot.id) }
                            studio.previewOledSlot(slot.id)
                        } label: {
                            Text((assigned ? "已分配 " : "分配到 ") + slot.id)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(assigned ? theme.accentText : theme.text)
                                .frame(maxWidth: .infinity, minHeight: 25)
                                .background((assigned ? theme.accent : theme.surface).opacity(assigned ? 0.14 : 0.75), in: Capsule())
                                .overlay { Capsule().strokeBorder(assigned ? theme.accent.opacity(0.6) : theme.line) }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).disabled(studio.isUploading)
                        .accessibilityLabel(assigned ? "预览槽位 \(slot.id)" : "分配到槽位 \(slot.id)")
                        .help("只更改本地分配；在屏幕工作区同步到键盘")
                        .accessibilityAddTraits(assigned ? .isSelected : [])
                    }
                }
            }
        }
        .padding(7).inspectorCard(theme, selected: selected)
        .contextMenu { actions }
    }
}

private struct OledAssetCover: View {
    let studio: StudioModel
    let asset: OledAssetSummary
    let spec: OledSpec
    let animating: Bool
    @State private var image: CGImage?

    private struct Playback: Equatable {
        let asset: OledAssetSummary
        let spec: OledSpec
    }

    var body: some View {
        let playback = animating ? Playback(asset: asset, spec: spec) : nil
        OledPoster(cache: studio.posters, asset: asset, spec: spec)
            .overlay {
                if animating, let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
                        .clipShape(.rect(cornerRadius: 7))
                }
            }
            .task(id: playback, priority: .utility) {
                image = nil
                guard playback != nil else { return }
                let steps = asset.timeline(for: spec)
                guard steps.count > 1 else { return }
                var deadline = ContinuousClock.now
                do {
                    while !Task.isCancelled {
                        for step in steps {
                            let frame = try await studio.renderer.frame(asset, index: step.sourceIndex, spec: spec)
                            try Task.checkCancellation()
                            image = frame.image
                            deadline = max(.now, deadline.advanced(by: .milliseconds(step.delayMs)))
                            try await Task.sleep(until: deadline, clock: .continuous)
                        }
                    }
                } catch {
                    if !Task.isCancelled { image = nil }
                }
            }
    }
}

struct OledSyncSelection {
    private(set) var pending: [String]
    private(set) var selected: Set<String>

    init(_ pending: [String]) {
        self.pending = pending
        selected = Set(pending)
    }

    mutating func update(_ slots: [String]) {
        selected.formIntersection(slots)
        selected.formUnion(Set(slots).subtracting(pending))
        if selected.isEmpty { selected = Set(slots) }
        pending = slots
    }

    mutating func toggle(_ id: String) {
        guard pending.contains(id) else { return }
        if selected.contains(id) {
            if selected.count > 1 { selected.remove(id) }
        } else {
            selected.insert(id)
        }
    }

    var title: String {
        if selected.isEmpty { return "请选择要同步的槽位" }
        let slots = pending.filter(selected.contains).map { "槽位 \($0)" }.joined(separator: " + ")
        return selected.count > 1 ? "一键同步\(slots)" : "同步\(slots) 到键盘"
    }
}

struct OledSyncFooter: View {
    @State private var selection = OledSyncSelection([])
    @State private var showAfterSync = true
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        let slots = studio.actionableOledSlots.filter { !studio.interruptedSlots.contains($0) }
        Group {
            if studio.isUploading {
                uploadBar
            } else if !slots.isEmpty || !studio.interruptedSlots.isEmpty {
                VStack(spacing: 9) {
                    ForEach(studio.interruptedSlots.sorted(), id: \.self) { id in
                        OledRecoveryRow(studio: studio, slot: id).id(studio.selection)
                    }
                    if !slots.isEmpty {
                        OledPendingSyncBar(studio: studio, selection: $selection, showAfterSync: $showAfterSync)
                    }
                }
            }
        }
        .padding(12).background(theme.surface.opacity(0.92))
        .overlay(alignment: .top) { theme.line.frame(height: 1) }
        .onChange(of: slots, initial: true) { selection.update(slots) }
        .onChange(of: studio.selection) { selection = OledSyncSelection(slots) }
    }

    private var uploadBar: some View {
        let active = studio.syncJob?.items.first { if case .uploading = $0.state { true } else { false } }
        let next = studio.syncJob?.items.first { $0.state == .pending }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                if let active, case let .uploading(progress, eta) = active.state {
                    HStack {
                        Text("槽位 \(active.id)").fontWeight(.semibold)
                        Spacer(minLength: 4)
                        Text("\(Int(progress.fraction * 100))%" + (eta.map { " · 约 \(Int(ceil($0))) 秒" } ?? ""))
                    }
                    ProgressView(value: progress.fraction).progressViewStyle(.linear).tint(theme.accent)
                } else {
                    Text(next.map { "准备同步槽位 \($0.id)" } ?? "正在更新同步状态")
                    ProgressView().progressViewStyle(.linear).tint(theme.accent)
                }
            }
            .font(.caption.monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading)
            ThemedSecondaryButton("取消同步", icon: "xmark") { studio.cancelUpload() }.fixedSize()
        }
    }
}

private struct OledRecoveryRow: View {
    let studio: StudioModel
    let slot: String
    @State private var confirmingReset = false

    var body: some View {
        let asset = studio.assignedAsset(slot)
        VStack(alignment: .leading, spacing: 7) {
            Label("槽位 \(slot) 上传中断", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.semibold)).foregroundStyle(.orange)
            Text(asset.map { "将从头重传「\($0.name)」" } ?? (studio.isPlaylistSlot(slot)
                 ? "在「屏幕播放」中选择此槽位，重新同步播放列表。" : "请先分配素材，或将槽位重置为黑屏。"))
                .font(.caption).lineLimit(2)
            HStack {
                ThemedSecondaryButton("重置为黑屏…") { confirmingReset = true }
                ThemedPrimaryButton("重传槽位 \(slot)", icon: "arrow.clockwise", fullWidth: true) {
                    if let asset { studio.syncOledSlots([(slot, asset)]) }
                }
                .disabled(asset == nil)
            }
            .disabled(!studio.canWriteHardware)
        }
        .confirmationDialog("将键盘槽位 \(slot) 重置为黑屏？", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("覆盖槽位 \(slot)", role: .destructive) { studio.resetInterruptedSlot(slot) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将写入一帧黑色画面，覆盖该槽位的动画。保留本地素材和分配，不会自动写入闪存。")
        }
    }
}

private struct OledPendingSyncBar: View {
    let studio: StudioModel
    @Binding var selection: OledSyncSelection
    @Binding var showAfterSync: Bool

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                ForEach(selection.pending, id: \.self) { id in
                    let selected = selection.selected.contains(id)
                    StudioChip(title: "槽位 \(id) · 待同步", icon: selected ? "checkmark.circle.fill" : "circle",
                               selected: selected, compact: true) { selection.toggle(id) }
                }
                Spacer(minLength: 0)
            }
            Toggle("同步后立即显示", isOn: $showAfterSync)
                .font(.caption).toggleStyle(.switch).controlSize(.mini)
            if !studio.demo, studio.template?.oled?.kind == .oled {
                Text("上传期间键灯可能持续闪烁，屏幕播放可能暂停。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ThemedPrimaryButton(selection.title,
                                icon: "arrow.up.circle", fullWidth: true) {
                let queue = selection.pending.compactMap { id -> (String, OledAssetSummary)? in
                    guard selection.selected.contains(id), let asset = studio.assignedAsset(id) else { return nil }
                    return (id, asset)
                }
                studio.syncOledSlots(queue, showAfterSync: showAfterSync)
            }
            .disabled(studio.busy || selection.selected.isEmpty)
        }
    }
}
