import KeyboardKit
import OledStudio
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class OledPreviewPlayer {
    private(set) var image: CGImage?
    private(set) var index = 0
    private(set) var isLoading = false
    private(set) var error: String?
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
                let delay = asset.recipe.fpsOverride.map { Int(ceil(1000 / Double(max(1, $0)))) } ?? result.delayMs
                try await Task.sleep(for: .milliseconds(max(spec.minFrameMs, delay)))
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
    }

    func body(content: Content) -> some View {
        let player = studio.oledPreview
        let key = PreviewKey(asset: studio.selectedOledAsset, spec: spec, adjustment: player.adjustment,
                             playing: player.playing, seek: player.seekID)
        content.task(id: key) { await player.play(asset: key.asset, spec: spec, renderer: studio.renderer) }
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
        StudioPanel {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    StudioSectionTitle(title: "帧序列裁剪器", icon: "film.stack")
                    Spacer()
                    if let asset = studio.selectedOledAsset {
                        Text(asset.name).font(.caption).lineLimit(1).foregroundStyle(theme.muted)
                        StudioChip(title: studio.oledPreview.playing ? "暂停预览" : "播放预览",
                                   icon: studio.oledPreview.playing ? "pause.fill" : "play.fill") {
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
                    OledPlayhead(studio: studio, asset: asset, spec: spec)
                } else {
                    Text("导入图片、GIF 或视频开始编辑。").font(.caption).foregroundStyle(theme.muted)
                }
            }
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
            Stepper("起始帧 \(range.lowerBound + 1)", value: Binding(get: { range.lowerBound }, set: { index in
                change(asset, recipe) { $0.trimStart = index }
            }), in: 0...range.upperBound)
            Stepper("结束帧 \(range.upperBound + 1)", value: Binding(get: { range.upperBound }, set: { index in
                change(asset, recipe) { $0.trimEnd = index }
            }), in: range.lowerBound...(asset.frameCount - 1))
            let maximum = max(1, 1000 / max(1, spec.minFrameMs))
            Picker("帧率", selection: Binding(get: { recipe.fpsOverride.map { min(maximum, max(1, $0)) } }, set: { fps in
                change(asset, recipe) { $0.fpsOverride = fps }
            })) {
                Text("原始").tag(nil as Int?)
                ForEach(1...maximum, id: \.self) { fps in Text("\(fps) FPS").tag(Optional(fps)) }
            }
            .frame(maxWidth: 130)
            Spacer(minLength: 0)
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
            Toggle("RGB565 抖动", isOn: Binding(get: { recipe.dither }, set: { value in
                change(asset, recipe) { $0.dither = value }
            })).toggleStyle(.switch).controlSize(.small).fixedSize()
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
        return VStack(alignment: .leading, spacing: 5) {
            if count > 1 {
                HStack {
                    Slider(value: Binding(get: { Double(player.index) }, set: { player.seek(to: Int($0)) }),
                           in: Double(range.lowerBound)...Double(range.upperBound), step: 1) { Text("播放头") }
                    Text("帧 \(player.index + 1)").font(.caption2.monospacedDigit())
                }
            }
            ScrollView(.horizontal) {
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
    let studio: StudioModel
    let spec: OledSpec
    @Binding var selectedSlots: Set<String>
    @State private var materialID: String?
    @State private var trigger = DualSlotInteractionEngine.Trigger.screen
    @State private var duration = 3
    @State private var hardwareBrightness: Double = 100

    var body: some View {
        VStack(spacing: 10) {
            OledPreviewSurface(studio: studio, spec: spec)
            if studio.capability((any OledSlots).self) != nil { slotControls }
        }
        OledAssetGrid(studio: studio, spec: spec, selectedSlots: $selectedSlots)
        if spec.slots.count >= 2, studio.capability((any OledSlots).self) != nil,
           studio.capability((any KeyEventSource).self) != nil {
            DisclosureGroup("双槽互动") { interaction.padding(.top, 10) }
                .font(.system(size: 13, weight: .semibold))
        }
        if studio.capability((any OledOverlays).self) != nil {
            DisclosureGroup("屏幕设置") { hardwareControls.padding(.top, 10) }
                .font(.system(size: 13, weight: .semibold))
        }
    }

    @ViewBuilder private var slotControls: some View {
        SegmentedControlRow(options: [nil] + spec.slots.map { Optional($0.id) },
                            selection: Binding(get: { studio.oledPreviewSlot }, set: { slot in
            if let slot {
                if studio.oledPreviewSlot == nil { materialID = studio.selectedOledAsset?.id }
                studio.previewOledSlot(slot)
            } else {
                if studio.oledPreviewSlot != nil, let materialID, studio.assets.contains(where: { $0.id == materialID }) {
                    studio.selectedOledAssetID = materialID
                }
                studio.oledPreviewSlot = nil
            }
        }), disabled: { $0.map { studio.assignedAsset($0) == nil } ?? false }) {
            $0.map { "槽位 " + $0 } ?? "素材预览"
        }
        .help("仅切换本地预览，已同步的槽位可在底部选择在键盘播放")
        HStack {
            if let spectrum = studio.capability((any OledSpectrum).self), studio.capability((any KeyEventSource).self) != nil {
                StudioChip(title: "实时频谱", icon: "waveform", selected: studio.isSpectrumActive) {
                    studio.setInteraction(studio.isSpectrumActive ? nil : .spectrum(style: spectrum.defaultStyle))
                }
            }
            if spec.nativePresets > 0 {
                Menu {
                    ForEach(0..<spec.nativePresets, id: \.self) { index in
                        Button((studio.showingNative(index) ? "✓ " : "") + "原生 #\(index)") { studio.showNative(UInt8(index)) }
                    }
                } label: { Text("原生 #0–#\(spec.nativePresets - 1)") }
                .fixedSize().controlSize(.small).help("切换键盘原生显示")
            }
        }
    }

    private var interaction: some View {
        InspectorFormGrid {
            FormRow("启用互动") {
                Toggle("双槽互动", isOn: Binding(get: { studio.isInteractionActive }, set: { enabled in
                    studio.setInteraction(enabled ? .dualSlot(active: spec.slots[0].id, idle: spec.slots[1].id,
                                                               duration: .seconds(duration), trigger: trigger) : nil)
                }))
            }
            FormRow("触发方式") {
                Picker("触发", selection: $trigger) {
                    Text("双击小屏").tag(DualSlotInteractionEngine.Trigger.screen)
                    Text("Enter").tag(DualSlotInteractionEngine.Trigger.enter)
                    if studio.template?.layout.knob != nil { Text("按下旋钮").tag(DualSlotInteractionEngine.Trigger.knob) }
                }.disabled(studio.isInteractionActive)
            }
            FormRow("持续时间") {
                HStack {
                    Text("\(duration) 秒").monospacedDigit()
                    Stepper("持续时间", value: $duration, in: 1...15).disabled(studio.isInteractionActive)
                }
            }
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
                        if !editing {
                            let value = UInt8(hardwareBrightness)
                            studio.changeOledSettings { try await $0.setOledBrightness(value) }
                        }
                    }
                    Text("\(Int(hardwareBrightness))%").monospacedDigit().frame(width: 38)
                }
            }
            FormRow("同步时间") { Button("同步 Mac 时间") { studio.syncClock() } }
        }
        .onChange(of: studio.mirror?.settings["oledBrightness"], initial: true) {
            if let value = studio.mirror?.settings["oledBrightness"] { hardwareBrightness = Double(value) }
        }
    }
}

private struct OledPreviewSurface: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.black
                if studio.isSpectrumActive {
                    HStack(alignment: .bottom, spacing: 2) {
                        ForEach(Array(studio.oledSpectrumLevels.enumerated()), id: \.offset) { bar in
                            Capsule().fill(LinearGradient(colors: [theme.pink, theme.accent], startPoint: .top, endPoint: .bottom))
                                .frame(height: max(2, Double(bar.element) * 0.85))
                        }
                    }
                    .padding(8)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                } else if let image = studio.oledPreview.image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
                } else if studio.oledPreview.isLoading {
                    ProgressView().tint(.white)
                } else {
                    Text("OLED 预览").foregroundStyle(.white.opacity(0.65)).font(.caption)
                }
            }
            .aspectRatio(Double(spec.width) / Double(spec.height), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(theme.line, lineWidth: 1.5) }
            .accessibilityLabel("OLED 实时预览")
            if let error = studio.oledPreview.error { Text(error).font(.caption).foregroundStyle(theme.pink) }
        }
    }

}

private struct OledAssetGrid: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    @State private var importing = false
    @State private var targetDrop = false
    @State private var crop = OledCropMode.cover
    @Binding var selectedSlots: Set<String>

    @State private var renameID: String?
    @State private var title = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionTitle(title: "素材库", icon: "photo.on.rectangle")
                Spacer()
                Picker("缩放", selection: $crop) {
                    Text("铺满").tag(OledCropMode.cover)
                    Text("完整").tag(OledCropMode.contain)
                    Text("拉伸").tag(OledCropMode.stretch)
                }
                .labelsHidden().controlSize(.small).frame(width: 72)
                StudioChip(title: "导入", icon: "plus") { importing = true }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 10) {
                ForEach(studio.assets) { asset in
                    OledAssetCard(studio: studio, spec: spec, asset: asset, selectedSlots: $selectedSlots) {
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
        .onDrop(of: [.fileURL], isTargeted: $targetDrop, perform: receiveDrop)
        .alert("重命名素材", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } }),
               presenting: renameID) { id in
            TextField("素材名称", text: $title)
            Button("取消", role: .cancel) {}
            Button("保存") { studio.renameAsset(id, to: title) }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onChange(of: studio.template?.id, initial: true) {
            selectedSlots = Set(spec.slots.map(\.id).filter { studio.assignedAsset($0) != nil })
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .movie]) { result in
            switch result {
            case let .success(url): studio.importMedia(url, crop: crop)
            case let .failure(error): studio.present(error)
            }
        }
    }

    private func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let item = providers.first else { return false }
        let crop = self.crop
        let studio = self.studio
        _ = item.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL else { return }
            Task { @MainActor in studio.importMedia(url, crop: crop) }
        }
        return true
    }

}

private struct OledAssetCard: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    let asset: OledAssetSummary
    @Binding var selectedSlots: Set<String>
    let rename: () -> Void

    @ViewBuilder private var actions: some View {
        Button("重命名", systemImage: "pencil", action: rename)
        Button("删除", systemImage: "trash", role: .destructive) { studio.deleteAsset(asset.id) }
            .disabled(studio.isUploading)
    }

    var body: some View {
        let selected = studio.selectedOledAsset?.id == asset.id
        VStack(spacing: 7) {
            Button {
                studio.selectedOledAssetID = asset.id
                studio.oledPreviewSlot = nil
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    OledPoster(cache: studio.posters, asset: asset, spec: spec)
                    Text(asset.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(selected ? theme.accent : theme.text).help(asset.name)
                    Text(asset.frameCount > 1 ? String(format: "%d 帧 · %.1fs", asset.frameCount, Double(asset.durationMs) / 1000) : "静态图片")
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
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(4)
                .accessibilityLabel("素材操作")
            }
            if studio.capability((any OledSlots).self) != nil {
                HStack(spacing: 4) {
                    ForEach(spec.slots, id: \.id) { slot in
                        let assigned = studio.assignedAsset(slot.id)?.id == asset.id
                        Button {
                            studio.assignAsset(asset.id, to: slot.id)
                            selectedSlots.insert(slot.id)
                        } label: {
                            Text((assigned ? "✓ " : "") + slot.id)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(assigned ? theme.accent : theme.text)
                                .frame(maxWidth: .infinity, minHeight: 25)
                                .inspectorCard(theme, selected: assigned, radius: 6)
                        }
                        .buttonStyle(.plain).disabled(studio.isUploading)
                        .accessibilityLabel("分配到槽位 \(slot.id)")
                        .accessibilityAddTraits(assigned ? .isSelected : [])
                    }
                }
            }
        }.padding(7).inspectorCard(theme, selected: selected).contextMenu { actions }
    }
}

struct OledSyncFooter: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    @Binding var selectedSlots: Set<String>

    var body: some View {
        let queue = spec.slots.compactMap { slot -> (String, OledAssetSummary)? in
            guard selectedSlots.contains(slot.id), let asset = studio.assignedAsset(slot.id) else { return nil }
            return (slot.id, asset)
        }
        VStack(spacing: 9) {
            ForEach(spec.slots, id: \.id) { slot in syncRow(slot.id) }
            Button {
                if studio.isUploading { studio.cancelUpload() }
                else { studio.syncOledSlots(queue) }
            } label: {
                Label(studio.isUploading ? "取消同步" : "同步到键盘",
                      systemImage: studio.isUploading ? "xmark.circle" : "arrow.up.circle")
                    .frame(maxWidth: .infinity, minHeight: 26)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!studio.isUploading && queue.isEmpty)
        }
        .padding(14).background(theme.surface.opacity(0.95)).overlay(alignment: .top) { Divider() }
    }

    private func syncRow(_ id: String) -> some View {
        let asset = studio.assignedAsset(id)
        let item = studio.syncJob?.items.first { $0.id == id && $0.assetID == asset?.id }
        return HStack(spacing: 6) {
            Toggle(id, isOn: Binding(get: { asset != nil && selectedSlots.contains(id) }, set: { selected in
                if selected { selectedSlots.insert(id) } else { selectedSlots.remove(id) }
            })).toggleStyle(.checkbox).disabled(studio.isUploading || asset == nil)
            Text(asset?.name ?? "待分配").lineLimit(1).foregroundStyle(theme.muted)
            Spacer(minLength: 0)
            Group {
                if case let .uploading(value, eta) = item?.state {
                    ProgressView(value: value.fraction).frame(width: 58)
                    Text("上传中 \(Int(value.fraction * 100))%" + (eta.map { " · 约 \(Int(ceil($0))) 秒" } ?? ""))
                } else if studio.isUploading && item?.state == .pending {
                    Text("等待同步")
                } else if studio.interruptedSlots.contains(id) {
                    Text("中断需重传").foregroundStyle(.orange)
                } else if studio.isOledSynced(id) {
                    Text(studio.demo ? "演示已同步" : "已同步").foregroundStyle(.green)
                    Button("在键盘播放") { studio.showSlot(id) }.buttonStyle(.link).disabled(studio.isUploading)
                } else if case let .failed(reason) = item?.state {
                    Text("同步失败 · 请重试").foregroundStyle(.orange).help(reason)
                } else if asset != nil {
                    Text(item?.state == .cancelled ? "已取消 · 待同步" : "待同步")
                }
            }.layoutPriority(1)
        }.font(.caption.monospacedDigit())
    }
}
