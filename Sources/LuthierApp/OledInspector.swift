import KeyboardKit
import OledStudio
import SwiftUI
import UniformTypeIdentifiers

private extension RenderedFrame {
    func playbackDelay(for asset: OledAssetSummary, spec: OledSpec) -> Duration {
        let delay = asset.recipe.fpsOverride.map { Int(ceil(1000 / Double(max(1, $0)))) } ?? delayMs
        return .milliseconds(max(spec.minFrameMs, delay))
    }
}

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
    var playing = true

    func play(asset: OledAssetSummary?, spec: OledSpec, renderer: OledRenderCoordinator) async {
        let token = UUID()
        generation = token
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
        if let adjustment { asset.recipe = adjustment }
        isLoading = image == nil
        var prefetch: Task<Void, Never>?
        defer { prefetch?.cancel() }
        do {
            while !Task.isCancelled, token == generation {
                let current = index
                let result = try await renderer.frame(asset, index: current, spec: spec)
                guard !Task.isCancelled, token == generation, current == index else { return }
                image = result.image
                isLoading = false
                guard adjustment == nil, range.count > 1 else { return }
                prefetch?.cancel()
                prefetch = Task(priority: .utility) { await renderer.prefetch(asset, after: current, spec: spec) }
                if !playing {
                    if let prefetch {
                        await withTaskCancellationHandler {
                            await prefetch.value
                        } onCancel: { prefetch.cancel() }
                    }
                    return
                }
                try await Task.sleep(for: result.playbackDelay(for: asset, spec: spec))
                guard token == generation, playing, current == index, adjustment == nil else { return }
                index = current == range.upperBound ? range.lowerBound : current + 1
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
        adjustment = value
    }

    func seek(to frame: Int) {
        generation = UUID()
        playing = false
        index = frame
        seekID = UUID()
    }
}

struct OledPreviewBinding: ViewModifier {
    let studio: StudioModel
    let spec: OledSpec

    private struct PreviewKey: Equatable {
        let asset: OledAssetSummary?
        let spec: OledSpec
        let adjustment: OledRecipe?
        let playing: Bool
        let seek: UUID
        let active: Bool
    }

    func body(content: Content) -> some View {
        let player = studio.oledPreview
        let key = PreviewKey(asset: studio.selectedOledAsset, spec: spec, adjustment: player.adjustment,
                             playing: player.playing, seek: player.seekID, active: studio.shouldAnimateUI)
        content.task(id: key) {
            guard key.active else { return }
            if spec.kind == .dotMatrix {
                await studio.playPixelFrames()
            } else {
                await player.play(asset: key.asset, spec: spec, renderer: studio.renderer)
            }
        }
    }
}

struct OledTrimmer: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec

    @State private var draftRecipe = OledRecipe()
    @State private var throttle: Task<Void, Never>?
    @State private var editing = false

    var body: some View {
        StudioPanel(padding: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        StudioSectionTitle(title: "素材剪辑", icon: "film.stack")
                        Spacer()
                        if let asset = studio.selectedOledAsset {
                            Text(asset.name).font(.caption).lineLimit(1).foregroundStyle(theme.muted)
                            StudioChip(title: studio.oledPreview.playing ? "暂停预览" : "播放预览",
                                       icon: studio.oledPreview.playing ? "pause.fill" : "play.fill", compact: true) {
                                studio.oledPreview.playing.toggle()
                            }
                            .disabled((asset.recipe.frameRange(count: asset.frameCount)?.count ?? 0) < 2)
                        }
                    }
                    if let asset = studio.selectedOledAsset {
                        let recipe = draftRecipe
                        if let range = recipe.frameRange(count: asset.frameCount), asset.frameCount > 1 {
                            trimControls(asset, recipe: recipe, range: range)
                        }
                        imageControls(asset, recipe: recipe)
                        OledFilmstrip(studio: studio, asset: asset, spec: spec)
                    } else {
                        Text(studio.previewNativePreset == nil ? "导入图片、GIF 或视频开始编辑。" : "当前为键盘内置显示。选择素材或槽位即可裁剪。")
                            .font(.caption).foregroundStyle(theme.muted)
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: studio.selectedOledAsset, initial: true) { _, asset in
            endAdjustment()
            draftRecipe = asset?.recipe ?? .init()
        }
        .onDisappear { endAdjustment() }
    }

    private func endAdjustment() {
        throttle?.cancel()
        throttle = nil
        editing = false
        studio.oledPreview.adjust(nil)
    }

    private func trimControls(_ asset: OledAssetSummary, recipe: OledRecipe, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 11) {
            ThemedStepper("起始帧", value: Binding(get: { range.lowerBound }, set: { index in
                change(asset, recipe) { $0.trimStart = index }
            }), in: 0...range.upperBound) { "起始帧 \($0 + 1)" }
            ThemedStepper("结束帧", value: Binding(get: { range.upperBound }, set: { index in
                change(asset, recipe) { $0.trimEnd = index }
            }), in: range.lowerBound...(asset.frameCount - 1)) { "结束帧 \($0 + 1)" }
            let maximum = max(1, 1000 / max(1, spec.minFrameMs))
            Text("帧率").foregroundStyle(theme.muted)
            ThemedSelectMenu("帧率", options: [nil] + (1...maximum).map(Optional.some), selection: Binding(
                get: { recipe.fpsOverride.map { min(maximum, max(1, $0)) } },
                set: { fps in change(asset, recipe) { $0.fpsOverride = fps } }
            ), compact: true) { fps in fps.map { "\($0) FPS" } ?? "原始" }
            if range.count > 1 {
                OledPlayhead(player: studio.oledPreview, range: range)
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(.caption)
    }

    private func imageControls(_ asset: OledAssetSummary, recipe: OledRecipe) -> some View {
        HStack(spacing: 12) {
            slider("亮度", value: recipe.brightness, range: 0.5...1.5) { value in
                draftRecipe.brightness = value
                previewAdjustment()
            }
            slider("对比度", value: recipe.contrast, range: 0.6...1.6) { value in
                draftRecipe.contrast = value
                previewAdjustment()
            }
            Toggle("平滑色彩过渡", isOn: Binding(get: { recipe.dither }, set: { value in
                change(asset, recipe) { $0.dither = value }
            })).toggleStyle(.switch).controlSize(.small).fixedSize()
                .help("RGB565 抖动，减少渐变色带")
        }
        .font(.caption)
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>,
                        set: @escaping @MainActor (Double) -> Void) -> some View {
        HStack(spacing: 5) {
            Slider(value: Binding(get: { value }, set: set), in: range, step: 0.01) { Text(title) }
            onEditingChanged: { active in
                editing = active
                if active {
                    studio.oledPreview.adjust(draftRecipe)
                } else {
                    endAdjustment()
                    if let id = studio.selectedOledAsset?.id { studio.editRecipe(draftRecipe, for: id) }
                }
            }
            Text("\(Int((value * 100).rounded()))%").monospacedDigit().frame(minWidth: 32)
        }
    }

    private func previewAdjustment() {
        guard throttle == nil else { return }
        throttle = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            throttle = nil
            if editing { studio.oledPreview.adjust(draftRecipe) }
            else if let id = studio.selectedOledAsset?.id { studio.editRecipe(draftRecipe, for: id) }
        }
    }

    private func change(_ asset: OledAssetSummary, _ current: OledRecipe, edit: (inout OledRecipe) -> Void) {
        var recipe = current
        edit(&recipe)
        studio.editRecipe(recipe, for: asset.id)
    }
}

private struct OledPlayhead: View {
    let player: OledPreviewPlayer
    let range: ClosedRange<Int>

    var body: some View {
        Slider(value: Binding(get: { Double(player.index) }, set: { player.seek(to: Int($0)) }),
               in: Double(range.lowerBound)...Double(range.upperBound), step: 1) { Text("播放头") }
        Text("帧 \(player.index + 1)").font(.caption2.monospacedDigit()).frame(minWidth: 38)
    }
}

private struct OledFilmstrip: View {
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
    let brightness: Double
    let contrast: Double
    let dither: Bool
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
        let key = ThumbnailKey(assetID: asset.id, revision: asset.contentRevision, brightness: asset.recipe.brightness,
                               contrast: asset.recipe.contrast, dither: asset.recipe.dither, paused: paused, index: index, spec: spec)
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

private struct OledPoster: View {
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
        .task(id: "\(asset.id):\(asset.contentRevision):\(spec.width)x\(spec.height)", priority: .utility) {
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
    @State private var trigger = DualSlotInteractionEngine.Trigger.screen
    @State private var duration = 3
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
        OledAssetGrid(studio: studio, spec: spec)
        if supportsSlots && spec.slots.count >= 2 && hasEvents {
            ThemedCollapsibleSection("双槽互动", icon: "arrow.triangle.2.circlepath",
                                     status: studio.isInteractionActive ? "运行中" : "未开启",
                                     active: studio.isInteractionActive) {
                interaction
            }
            .onChange(of: studio.oledMode, initial: true) {
                if case let .dualSlot(_, _, interval, _, source) = studio.oledMode {
                    trigger = source
                    duration = Int(interval.components.seconds)
                }
            }
        }
        if studio.capability((any OledOverlays).self) != nil {
            ThemedCollapsibleSection("屏幕设置", icon: "display") { hardwareControls }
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

    private var interaction: some View {
        let mode = spec.dualSlotMode(duration: duration, trigger: trigger, synced: studio.isOledSynced)
        let triggers: [DualSlotInteractionEngine.Trigger] = studio.template?.layout.resolvedKnobs.isEmpty != false
            ? [.screen, .enter] : [.screen, .enter, .knob]
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("启用互动")
                Spacer()
                Toggle("双槽互动", isOn: Binding(get: { studio.isInteractionActive }, set: { enabled in
                    studio.setInteraction(enabled ? mode : nil)
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .disabled(studio.isUploading || (!studio.isInteractionActive && mode == nil))
            }
            if studio.isInteractionActive {
                Text("关闭互动后可修改触发方式与持续时间").font(.caption).foregroundStyle(theme.muted)
            } else if mode == nil {
                Text("请先为槽位 A 和 B 分配并同步素材").font(.caption).foregroundStyle(theme.accentText)
            }
            Text("触发方式").foregroundStyle(theme.muted)
            SegmentedControlRow(options: triggers, selection: $trigger) {
                switch $0 {
                case .screen: "双击小屏"
                case .enter: "Enter"
                case .knob: "按下旋钮"
                case .any: "全部"
                }
            }
            .disabled(studio.isInteractionActive)
            HStack {
                Text("持续时间").foregroundStyle(theme.muted)
                Spacer()
                ThemedStepper("持续时间", value: $duration, in: 1...15) { "\($0) 秒" }
                    .disabled(studio.isInteractionActive)
            }
        }
        .font(.system(size: 12))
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

extension OledSpec {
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
        guard spec.slots.count >= 2 else { return label }
        if slot == spec.slots[0].id { return label + " · 待机" }
        if slot == spec.slots[1].id { return label + " · 互动" }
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
                        .overlay(alignment: .bottomLeading) { status(asset).padding(4) }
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
                return receiveMediaDrop(Array(providers.prefix(1)), studio: studio, crop: .cover, slot: slot)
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

    @ViewBuilder private func status(_ asset: OledAssetSummary) -> some View {
        let item = studio.syncJob?.items.first { $0.id == slot && $0.assetID == asset.id }
        if case let .uploading(progress, _) = item?.state {
            badge("上传中 \(Int(progress.fraction * 100))%", color: theme.accent)
        } else if studio.isUploading, item?.state == .pending {
            badge("等待同步", color: theme.accent)
        } else if studio.interruptedSlots.contains(slot) {
            badge("中断需重传", color: .orange)
        } else if studio.isOledSynced(slot) || (studio.isUploading && item?.state == .succeeded) {
            badge(studio.demo ? "演示已同步" : "已同步", color: .green)
        } else if case let .failed(reason) = item?.state {
            badge("同步失败", color: .orange).help(reason)
        } else {
            badge("待同步", color: theme.accent)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).foregroundStyle(.white).font(.system(size: 10, weight: .medium).monospacedDigit())
        }
        .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.78), in: Capsule())
    }
}

private struct OledAssetGrid: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    @State private var importing = false
    @State private var targetDrop = false
    @State private var crop = OledCropMode.cover

    @State private var renameID: String?
    @State private var title = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionTitle(title: "素材库", icon: "photo.on.rectangle")
                Spacer()
                ThemedSelectMenu("缩放", options: OledCropMode.allCases, selection: $crop, compact: true) {
                    switch $0 {
                    case .cover: "铺满"
                    case .contain: "完整"
                    case .stretch: "拉伸"
                    }
                }
                .help("导入时的缩放方式")
                StudioChip(title: "导入", icon: "plus") { importing = true }
            }
            if studio.displayAssets.isEmpty {
                Button { importing = true } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.plus").font(.title2).foregroundStyle(theme.accent)
                        Text("拖入图片、GIF 或视频，或点击导入").font(.caption).foregroundStyle(theme.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(theme.muted.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 10) {
                ForEach(studio.displayAssets) { asset in
                    OledAssetCard(studio: studio, spec: spec, asset: asset) {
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
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .movie]) { result in
            switch result {
            case let .success(url): studio.importMedia(url, crop: crop)
            case let .failure(error): studio.present(error)
            }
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
    @State private var hovered = false
    let studio: StudioModel
    let spec: OledSpec
    let asset: OledAssetSummary
    let rename: () -> Void

    @ViewBuilder private var actions: some View {
        Button("重命名", systemImage: "pencil", action: rename)
        Button("删除", systemImage: "trash", role: .destructive) { studio.deleteAsset(asset.id) }
            .disabled(studio.isUploading)
    }

    var body: some View {
        let selected = studio.oledPreviewSlot == nil && studio.selectedOledAsset?.id == asset.id
        let animating = asset.frameCount > 1 && (selected || hovered) && studio.shouldAnimateUI && !reduceMotion
        VStack(spacing: 7) {
            Button {
                studio.previewOledAsset(asset.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    OledAssetCover(studio: studio, asset: asset, spec: spec, animating: animating)
                        .overlay(alignment: .bottomLeading) {
                            if asset.frameCount > 1 {
                                Text("\(asset.frameCount) 帧")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.black.opacity(0.76), in: Capsule()).padding(4)
                            }
                        }
                    Text(asset.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(selected ? theme.accentText : theme.text).help(asset.name)
                    Text(asset.frameCount > 1 ? String(format: "%.1fs", Double(asset.durationMs) / 1000) : "静态图片")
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
            if studio.capability((any OledSlots).self) != nil {
                HStack(spacing: 4) {
                    ForEach(spec.slots, id: \.id) { slot in
                        let assigned = studio.assignedAsset(slot.id)?.id == asset.id
                        Button {
                            if !assigned { studio.assignAsset(asset.id, to: slot.id) }
                            studio.previewOledSlot(slot.id)
                        } label: {
                            Text((assigned ? "✓ " : "放入 ") + slot.id)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(assigned ? theme.accentText : theme.text)
                                .frame(maxWidth: .infinity, minHeight: 25)
                                .background((assigned ? theme.accent : theme.surface).opacity(assigned ? 0.14 : 0.75), in: Capsule())
                                .overlay { Capsule().strokeBorder(assigned ? theme.accent.opacity(0.6) : theme.line) }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).disabled(studio.isUploading)
                        .accessibilityLabel(assigned ? "预览槽位 \(slot.id)" : "分配到槽位 \(slot.id)")
                        .accessibilityAddTraits(assigned ? .isSelected : [])
                    }
                }
            }
        }
        .padding(7).inspectorCard(theme, selected: selected)
        .onHover { hovered = $0 }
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
                guard animating, let range = asset.recipe.frameRange(count: asset.frameCount) else { return }
                var index = range.lowerBound
                do {
                    while !Task.isCancelled {
                        let frame = try await studio.renderer.frame(asset, index: index, spec: spec)
                        try Task.checkCancellation()
                        image = frame.image
                        if range.count == 1 { return }
                        try await Task.sleep(for: frame.playbackDelay(for: asset, spec: spec))
                        index = index == range.upperBound ? range.lowerBound : index + 1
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

    func title(interrupted: Set<String>) -> String {
        if selected.isEmpty { return "请选择要同步的槽位" }
        if selected.isSubset(of: interrupted) { return "重传中断槽位" }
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
        let slots = studio.actionableOledSlots
        Group {
            if studio.isUploading {
                uploadBar
            } else if !slots.isEmpty {
                OledPendingSyncBar(studio: studio, selection: $selection, showAfterSync: $showAfterSync)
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

private struct OledPendingSyncBar: View {
    let studio: StudioModel
    @Binding var selection: OledSyncSelection
    @Binding var showAfterSync: Bool

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                ForEach(selection.pending, id: \.self) { id in
                    let selected = selection.selected.contains(id)
                    let interrupted = studio.interruptedSlots.contains(id)
                    StudioChip(title: "槽位 " + id + (interrupted ? " · 中断需重传" : " · 待同步"),
                               icon: selected ? "checkmark.circle.fill" : "circle", selected: selected,
                               emphasized: interrupted, compact: true) { selection.toggle(id) }
                }
                Spacer(minLength: 0)
            }
            Toggle("同步后立即显示", isOn: $showAfterSync)
                .font(.caption).toggleStyle(.switch).controlSize(.mini)
            ThemedPrimaryButton(selection.title(interrupted: studio.interruptedSlots),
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
