import AppKit
import Carbon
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
    @Environment(\.studioWorkspaceVisible) private var workspaceVisible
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
                             playing: player.playing, seek: player.seekID, active: workspaceVisible && studio.shouldAnimateUI)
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
    @State private var timedReplacementExpanded = true

    private var supportsSlots: Bool { studio.capability((any OledSlots).self) != nil }
    private var hasEvents: Bool { studio.capability((any KeyEventSource).self) != nil }

    var body: some View {
        if supportsSlots && !spec.slots.isEmpty {
            if studio.matrixSlots != nil {
                ThemedCollapsibleSection("定时换片", icon: "timer",
                                         status: studio.matrixRotationSettings == nil ? nil : "已开启",
                                         active: studio.matrixRotationSettings != nil,
                                         isExpanded: $timedReplacementExpanded) {
                    OledTimedReplacement(studio: studio)
                }
            } else {
                OledPlaybackSection(studio: studio, spec: spec).id(studio.selection)
            }
        }
        if supportsSlots, let roles = spec.dualSlotRoles(swapped: studio.dualSlotSwapped) {
            ThemedCollapsibleSection("触发与显示", icon: "bolt",
                                     status: studio.isRotating ? "交替显示中" : studio.isInteractionActive ? "触发已开启" : nil,
                                     active: studio.isRotating || studio.isInteractionActive) {
                OledInteractionControls(studio: studio, spec: spec, idle: roles.idle, active: roles.active)
            }
        }
        if supportsSlots && !spec.slots.isEmpty && studio.matrixSlots == nil {
            InspectorSection("当前动画", icon: "rectangle.split.2x1") {
                VStack(spacing: 6) {
                    ForEach(spec.slots, id: \.id) { slot in
                        OledCurrentSlotRow(studio: studio, spec: spec, slot: slot.id)
                    }
                }
            }
        }
        if supportsSlots && spec.nativePresets > 0 {
            ThemedCollapsibleSection("内置动画", icon: "sparkles.tv") {
                Text("点按在键盘上显示，不改变自定义槽位")
                    .font(.caption).foregroundStyle(theme.muted)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 8) {
                    ForEach(0..<spec.nativePresets, id: \.self) { index in
                        NativePresetCard(preset: spec.presetDescriptor(at: index), selected: studio.showingNative(index),
                                         dotMatrix: spec.kind == .dotMatrix, animating: false) {
                            studio.showNative(UInt8(index))
                        }
                    }
                }
                .disabled(!studio.canWriteHardware)
            }
        }
        if spec.kind == .dotMatrix {
            pixelCanvas
        } else {
            ThemedCollapsibleSection("本机预览", icon: "eye") {
                OledPreviewSurface(studio: studio, spec: spec).transaction { $0.animation = nil }
                if let spectrum = studio.capability((any OledSpectrum).self), hasEvents {
                    Button(studio.isSpectrumActive ? "结束实时频谱" : "实时频谱", systemImage: "waveform") {
                        studio.setInteraction(studio.isSpectrumActive ? nil : .spectrum(style: spectrum.defaultStyle))
                    }
                    .oledToolButton().disabled(studio.isUploading)
                }
            }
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

    @ViewBuilder private var pixelCanvas: some View {
        if let preset = studio.previewNativePreset {
            Text("键盘正在显示「\(preset.title)」").font(.caption).foregroundStyle(theme.muted)
            Button("打开本地画板", systemImage: "pencil") {
                if let first = studio.displayAssets.first { studio.previewOledAsset(first.id) }
                else { studio.createPixelAsset() }
            }
            .oledToolButton()
        } else {
            PixelEditorView(studio: studio, spec: spec).disabled(studio.isUploading)
        }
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
                $0 ? "交替显示" : "按键触发"
            }
            .accessibilityLabel("切换已同步画面的方式")
            .disabled(studio.busy || studio.isUploading)
            HStack {
                Text(studio.isRotating ? "正在显示 · \(studio.activeOledSlot.map(studio.playbackRoleTitle) ?? "…")" :
                     studio.isInteractionActive ? "运行中" : "自动启用")
                Spacer()
                Toggle(studio.rotation.selected ? "交替显示" : "按键触发",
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
                let pending = [idle, active].filter { !studio.isOledSynced($0) }.map(studio.playbackRoleTitle).joined(separator: "、")
                Text("待同步：\(pending)" + (studio.dualSlotEnabled ? " · 同步后自动开启" : ""))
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
                        $0 ? "随机选画面" : "轮流显示"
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
                Text(studio.rotation.random ? "在待机和触发之间随机选择；选到当前画面就继续。不会上传新内容。" :
                     "在待机和触发之间轮流显示。不会上传新内容；要更新素材请用定时换片。")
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
                    Text("待机 → 触发 → 待机").lineLimit(1)
                    Spacer()
                    StudioChip(title: "互换", icon: "arrow.left.arrow.right", compact: true) {
                        studio.dualSlotSwapped.toggle()
                    }
                    .accessibilityLabel("互换待机与触发画面")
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
            Text("固件无播完回执，轮次时长按触发画面的同步记录与校准推算。")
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
                StudioChip(title: "匹配触发动画时长 · \(label) 秒", icon: "timer", compact: true) {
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

private struct OledCurrentSlotRow: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let slot: String
    @State private var dropTarget = false
    @State private var confirmingUnassign = false

    private var slotLabel: String {
        guard studio.dualSlotEnabled, !studio.rotation.selected,
              let roles = spec.dualSlotRoles(swapped: studio.dualSlotSwapped) else { return "槽 " + slot }
        if slot == roles.idle { return "槽 \(slot) · 待机" }
        if slot == roles.active { return "槽 \(slot) · 触发" }
        return "槽 " + slot
    }

    var body: some View {
        let state = studio.oledSlotPresentation(slot)
        let name = studio.oledSlotAssetName(slot)
        let assigned = studio.slotAssignments[slot] != nil
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(slotLabel).font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                if studio.assignedAsset(slot) != nil {
                    Button { studio.previewOledSlot(slot) } label: {
                        Text(name).font(.callout.weight(.medium)).lineLimit(1)
                            .foregroundStyle(studio.oledPreviewSlot == slot ? theme.accentText : theme.text)
                    }
                    .buttonStyle(.plain).help("在本机预览「\(name)」").accessibilityLabel("预览槽 \(slot) · \(name)")
                    .accessibilityAddTraits(studio.oledPreviewSlot == slot ? .isSelected : [])
                } else {
                    Text(name).font(.caption).lineLimit(1).help(name)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if state != .unassigned { OledSlotStatusLabel(status: state) }
            if state == .synced || state == .previousPlaylist {
                Button("显示槽 \(slot)", systemImage: "play.fill") { studio.showSlot(slot) }
                    .labelStyle(.iconOnly).oledToolButton(.icon)
                    .help("在键盘显示槽 \(slot)，不替换素材").disabled(!studio.canWriteHardware)
            }
            if assigned {
                Menu {
                    Button("清除本地分配…", role: .destructive) { confirmingUnassign = true }
                        .disabled(studio.isUploading || state == .interrupted)
                } label: {
                    OledToolMenuLabel(title: "槽 \(slot) 的操作", icon: "ellipsis", iconOnly: true)
                }
                .oledToolMenu()
            }
        }
        .padding(7).inspectorCard(theme, selected: dropTarget || studio.activeOledSlot == slot)
        .help("将素材拖到此行可分配到槽 \(slot)")
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            guard !studio.isUploading else { return false }
            return receiveMediaDrop(providers, studio: studio, crop: .cover, slot: slot)
        }
        .confirmationDialog("清除槽 \(slot) 的本地分配？", isPresented: $confirmingUnassign, titleVisibility: .visible) {
            Button("清除本地分配", role: .destructive) { studio.unassignOledSlot(slot) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不会删除素材或清空键盘上现有内容。")
        }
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
    panel.prompt = "继续"
    if !packagesOnly { panel.message = "选择文件或文件夹，扫描后确认导入。" }
    let device = studio.selection
    Task {
        guard await panel.beginSheetModal(for: window) == .OK, device == studio.selection else { return }
        studio.importMedia(panel.urls, crop: crop, reviewFiles: true)
    }
}

struct OledAssetGrid: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let spec: OledSpec
    var expanded = false
    var onEditAsset: ((String) -> Void)? = nil
    @AppStorage("luthier.oledAssetSort") private var sort = OledAssetSort.newest
    @AppStorage("luthier.oledAutoplayPreviews") private var autoplayPreviews = false
    @State private var hoverID: String?
    @AppStorage("luthier.oledPixelImportCrop") private var pixelCrop = OledCropMode.cover
    private var crop: OledCropMode { spec.kind == .dotMatrix ? pixelCrop : .cover }
    @State private var showCleanup = false
    @State private var renameID: String?
    @State private var title = ""
    @State private var query = ""
    @State private var preview: OledAssetSummary?
    @State private var selection = OledLibrarySelection<String>()
    @State private var pendingDelete: [OledAssetSummary] = []
    @State private var manualPair: OledAssetPair?
    @State private var suggestionScope = Set<String>()
    @State private var originalsOnly = false
    @State private var pairEdit: OledAssetPair?
    @State private var pendingUnpair: [OledAssetPair] = []
    private var groupedGallery: Bool { expanded && studio.matrixSlots != nil }

    private func pairKey(_ pair: OledAssetPair) -> String { "pair:\(pair.id.uuidString)" }
    @FocusState private var searchFocused: Bool

    var body: some View {
        let items = studio.displayAssets
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs = groupedGallery && !originalsOnly ? studio.oledAssetPairs : []
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let covers = Set(pairs.flatMap { [$0.a, $0.b] })
        let visible = sort.sorted(items.filter {
            !covers.contains($0.id) && OledRotationRosterFilter.matches(keyword, names: [$0.name])
        })
        let visiblePairs = pairs.filter {
            OledRotationRosterFilter.matches(keyword, names: [$0.name, byID[$0.a]?.name ?? "", byID[$0.b]?.name ?? ""])
        }
        let ids = visiblePairs.map(pairKey) + visible.map(\.id)
        let current = selection.restricted(to: Set(ids))
        let index = Set(current.ids)
        let chosenPairs = visiblePairs.filter { index.contains(pairKey($0)) }
        let singles = current.restricted(to: Set(visible.map(\.id)))
        VStack(alignment: .leading, spacing: 10) {
            toolbar(visibleCount: ids.count, count: pairs.count + items.count - items.filter { covers.contains($0.id) }.count)
            if studio.importMediaTask != nil { OledImportProgress(studio: studio) }
            if items.isEmpty && pairs.isEmpty {
                emptyLibrary
            } else if ids.isEmpty {
                ContentUnavailableView("没有匹配的素材", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if groupedGallery {
                    if !current.ids.isEmpty { gallerySelection(singles.ids, pairs: chosenPairs, count: current.ids.count) }
                } else {
                    selectionBar(ids: ids, current: current)
                }
                HStack(alignment: .top, spacing: 12) {
                    OledPreviewViewport(keys: autoplayPreviews ? ids : [], autoplay: autoplayPreviews) { space, height, autoplayIDs in
                        cards(visible, pairs: visiblePairs, assets: byID, ids: ids, current: current,
                              space: space, height: height, autoplayIDs: autoplayIDs)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if groupedGallery, let id = current.ids.first, current.ids.count == 1 {
                        Divider()
                        ScrollView {
                            if let row = chosenPairs.first {
                                pairInspector(row, assets: byID)
                            } else if let asset = byID[id] {
                                singleInspector(asset)
                            }
                        }.frame(width: 254)
                    }
                }
            }
        }
        .disabled(studio.deletingAssetsTask != nil)
        .onChange(of: ids) { _, ids in selection.retain(Set(ids)); hoverID = nil }
        .onDisappear { hoverID = nil }
        .background {
            if expanded {
                WindowKeyMonitor { event in shortcut(event, visible: visible, pairs: visiblePairs, ids: ids, current: current) }
            }
        }
        .modifier(OledMediaDropTarget(studio: studio, nested: expanded))
        .alert("重命名素材", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } }),
               presenting: renameID) { id in
            TextField("素材名称", text: $title)
            Button("取消", role: .cancel) {}
            Button("保存") { studio.renameAsset(id, to: title) }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("删除 \(pendingDelete.count) 个本地素材？",
               isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } }),
               presenting: pendingDelete) { targets in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                studio.deleteAssets(Set(targets.map(\.id)).intersection(ids))
            }.disabled(!studio.canDeleteAssets)
        } message: { targets in
            Text(deletionSummary(targets))
        }
        .alert("拆散 \(pendingUnpair.count) 组配对？",
               isPresented: Binding(get: { !pendingUnpair.isEmpty }, set: { if !$0 { pendingUnpair = [] } }),
               presenting: pendingUnpair) { pending in
            Button("拆散配对", role: .destructive) {
                let ids = Set(pending.map(\.id))
                guard !studio.isUploading, !ids.contains(where: studio.pairDefinitionLocked) else { return }
                studio.oledAssetPairs.removeAll { ids.contains($0.id) }
                pendingUnpair = []
            }
            Button("取消", role: .cancel) { pendingUnpair = [] }
        } message: { _ in Text("只拆配对关系；本地素材和键盘上的画面都保留。") }
        .sheet(item: $pairEdit) { row in
            let exists = studio.oledAssetPairs.contains { $0.id == row.id }
            OledPairEditor(initial: row, assets: studio.displayAssets, existing: studio.oledAssetPairs,
                           isNew: !exists, cancel: { pairEdit = nil }) { updated in
                let available = Set(studio.displayAssets.map(\.id))
                guard !studio.isUploading, studio.deletingAssetsTask == nil,
                      available.contains(updated.a), available.contains(updated.b),
                      !studio.pairDefinitionLocked(updated.id) else { return }
                if let i = studio.oledAssetPairs.firstIndex(where: { $0.id == updated.id }) {
                    studio.oledAssetPairs[i] = updated
                } else if !exists {
                    _ = studio.addMatrixPairs([updated])
                }
                pairEdit = nil
            }.padding(18).frame(width: 620)
        }
        .sheet(isPresented: $showCleanup) { OledDuplicateCleanup(studio: studio) }
        .sheet(item: $preview) { asset in OledLibraryPreview(studio: studio, asset: asset, spec: spec) }
        .sheet(item: $manualPair) { row in OledManualPairSheet(studio: studio, spec: spec, row: row) }
        .sheet(isPresented: Binding(get: { !suggestionScope.isEmpty }, set: { if !$0 { suggestionScope = [] } })) {
            OledPairSuggestionsSheet(studio: studio, scope: suggestionScope)
        }
    }

    private func toolbar(visibleCount: Int, count: Int) -> some View {
        HStack(spacing: 10) {
            if expanded {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(theme.muted)
                    TextField(groupedGallery ? "搜索动画或配对" : "搜索素材", text: $query).textFieldStyle(.plain).focused($searchFocused)
                        .accessibilityIdentifier("oled-assets-search")
                    if !query.isEmpty {
                        Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).frame(minHeight: 28).inspectorCard(theme, radius: 7)
                .frame(maxWidth: 410)
                Text(visibleCount == count ? "\(count) 项" : "\(visibleCount) / \(count) 项")
                    .font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                Spacer(minLength: 0)
            } else {
                StudioSectionTitle(title: "素材库", icon: "photo.on.rectangle")
                Spacer()
            }
            if spec.kind == .dotMatrix {
                Menu {
                    Picker("缩放", selection: $pixelCrop) {
                        ForEach(OledCropMode.allCases, id: \.self) { Text($0.fitTitle).tag($0) }
                    }
                } label: { OledToolMenuLabel(title: crop.fitTitle, icon: "crop") }
                .oledToolMenu().help("导入时的缩放方式")
            }
            Menu {
                Button("导入文件或文件夹…") { chooseOledMedia(studio: studio, crop: crop) }
                Button("导入素材包…") { chooseOledMedia(studio: studio, crop: crop, packagesOnly: true) }
            } label: { OledToolMenuLabel(title: "导入", icon: "square.and.arrow.down") }
            .oledToolMenu().disabled(studio.importMediaTask != nil)
            .help("也可以将文件或文件夹拖入素材库")
            Menu {
                if groupedGallery {
                    Toggle("查看所有单段原件", isOn: $originalsOnly)
                    Toggle("自动预览", isOn: $autoplayPreviews)
                    Picker("排序", selection: $sort) {
                        ForEach(OledAssetSort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Divider()
                    Button("新建配对…") { pairEdit = .init(name: "", a: "", b: "") }.disabled(studio.displayAssets.isEmpty)
                    Button("查找配对建议…") { suggestionScope = Set(studio.displayAssets.map(\.id)) }
                        .disabled(studio.displayAssets.isEmpty)
                    Button("导出所有配对…") { studio.exportMatrixPackage(studio.oledAssetPairs) }
                        .disabled(studio.oledAssetPairs.isEmpty)
                }
                Button("导出完整素材库…") { studio.exportOledPackage() }.disabled(studio.assets.isEmpty)
                Button("检查重复素材…") { showCleanup = true }.disabled(!studio.canCleanDuplicates || count == 0)
            } label: { OledToolMenuLabel(title: "更多", icon: "ellipsis") }
            .oledToolMenu()
        }
    }

    private func selectionBar(ids: [String], current: OledLibrarySelection<String>) -> some View {
        let chosen = current.ids
        return HStack(spacing: 8) {
            Button(chosen.count == ids.count ? "清除选择" : "全选素材", systemImage: "checkmark.circle") {
                searchFocused = false
                selection.selectAll(chosen.count == ids.count ? [] : ids)
            }
            .oledToolButton().help("⌘A 只选中当前搜索结果")
            .accessibilityIdentifier("oled-assets-select-all")
            Text(chosen.isEmpty ? "⌘ 多选 · ⇧ 连选 · 空格预览" : "已选 \(chosen.count) 项")
                .font(.caption).foregroundStyle(theme.muted)
            if !chosen.isEmpty {
                if chosen.count >= 2, studio.matrixSlots != nil {
                    Button(chosen.count == 2 ? "新建配对…" : "匹配所选…", systemImage: "rectangle.split.2x1") {
                        pair(chosen)
                    }.oledToolButton(.primary).disabled(studio.importMediaTask != nil)
                }
                Button("导出所选", systemImage: "square.and.arrow.up") { studio.exportSelectedAssets(Set(chosen)) }
                    .oledToolButton()
                Button("删除所选…", systemImage: "trash", role: .destructive) { confirmDeletion(chosen) }
                    .oledToolButton().disabled(!studio.canDeleteAssets)
                    .accessibilityIdentifier("oled-assets-delete")
            }
            Spacer(minLength: 0)
            Menu {
                Picker("素材排序", selection: $sort) {
                    ForEach(OledAssetSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: { OledToolMenuLabel(title: sort.title, icon: "arrow.up.arrow.down") }
            .oledToolMenu().accessibilityLabel("素材排序")
            if !expanded { OledPreviewAutoplayToggle(enabled: $autoplayPreviews) }
        }
    }

    private func cards(_ visible: [OledAssetSummary], pairs: [OledAssetPair], assets: [String: OledAssetSummary],
                       ids: [String], current: OledLibrarySelection<String>, space: UUID, height: CGFloat, autoplayIDs: Set<String>) -> some View {
        let selected = Set(current.ids)
        let canPair = studio.matrixSlots != nil
        let hasSlots = !spec.slots.isEmpty && studio.capability((any OledSlots).self) != nil
        let assignments = studio.slotAssignments
        let canPlay = preview == nil && manualPair == nil && suggestionScope.isEmpty
            && studio.importMediaTask == nil && !studio.isUploading
            && renameID == nil && pendingDelete.isEmpty && !showCleanup
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 10) {
            ForEach(pairs) { row in
                pairTile(row, assets: assets, ids: ids, selection: current, autoplayIDs: autoplayIDs, allowed: canPlay)
                    .oledPreviewVisibility(pairKey(row), space: space, height: height, track: autoplayPreviews)
                    .onHover { hovered(pairKey(row), $0) }
            }
            ForEach(visible) { asset in
                let targets = selected.contains(asset.id) ? current.ids.filter { assets[$0] != nil } : [asset.id]
                OledAssetCard(studio: studio, spec: spec, asset: asset, selected: selected.contains(asset.id),
                              playing: canPlay && (autoplayPreviews ? autoplayIDs.contains(asset.id) : hoverID == asset.id), hasSlots: hasSlots, assignments: assignments,
                              targets: targets, canPair: canPair, onSelect: {
                    searchFocused = false
                    let flags = NSEvent.modifierFlags
                    selection.click(asset.id, visible: ids, toggle: flags.contains(.command), range: flags.contains(.shift))
                }, onPreview: {
                    hoverID = nil
                    if expanded { preview = asset } else { studio.previewOledAsset(asset.id) }
                }, onEdit: onEditAsset.map { edit in { edit(asset.id) } }, rename: {
                    title = asset.name
                    renameID = asset.id
                }, onPair: { pair(targets) }, onDelete: { confirmDeletion(targets) }, coverOnly: groupedGallery)
                .oledPreviewVisibility(asset.id, space: space, height: height, track: autoplayPreviews)
                .onHover { inside in
                    if inside { hoverID = asset.id }
                    else if hoverID == asset.id { hoverID = nil }
                }
                .onDisappear { if hoverID == asset.id { hoverID = nil } }
            }
        }
    }

    private func gallerySelection(_ singles: [String], pairs: [OledAssetPair], count: Int) -> some View {
        HStack(spacing: 8) {
            Text("已选 \(count) 项").font(.caption).foregroundStyle(theme.muted)
            if !pairs.isEmpty {
                Button("加入轮播", systemImage: "plus") { studio.addToPairRotationQueue(pairs.map(\.id)) }
                    .oledToolButton().disabled(studio.pairRotationLocked || studio.isUploading
                        || pairs.allSatisfy { pair in studio.pairRotationQueue.contains { $0.id == pair.id } })
            }
            if singles.count >= 2 {
                Button(singles.count == 2 ? "新建配对…" : "匹配所选…", systemImage: "rectangle.split.2x1") {
                    pair(singles)
                }.oledToolButton().disabled(studio.importMediaTask != nil)
            }
            if count > 1 {
                Menu {
                    if !pairs.isEmpty { pairActions(pairs) }
                    if !singles.isEmpty {
                        Button("导出所选单段…") { studio.exportSelectedAssets(Set(singles)) }
                        Button("删除所选单段…", role: .destructive) { confirmDeletion(singles) }
                            .disabled(!studio.canDeleteAssets)
                    }
                } label: { OledToolMenuLabel(title: "所选操作", icon: "ellipsis") }
                .oledToolMenu()
            }
            Spacer()
            Button("取消选择") { selection = .init() }.oledToolButton()
        }
    }

    private func hovered(_ id: String, _ inside: Bool) {
        if inside { hoverID = id }
        else if hoverID == id { hoverID = nil }
    }

    private func pairTile(_ row: OledAssetPair, assets: [String: OledAssetSummary], ids: [String],
                          selection current: OledLibrarySelection<String>, autoplayIDs: Set<String>, allowed: Bool) -> some View {
        let id = pairKey(row)
        let selected = current.ids.contains(id)
        let targetKeys = Set(current.targets(for: id))
        let targets = studio.oledAssetPairs.filter { targetKeys.contains(pairKey($0)) }
        return Button {
            searchFocused = false
            let flags = NSEvent.modifierFlags
            selection.click(id, visible: ids, toggle: flags.contains(.command), range: flags.contains(.shift))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if let cover = assets[row.a] ?? assets[row.b] {
                    OledAssetCover(studio: studio, asset: cover, spec: spec,
                                   animating: allowed && cover.frameCount > 1 && studio.shouldAnimateUI && !reduceMotion
                                       && (autoplayPreviews ? autoplayIDs.contains(id) : hoverID == id))
                        .id(cover.id)
                } else {
                    Rectangle().fill(theme.surface)
                        .aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
                        .overlay { Image(systemName: "photo").foregroundStyle(theme.muted) }
                }
                HStack(spacing: 4) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? theme.accentText : theme.muted)
                    Text(row.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).help(row.name)
                    Spacer(minLength: 3)
                    Text(assets[row.a] == nil || assets[row.b] == nil ? "缺素材" : "双画面")
                        .font(.caption2).foregroundStyle(theme.muted).fixedSize()
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(7).inspectorCard(theme, selected: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("按住 Command 多选，按住 Shift 连选")
        .contextMenu { pairActions(targets) }
    }

    private func pairInspector(_ pair: OledAssetPair, assets: [String: OledAssetSummary]) -> some View {
        let eligible = studio.matrixEligibleAssets([pair.a, pair.b])
        return VStack(alignment: .leading, spacing: 12) {
            Text(pair.name).font(.headline).lineLimit(2)
            HStack(alignment: .top, spacing: 8) {
                pairPreview(assets[pair.a], role: "待机")
                pairPreview(assets[pair.b], role: "触发")
            }
            Button("现在使用", systemImage: "play.fill") { studio.applyMatrixPair(pair, scope: .pair) }
                .oledToolButton(.primary, fullWidth: true)
                .disabled(!studio.canApplyMatrix || studio.matrixRotating || !OledMatrixScope.pair.includes(pair, in: eligible))
                .help("同步这组画面，不保存为板载默认")
            Menu { pairActions([pair]) } label: { OledToolMenuLabel(title: "配对操作", icon: "ellipsis") }
                .oledToolMenu()
        }.padding(8)
    }

    private func pairPreview(_ asset: OledAssetSummary?, role: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(role).font(.caption.weight(.semibold))
            if let asset {
                OledPoster(cache: studio.posters, asset: asset, spec: spec).id(asset.id)
                Text(asset.name).font(.caption2).lineLimit(1).help(asset.name)
            } else {
                Text("素材缺失").font(.caption).foregroundStyle(theme.emphasisText)
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func pairActions(_ pairs: [OledAssetPair]) -> some View {
        if let row = pairs.first, pairs.count == 1 {
            let eligible = studio.matrixEligibleAssets([row.a, row.b])
            Button("编辑配对…", systemImage: "pencil") { pairEdit = row }
                .disabled(studio.isUploading || studio.pairDefinitionLocked(row.id))
            Button("现在仅换待机") { studio.applyMatrixPair(row, scope: .a) }
                .disabled(!studio.canApplyMatrix || studio.matrixRotating || !eligible.contains(row.a))
            Button("现在仅换触发") { studio.applyMatrixPair(row, scope: .b) }
                .disabled(!studio.canApplyMatrix || studio.matrixRotating || !eligible.contains(row.b))
        }
        if !pairs.isEmpty {
            Button("加入轮播") { studio.addToPairRotationQueue(pairs.map(\.id)) }
                .disabled(studio.pairRotationLocked || studio.isUploading
                    || pairs.allSatisfy { pair in studio.pairRotationQueue.contains { $0.id == pair.id } })
            if pairs.contains(where: { pair in studio.pairRotationQueue.contains { $0.id == pair.id } }) {
                Button("从轮播移除") { studio.removeFromPairRotationQueue(pairs.map(\.id)) }
                    .disabled(studio.pairRotationLocked || studio.isUploading)
            }
            Button("导出配对…") { studio.exportMatrixPackage(pairs) }
            Button("拆散配对…", role: .destructive) { pendingUnpair = pairs }
                .disabled(studio.isUploading || pairs.contains { studio.pairDefinitionLocked($0.id) })
        }
    }

    private func singleInspector(_ asset: OledAssetSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let slot = studio.matrixSlots?.a {
                Button("现在使用", systemImage: "play.fill") {
                    studio.useOledAssetNow(asset, slot: slot)
                }.oledToolButton(.primary, fullWidth: true)
                    .disabled(!studio.canApplyMatrix || studio.matrixRotating
                        || !studio.matrixEligibleAssets([asset.id]).contains(asset.id))
                    .help("只换待机画面，不改变触发或板载默认")
            }
            OledAssetCard(studio: studio, spec: spec, asset: asset, selected: true, playing: false,
                          hasSlots: true, assignments: studio.slotAssignments, targets: [asset.id], canPair: false,
                          onSelect: {}, onPreview: { preview = asset },
                          onEdit: onEditAsset.map { edit in { edit(asset.id) } },
                          rename: { title = asset.name; renameID = asset.id },
                          onPair: {}, onDelete: { confirmDeletion([asset.id]) }, inspectorOnly: true)
        }.padding(8)
    }

    private func shortcut(_ event: NSEvent, visible: [OledAssetSummary], pairs: [OledAssetPair],
                          ids: [String], current: OledLibrarySelection<String>) -> Bool {
        guard !searchFocused, !ids.isEmpty, studio.deletingAssetsTask == nil,
              preview == nil, manualPair == nil, suggestionScope.isEmpty, renameID == nil,
              pendingDelete.isEmpty, pendingUnpair.isEmpty, pairEdit == nil, !showCleanup, event.window?.attachedSheet == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            selection.selectAll(ids)
            return true
        }
        guard !current.ids.isEmpty else { return false }
        if flags.isEmpty, code == kVK_Escape {
            selection = .init()
            return true
        }
        if flags.isEmpty, code == kVK_Space, current.ids.count == 1 {
            guard let asset = visible.first(where: { $0.id == current.ids.first }) else { return false }
            if !event.isARepeat { preview = asset }
            return true
        }
        if (flags.isEmpty || flags == .command), code == kVK_Delete || code == kVK_ForwardDelete {
            let pairTargets = pairs.filter { current.ids.contains(pairKey($0)) }
            let assetTargets = visible.filter { current.ids.contains($0.id) }
            if !event.isARepeat, assetTargets.isEmpty { pendingUnpair = pairTargets }
            else if !event.isARepeat, pairTargets.isEmpty, studio.canDeleteAssets { confirmDeletion(current.ids) }
            return true
        }
        return false
    }

    private func pair(_ ids: [String]) {
        guard studio.matrixSlots != nil, studio.importMediaTask == nil, ids.count >= 2 else { return }
        hoverID = nil
        if ids.count > 2 { suggestionScope = Set(ids); return }
        let media = studio.displayAssets
        guard let first = media.first(where: { $0.id == ids[0] }),
              let second = media.first(where: { $0.id == ids[1] }) else { return }
        manualPair = OledMatrixSelection.manualPair((first.name, first.id), (second.name, second.id))
    }

    private func confirmDeletion(_ ids: [String]) {
        let requested = Set(ids)
        hoverID = nil
        pendingDelete = studio.displayAssets.filter { requested.contains($0.id) }
    }

    private func deletionSummary(_ targets: [OledAssetSummary]) -> String {
        let ids = Set(targets.map(\.id))
        let builtIns = OledAssetRepository.builtIns + OledAssetRepository.dotMatrixBuiltIns
        let presets = builtIns.filter { ids.contains($0.id) }.count
        let groups = studio.oledAssetPairs.filter { ids.contains($0.a) || ids.contains($0.b) }.count
        var lines = [targets.prefix(3).map(\.name).joined(separator: "、") + (targets.count > 3 ? " 等" : "")]
        if presets > 0 { lines.append("包含 \(presets) 个本地预设。") }
        if groups > 0 { lines.append("\(groups) 组配对将保留并标记素材缺失，可重新选择。") }
        lines.append("同时移除本地槽位分配和播放列表中的引用。源文件与键盘内容不变，删除无法撤销。")
        return lines.joined(separator: "\n")
    }

    private var emptyLibrary: some View {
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

struct OledImportProgress: View {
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

private struct OledAssetCard: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let spec: OledSpec
    let asset: OledAssetSummary
    let selected: Bool
    let playing: Bool
    let hasSlots: Bool
    let assignments: [String: String]
    let targets: [String]
    let canPair: Bool
    let onSelect: () -> Void
    let onPreview: () -> Void
    let onEdit: (() -> Void)?
    let rename: () -> Void
    let onPair: () -> Void
    let onDelete: () -> Void
    var coverOnly = false
    var inspectorOnly = false
    @State private var confirmingBoardDefault = false
    @State private var boardDefaultSlot: String?
    @State private var boardDefaultDevice: UUID?

    @ViewBuilder private var boardDefaultAction: some View {
        if hasSlots, let slot = studio.boardDefaultOledSlot {
            let blocker = studio.boardDefaultBlocker(asset)
            Button("设为板载默认…", systemImage: "pin") {
                boardDefaultSlot = slot
                boardDefaultDevice = studio.selection
                confirmingBoardDefault = true
            }
            .disabled(blocker != nil)
            .help(blocker ?? "只同步这一段到待机槽 \(slot)，不改变配对或队列")
        }
    }

    @ViewBuilder private var actions: some View {
        if targets.count > 1 {
            if canPair {
                Button(targets.count == 2 ? "新建配对…" : "匹配所选 \(targets.count) 项…",
                       systemImage: "rectangle.split.2x1", action: onPair)
                    .disabled(studio.importMediaTask != nil)
            }
            if hasSlots {
                Menu("将所选 \(targets.count) 项加入队列", systemImage: "text.badge.plus") {
                    queueActions(targets)
                }.disabled(studio.isUploading || studio.displayPreferenceKey == nil)
            }
            Button("导出所选 \(targets.count) 项…", systemImage: "shippingbox") {
                studio.exportSelectedAssets(Set(targets))
            }
        } else {
            Button("预览", systemImage: "eye", action: onPreview)
            if hasSlots, (inspectorOnly || coverOnly) {
                Menu("加入轮播", systemImage: "plus") { queueActions([asset.id]) }
                    .disabled(studio.isUploading || studio.displayPreferenceKey == nil)
            }
            if inspectorOnly, let slot = studio.matrixSlots?.b {
                Button("现在仅换触发") { studio.useOledAssetNow(asset, slot: slot) }
                    .disabled(!studio.canApplyMatrix || studio.matrixRotating)
            }
            boardDefaultAction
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
            Button("重命名", systemImage: "pencil", action: rename)
        }
        Divider()
        Button(targets.count > 1 ? "删除所选 \(targets.count) 项…" : "删除此素材…",
               systemImage: "trash", role: .destructive, action: onDelete)
            .disabled(!studio.canDeleteAssets)
    }

    private func queueActions(_ ids: [String]) -> some View {
        ForEach(spec.slots, id: \.id) { slot in
            Button("加入\(studio.playbackRoleTitle(slot.id))队列") { studio.appendToPlaylist(ids, slot: slot.id) }
                .disabled(studio.playlistLockedForRotation(slot.id))
                .help(studio.playlistLockedForRotation(slot.id) ? "这条队列正在轮换，请先停止定时" : "只加入队列，不写入键盘")
        }
    }

    var body: some View {
        // The library describes the source. Only a playing preview builds the effective timeline.
        let animating = asset.frameCount > 1 && playing && studio.shouldAnimateUI && !reduceMotion
        let sourceDuration = String(format: "%.1fs", Double(asset.durationMs) / 1_000)
        let sourceLabel = asset.frameCount > 1 ? "源 \(asset.frameCount) 帧 · \(sourceDuration)" : "静态图"
        VStack(spacing: 7) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 6) {
                    OledAssetCover(studio: studio, asset: asset, spec: spec, animating: animating)
                        .overlay(alignment: .bottomLeading) {
                            Text(sourceLabel)
                                .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.black.opacity(0.76), in: Capsule()).padding(4)
                        }
                    HStack(spacing: 5) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? theme.accentText : theme.muted)
                        Text(asset.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(selected ? theme.accentText : theme.text).help(asset.name)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint("按住 Command 多选，按住 Shift 连选，按空格预览")
            if inspectorOnly {
                Menu { actions } label: { OledToolMenuLabel(title: "素材操作", icon: "ellipsis") }
                    .oledToolMenu().accessibilityLabel("素材操作")
            } else if !coverOnly {
                HStack(spacing: 4) {
                Button("预览", systemImage: "eye", action: onPreview)
                    .labelStyle(.iconOnly).oledToolButton(.icon).help("预览（空格）")
                if hasSlots {
                    Menu {
                        queueActions([asset.id])
                    } label: {
                        OledToolMenuLabel(title: "加入播放队列", icon: "text.badge.plus", iconOnly: true)
                    }
                    .oledToolMenu().accessibilityLabel("加入播放队列").help("选择要加入的队列")
                    .disabled(studio.isUploading || studio.displayPreferenceKey == nil)
                    ForEach(spec.slots, id: \.id) { slot in
                        let assigned = assignments[slot.id] == asset.id
                        Button {
                            if !assigned { studio.assignAsset(asset.id, to: slot.id) }
                            studio.previewOledSlot(slot.id)
                        } label: {
                            Text(studio.playbackRoleTitle(slot.id)).lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .oledToolButton(assigned ? .primary : .secondary).disabled(studio.isUploading)
                        .accessibilityLabel(assigned ? "预览\(studio.playbackRoleTitle(slot.id))" : "设为\(studio.playbackRoleTitle(slot.id))")
                        .help(assigned ? "已分配，预览\(studio.playbackRoleTitle(slot.id))" : "设为\(studio.playbackRoleTitle(slot.id))，不写入键盘")
                        .accessibilityAddTraits(assigned ? .isSelected : [])
                    }
                } else {
                    Spacer()
                }
                Menu { actions } label: {
                    OledToolMenuLabel(title: "素材操作", icon: "ellipsis", iconOnly: true)
                }.oledToolMenu().accessibilityLabel("素材操作")
            }
                if selected, targets.count == 1, hasSlots, studio.boardDefaultOledSlot != nil {
                    boardDefaultAction.oledToolButton(.secondary, fullWidth: true)
                }
            }
        }
        .padding(7).inspectorCard(theme, selected: selected)
        .contextMenu { actions }
        .confirmationDialog("将「\(asset.name)」设为板载默认？",
                            isPresented: $confirmingBoardDefault, titleVisibility: .visible) {
            Button("同步并保存到键盘") {
                if let slot = boardDefaultSlot { studio.setBoardDefaultOled(asset, slot: slot, for: boardDefaultDevice) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会替换待机槽 \(boardDefaultSlot ?? "–") 的内容，并提交当前键盘 Profile。另一槽、配对和队列不变。保存后关闭双槽自动启用，以免重新打开 App 又切走。请断电重开验证开机画面。")
        }
        .onChange(of: studio.selection) { confirmingBoardDefault = false }
    }
}

struct OledAssetCover: View {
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
                guard !Task.isCancelled else { return }
                image = nil
                guard playback != nil else { return }
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    let steps = asset.timeline(for: spec)
                    guard steps.count > 1 else { return }
                    var deadline = ContinuousClock.now
                    while !Task.isCancelled {
                        for step in steps {
                            try Task.checkCancellation()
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
            VStack(spacing: 9) {
                OledSyncProgressRows(studio: studio)
                if !studio.isUploading {
                    OledRecoveryControls(studio: studio)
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

}

struct OledRecoveryControls: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        if !studio.isUploading && !studio.interruptedSlots.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("继续 OLED 同步", systemImage: "arrow.clockwise.circle")
                    .font(.callout.weight(.semibold))
                ForEach(studio.interruptedSlots.sorted(), id: \.self) { slot in
                    OledRecoveryRow(studio: studio, slot: slot)
                        .id((studio.selection?.uuidString ?? "") + ":" + slot)
                }
            }
            .padding(9).inspectorCard(theme)
            .accessibilityIdentifier("oled-recovery-controls")
        }
    }
}

private struct OledRecoveryRow: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let slot: String
    @State private var confirmingReset = false

    var body: some View {
        let role = studio.playbackRoleTitle(slot)
        let retryable = studio.canRetryInterruptedSlot(slot)
        let retryName = studio.interruptedOledRetryName(slot)
        let canReset = studio.canResetInterruptedSlot(slot)
        VStack(alignment: .leading, spacing: 7) {
            Label("\(role)传输中断 · 内容待确认", systemImage: "exclamationmark.triangle")
                .font(.caption.weight(.semibold)).foregroundStyle(theme.emphasisText)
            Text(retryName.map { "上次传输：\($0)。另一边已同步的内容保留。" }
                 ?? "找不到上次的素材或队列。连接就绪后可用黑屏恢复，再应用需要的素材。")
                .font(.caption2).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            if !canReset {
                Text("键盘暂不可写，等连接恢复或当前操作结束后再试。")
                    .font(.caption2).foregroundStyle(theme.muted)
            } else if !retryable && retryName != nil {
                Text("原素材正在保存。保存完成后可重试。")
                    .font(.caption2).foregroundStyle(theme.muted)
            }
            HStack(spacing: 6) {
                Button("重试这边", systemImage: "arrow.clockwise") { studio.retryInterruptedSlot(slot) }
                    .oledToolButton(.primary).disabled(!retryable)
                    .accessibilityIdentifier("oled-retry-\(slot)")
                Button("改成黑屏…", systemImage: "rectangle") { confirmingReset = true }
                    .oledToolButton().disabled(!canReset)
                    .accessibilityIdentifier("oled-reset-\(slot)")
            }
        }
        .confirmationDialog("将\(role)改为黑屏？", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("写入黑屏", role: .destructive) { studio.resetInterruptedSlot(slot) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只覆盖这一边，不碰另一边。本地素材、队列和名单保留，不会自动写入闪存。")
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
