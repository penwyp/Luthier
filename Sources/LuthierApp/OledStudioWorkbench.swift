import KeyboardKit
import OledStudio
import SwiftUI

extension OledCropFit {
    var fitTitle: String {
        switch self {
        case .cover: "铺满"
        case .contain: "完整"
        case .stretch: "拉伸"
        }
    }
}

enum OledEditorTab: String, CaseIterable {
    case framing = "构图取景", color = "色彩增强", timeline = "时间轴"
}

@MainActor
private struct OledEdit {
    let studio: StudioModel
    let asset: OledAssetSummary
    let spec: OledSpec
    var player: OledPreviewPlayer { studio.oledPreview }
    var animated: Bool { asset.frameCount > 1 }
    var range: ClosedRange<Int> { asset.recipe.frameRange(count: asset.frameCount) ?? 0...0 }
    var recipe: Binding<OledRecipe> {
        Binding(get: { studio.assets.first(where: { $0.id == asset.id })?.recipe ?? asset.recipe },
                set: { studio.editRecipe($0, for: asset.id) })
    }

    var tab: OledEditorTab {
        !animated && studio.oledEditorTab == .timeline ? .framing : studio.oledEditorTab
    }

    var tabs: some View {
        let options = OledEditorTab.allCases.filter { animated || $0 != .timeline }
        return SegmentedControlRow(options: options, selection: Binding(
            get: { tab }, set: { studio.oledEditorTab = $0 }
        )) { $0.rawValue }
    }

    @ViewBuilder var playButton: some View {
        if animated {
            let label = player.playing ? "暂停预览" : "播放预览"
            StudioChip(title: "", icon: player.playing ? "pause.fill" : "play.fill", compact: true) {
                player.playing.toggle()
            }
            .disabled(range.count == 1)
            .accessibilityLabel(label).help(label)
        }
    }

    var zoom: some View {
        OledSlider(title: "缩放", value: recipe.zoom, range: 1...4, suffix: "×")
    }

    func exportMenu(compact: Bool) -> some View {
        Menu {
            Button("导出 PNG/GIF…", systemImage: "photo") { studio.exportOledMedia(asset, spec: spec) }
            Button("导出 2× 预览…", systemImage: "plus.magnifyingglass") {
                studio.exportOledMedia(asset, spec: spec, scale: 2)
            }
            Divider()
            Button("导出素材包 (.luthier-oled)…", systemImage: "shippingbox") { studio.exportOledPackage(asset) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                Text(compact ? "导出" : "导出 PNG/GIF")
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: compact ? 11 : 12, weight: .medium))
            .padding(.horizontal, 9).frame(height: compact ? 24 : 30)
            .inspectorCard(studio.theme, radius: 15)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

struct OledStudioWorkbench: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec

    var body: some View {
        @Bindable var studio = studio
        StudioPanel(padding: 8) {
            if let asset = studio.selectedOledAsset {
                let edit = OledEdit(studio: studio, asset: asset, spec: spec)
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        StudioSectionTitle(title: asset.name, icon: "photo.on.rectangle")
                            .lineLimit(1).help(asset.name)
                        edit.tabs.frame(width: edit.animated ? 230 : 164).layoutPriority(1)
                        Spacer(minLength: 0)
                        edit.playButton
                        StudioChip(title: "精修工作室", icon: "slider.horizontal.3", compact: true) {
                            studio.showOledProEditor = true
                        }.fixedSize()
                        edit.exportMenu(compact: true)
                    }
                    Group {
                        switch edit.tab {
                        case .framing:
                            HStack(spacing: 20) {
                                OledViewport(edit: edit)
                                FramingControls(edit: edit, pro: false)
                            }
                        case .color: ColorControls(edit: edit, pro: false)
                        case .timeline: TimelineControls(edit: edit, pro: false)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(asset.id)
                }
                .padding(.horizontal, 6)
            } else {
                VStack(spacing: 9) {
                    StudioSectionTitle(title: "OLED 工作室", icon: "slider.horizontal.3")
                    Text(studio.previewNativePreset == nil ? "从素材库导入图片、GIF、视频或素材包。" :
                            "键盘正在显示内置画面。选择素材或槽位即可编辑。")
                        .font(.caption).foregroundStyle(theme.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(theme.text)
        .sheet(isPresented: $studio.showOledProEditor) {
            OledProEditorSheet(studio: studio, spec: spec)
        }
        .onDisappear { studio.showOledProEditor = false }
    }
}

struct OledProEditorSheet: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    let spec: OledSpec
    @State private var thirds = false
    @State private var pixels = false
    @GestureState private var comparing = false

    var body: some View {
        HStack(spacing: 0) {
            if let asset = studio.selectedOledAsset {
                let edit = OledEdit(studio: studio, asset: asset, spec: spec)
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        StudioSectionTitle(title: "精修工作室", icon: "slider.horizontal.3")
                        Spacer()
                        Text("\(spec.width) × \(spec.height) PX")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(theme.muted)
                    }
                    OledViewport(edit: edit, thirds: thirds, pixels: pixels)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack(spacing: 8) {
                        edit.playButton
                        Text(asset.name).fontWeight(.semibold).lineLimit(1).help(asset.name)
                        Spacer(minLength: 0)
                        if edit.animated {
                            Text("\(edit.player.index + 1) / \(asset.frameCount) 帧")
                                .monospacedDigit().foregroundStyle(theme.muted)
                        }
                    }
                    edit.zoom
                    HStack {
                        StudioChip(title: "三分线", icon: "grid", selected: thirds) { thirds.toggle() }
                        StudioChip(title: "像素网格", icon: "squareshape.split.3x3", selected: pixels) { pixels.toggle() }
                        Spacer(minLength: 4)
                        Label("按住对比原图", systemImage: "rectangle.split.2x1")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10).frame(height: 28)
                            .inspectorCard(theme, selected: comparing, radius: 14)
                            .gesture(DragGesture(minimumDistance: 0).updating($comparing) { _, state, _ in state = true })
                            .onChange(of: comparing) { edit.player.adjust(comparing ? OledRecipe() : nil) }
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(20)
                .background(theme.plate)
                theme.line.frame(width: 1)
                VStack(alignment: .leading, spacing: 18) {
                    edit.tabs
                    switch edit.tab {
                    case .framing: FramingControls(edit: edit, pro: true)
                    case .color: ColorControls(edit: edit, pro: true)
                    case .timeline: TimelineControls(edit: edit, pro: true)
                    }
                    Spacer(minLength: 0)
                    theme.line.frame(height: 1)
                    HStack {
                        edit.exportMenu(compact: false)
                        Spacer()
                        ThemedPrimaryButton("完成", icon: "checkmark") { dismiss() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(18).frame(width: 298)
            }
        }
        .frame(width: 780, height: 520)
        .font(.system(size: 12)).foregroundStyle(theme.text)
        .background(theme.surface)
        .onExitCommand { dismiss() }
        .onChange(of: studio.selectedOledAsset?.id) { dismiss() }
        .onDisappear { studio.oledPreview.adjust(nil) }
    }
}

private struct OledViewport: View {
    @Environment(\.studioTheme) private var theme
    let edit: OledEdit
    var thirds = false
    var pixels = false
    @State private var dragStart: OledRecipe?
    @State private var initialZoom: Double?

    var body: some View {
        Color.black
            .aspectRatio(Double(edit.spec.width) / Double(edit.spec.height), contentMode: .fit)
            .overlay {
                if let image = edit.player.image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none)
                } else if edit.player.isLoading {
                    ProgressView().controlSize(.small)
                }
            }
            .overlay {
                GeometryReader { proxy in
                    guides.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                            let origin = dragStart ?? edit.recipe.wrappedValue
                            dragStart = origin
                            edit.recipe.wrappedValue = origin.panned(by: value.translation, in: proxy.size,
                                                                     asset: edit.asset, spec: edit.spec)
                        }.onEnded { _ in dragStart = nil })
                        .simultaneousGesture(MagnifyGesture().onChanged { value in
                            let start = initialZoom ?? edit.recipe.wrappedValue.zoom
                            initialZoom = start
                            edit.recipe.zoom.wrappedValue = start * value.magnification
                        }.onEnded { _ in initialZoom = nil })
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(dragStart == nil ? theme.line : theme.accent).allowsHitTesting(false) }
            .accessibilityLabel("取景预览")
            .help("拖动平移画面，双指捏合缩放")
    }

    private var guides: some View {
        Canvas { context, size in
            func grid(_ columns: Int, _ rows: Int, opacity: Double) {
                var path = Path()
                for i in 1..<columns {
                    let x = size.width * CGFloat(i) / CGFloat(columns)
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for i in 1..<rows {
                    let y = size.height * CGFloat(i) / CGFloat(rows)
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(.white.opacity(opacity)), lineWidth: 0.6)
            }
            if pixels { grid(edit.spec.width, edit.spec.height, opacity: 0.28) }
            if thirds || dragStart != nil { grid(3, 3, opacity: 0.85) }
            if dragStart != nil {
                let x = size.width / 2, y = size.height / 2
                var cross = Path()
                cross.move(to: CGPoint(x: x - 7, y: y))
                cross.addLine(to: CGPoint(x: x + 7, y: y))
                cross.move(to: CGPoint(x: x, y: y - 7))
                cross.addLine(to: CGPoint(x: x, y: y + 7))
                context.stroke(cross, with: .color(.white), lineWidth: 1.2)
            }
        }
    }
}

extension OledRecipe {
    func panned(by drag: CGSize, in viewport: CGSize, asset: OledAssetSummary, spec: OledSpec) -> OledRecipe {
        let rect = OledMediaDecoder.drawRect(sourceWidth: asset.width, sourceHeight: asset.height,
                                              targetWidth: spec.width, targetHeight: spec.height, recipe: self)
        // Invert the same signed displacement used by the renderer. Letterbox space
        // and overflow have opposite signs, and SwiftUI drag coordinates start at the top.
        func delta(_ movement: CGFloat, _ visible: CGFloat, _ target: Int, _ drawn: CGFloat) -> Double {
            let travel = visible * (1 - drawn / Double(target)) / 2
            return abs(travel) < 0.001 ? 0 : movement / travel
        }
        var edited = self
        edited.panX += delta(drag.width, viewport.width, spec.width, rect.width)
        edited.panY += delta(drag.height, viewport.height, spec.height, rect.height)
        return edited
    }
}

private struct OledSlider: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var suffix = ""

    var body: some View {
        HStack(spacing: 7) {
            Text(title).foregroundStyle(theme.muted).frame(width: 38, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { value = ($0 * 100).rounded() / 100 }), in: range)
                .controlSize(.small).accessibilityLabel(title)
            Text("\(value, specifier: "%.2f")\(suffix)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .frame(width: 41, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
    }
}

private struct FramingControls: View {
    @Environment(\.studioTheme) private var theme
    let edit: OledEdit
    let pro: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: pro ? 18 : 9) {
            if pro {
                StudioSectionTitle(title: "画面适配", icon: "aspectratio")
                fits
                HStack { rotate; flip; Spacer() }
                if edit.asset.recipe.cropFit == .contain { matte }
                theme.line.frame(height: 1)
                Text("在画面上拖动取景，双指捏合缩放。")
                    .foregroundStyle(theme.muted)
                reset
            } else {
                HStack(spacing: 8) {
                    fits.frame(maxWidth: 208)
                    Spacer(minLength: 0)
                    rotate
                    flip
                    reset
                }
                HStack(spacing: 16) {
                    edit.zoom
                    if edit.asset.recipe.cropFit == .contain { matte }
                }
            }
        }
        .font(.caption)
    }

    private var fits: some View {
        SegmentedControlRow(options: OledCropFit.allCases, selection: edit.recipe.cropFit) { $0.fitTitle }
    }

    private var rotate: some View {
        StudioChip(title: "90° 旋转", icon: "rotate.right", compact: !pro) {
            edit.recipe.rotationQuarterTurns.wrappedValue += 1
        }.fixedSize()
    }

    private var flip: some View {
        StudioChip(title: "水平镜像", icon: "arrow.left.and.right", selected: edit.asset.recipe.flipHorizontal, compact: !pro) {
            edit.recipe.flipHorizontal.wrappedValue.toggle()
        }.fixedSize()
    }

    private var reset: some View {
        StudioChip(title: "居中重置", icon: "arrow.counterclockwise", compact: !pro) {
            edit.recipe.wrappedValue.resetFraming()
        }.fixedSize().disabled(edit.asset.recipe.hasDefaultFraming)
    }

    private var matte: some View {
        HStack {
            Text("背景色").foregroundStyle(theme.muted)
            ThemedColorPicker.init(title: "背景色", selection: Binding(
                get: { Color(rgb: edit.recipe.wrappedValue.background) },
                set: { edit.recipe.background.wrappedValue = $0.rgb }
            ), compact: !pro).frame(width: pro ? 138 : 34)
        }.fixedSize()
    }
}

private enum OledLook: String, CaseIterable {
    case original = "原图", vivid = "OLED 鲜艳", neon = "赛博霓虹", mono = "高反差黑白"

    func applying(to source: OledRecipe) -> OledRecipe {
        var result = source
        result.resetColor()
        switch self {
        case .original: break
        case .vivid:
            result.saturation = 1.32
            result.contrast = 1.12
            result.gamma = 1.08
            result.sharpen = 0.14
            result.dither = true
        case .neon:
            result.saturation = 1.75
            result.temperature = -0.36
            result.contrast = 1.28
            result.gamma = 1.15
            result.sharpen = 0.22
            result.dither = true
        case .mono:
            result.saturation = 0
            result.contrast = 1.55
            result.sharpen = 0.18
        }
        return result
    }
}

private struct ColorControls: View {
    let edit: OledEdit
    let pro: Bool

    var body: some View {
        if pro {
            VStack(alignment: .leading, spacing: 13) {
                sliders
                HStack { smooth; Spacer(); reset }
                StudioSectionTitle(title: "风格预设", icon: "wand.and.stars")
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]) {
                    presets
                }
            }
        } else {
            GeometryReader { proxy in
                let spacing = min(10, max(2, (proxy.size.height - 80) / 3))
                VStack(spacing: spacing) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 32), GridItem(.flexible())], spacing: spacing) {
                        sliders
                    }
                    HStack(spacing: 7) {
                        presets
                        Spacer()
                        smooth
                        reset
                    }
                }.frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var sliders: some View {
        OledSlider(title: "亮度", value: edit.recipe.brightness, range: 0.5...1.5)
        OledSlider(title: "对比度", value: edit.recipe.contrast, range: 0.5...1.8)
        OledSlider(title: "饱和度", value: edit.recipe.saturation, range: 0...2)
        OledSlider(title: "伽马", value: edit.recipe.gamma, range: 0.5...2)
        OledSlider(title: "色温", value: edit.recipe.temperature, range: -1...1)
        OledSlider(title: "锐化", value: edit.recipe.sharpen, range: 0...1)
    }

    private var presets: some View {
        ForEach(OledLook.allCases, id: \.self) { look in
            let value = look.applying(to: edit.asset.recipe)
            StudioChip(title: look.rawValue, selected: value == edit.asset.recipe, compact: !pro) {
                edit.recipe.wrappedValue = value
            }
        }
    }

    private var smooth: some View {
        Toggle("平滑过渡", isOn: edit.recipe.dither)
            .font(.caption).toggleStyle(.switch).controlSize(.mini).fixedSize()
            .help("使用 RGB565 抖动减少色带")
    }

    private var reset: some View {
        StudioChip(title: "重置色彩", icon: "arrow.counterclockwise", compact: true) {
            edit.recipe.wrappedValue.resetColor()
        }.disabled(edit.asset.recipe.hasDefaultColor)
    }
}

struct OledTimelineRates {
    let maximum: Int
    let options: [Int]
    let selected: Int?

    init(spec: DisplaySpec, seconds: Double, current: Int?) {
        let capacity = Int(exactly: floor(Double(spec.maxFrames) / max(0.05, seconds))) ?? spec.wireMaxFPS
        let limit = min(spec.wireMaxFPS, max(1, capacity))
        maximum = limit
        selected = current.map { min(limit, max(1, $0)) }
        var rates = OledImportFPSChoice.presets.filter { $0 < limit } + [limit]
        if let selected, !rates.contains(selected) { rates.append(selected) }
        options = rates.sorted()
    }
}

extension OledRecipe {
    func compensated(for spec: DisplaySpec, calibration: DisplaySlotCalibration) -> Self {
        let correction = calibration.recommendedCompensation(officialMinFrameMs: spec.minFrameMs,
                                                              wireMinFrameMs: spec.wireMinFrameMs)
        var updated = self
        updated.fpsOverride = nil
        updated.targetFPS = correction.targetFPS
        updated.playbackSpeed = correction.playbackSpeed
        return updated
    }
}

private struct TimelineControls: View {
    @Environment(\.studioTheme) private var theme
    let edit: OledEdit
    let pro: Bool

    var body: some View {
        Group {
            if pro {
                VStack(alignment: .leading, spacing: 16) {
                    StudioSectionTitle(title: "播放头", icon: "playhead")
                    playhead
                    HStack { start; Spacer(); end }
                    filmstrip
                    theme.line.frame(height: 1)
                    timing
                }
            } else {
                HStack(spacing: 14) {
                    VStack(spacing: 4) {
                        HStack(spacing: 10) { playhead; start; end }
                        filmstrip
                    }
                    theme.line.frame(width: 1, height: 74)
                    timing.frame(width: 258)
                }
            }
        }
        .font(.caption)
    }

    private var filmstrip: some View {
        OledFilmstrip(studio: edit.studio, asset: edit.asset, spec: edit.spec)
            .frame(height: 56)
    }

    private var playhead: some View {
        HStack(spacing: 5) {
            Slider(value: Binding(get: { Double(min(edit.range.upperBound, max(edit.range.lowerBound, edit.player.index))) },
                                  set: { edit.player.seek(to: Int($0)) }),
                   in: Double(edit.range.lowerBound)...Double(max(edit.range.lowerBound + 1, edit.range.upperBound)), step: 1)
                .controlSize(.small).disabled(edit.range.count == 1).accessibilityLabel("播放头")
            Text("帧 \(edit.player.index + 1)").monospacedDigit().frame(width: 44)
        }
    }

    private var start: some View {
        ThemedStepper("入点", value: Binding(get: { edit.range.lowerBound }, set: { edit.recipe.trimStart.wrappedValue = $0 }),
                      in: 0...edit.range.upperBound) { "入点 \($0 + 1)" }
    }

    private var end: some View {
        ThemedStepper("出点", value: Binding(get: { edit.range.upperBound }, set: { edit.recipe.trimEnd.wrappedValue = $0 }),
                      in: edit.range.lowerBound...(edit.asset.frameCount - 1)) { "出点 \($0 + 1)" }
    }

    private enum Rate: Hashable {
        case original, fixed(Int), legacy(Int)
    }

    private var timing: some View {
        let steps = edit.asset.timeline(for: edit.spec)
        let totalMs = Double(steps.reduce(0) { $0 + $1.delayMs })
        let average = totalMs / Double(max(1, steps.count))
        let fps = (1000 / max(1, average)).formatted(.number.precision(.fractionLength(0...1)))
        let duration = (totalMs / 1000).formatted(.number.precision(.fractionLength(1...2)))
        return VStack(alignment: .leading, spacing: pro ? 12 : 7) {
            HStack(spacing: 6) {
                frameRate
                Spacer(minLength: 0)
                speed
            }
            .disabled(edit.range.count < 2)
            HStack(spacing: 4) {
                if steps.count <= 1 {
                    Text("输出 1 帧 · 静态图片")
                } else {
                    Text("输出 \(steps.count) 帧 · \(duration)s · \(fps) FPS (\(Int(average.rounded())) ms/帧)")
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                    if average < Double(edit.spec.minFrameMs) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(theme.emphasisText)
                            .help("超过标称 \(edit.spec.officialMaxFPS) FPS，实际播放速度取决于键盘。")
                    }
                }
            }
            .foregroundStyle(theme.accentText)
            if edit.range.count > 1, let slot = edit.studio.calibratedSlot(for: edit.asset),
               let calibration = edit.studio.slotCalibrations[slot] {
                let corrected = edit.asset.recipe.compensated(for: edit.spec, calibration: calibration)
                HStack(spacing: 4) {
                    if steps.count > 1 {
                        let estimate = calibration.estimatedPlaybackMs(delays: steps.map(\.delayMs))
                        Text(String(format: "真机约 %.2fs", Double(estimate) / 1000))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                    if corrected != edit.asset.recipe {
                        StudioChip(title: "按槽位 \(slot) 校准补偿", icon: "speedometer", compact: true) {
                            edit.recipe.wrappedValue = corrected
                        }
                    } else {
                        Text("已按槽位 \(slot) 补偿").foregroundStyle(theme.muted)
                    }
                }
            }
        }
    }

    private var frameRate: some View {
        let recipe = edit.asset.recipe
        let sourceMs = edit.asset.frameDelays[edit.range].reduce(0.0) { $0 + Double(max(1, $1)) }
        let rates = OledTimelineRates(spec: edit.spec, seconds: sourceMs / 1000 / recipe.playbackSpeed, current: recipe.targetFPS)
        let selection = Binding<Rate>(get: {
            if let fps = rates.selected { return .fixed(fps) }
            if let legacy = recipe.fpsOverride { return .legacy(legacy) }
            return .original
        }, set: { value in
            var updated = edit.recipe.wrappedValue
            updated.fpsOverride = nil
            if case let .fixed(fps) = value { updated.targetFPS = fps } else { updated.targetFPS = nil }
            edit.recipe.wrappedValue = updated
        })
        return HStack(spacing: 5) {
            Text("输出帧率").foregroundStyle(theme.muted)
            ThemedSelectMenu("输出帧率", options: [.original] + rates.options.map(Rate.fixed),
                             selection: selection, compact: true) { value in
                switch value {
                case .original: "原始"
                case let .fixed(fps): "\(fps) FPS"
                case let .legacy(fps): "旧 \(fps) FPS"
                }
            }
        }.fixedSize()
        .help("保持时长，按时间均匀取帧。当前槽位上限 \(rates.maximum) FPS。")
    }

    private var speed: some View {
        let speeds = Set([0.5, 1, 1.5, 2, 3, 4, edit.asset.recipe.playbackSpeed]).sorted()
        return HStack(spacing: 5) {
            Text("倍速补偿").foregroundStyle(theme.muted)
            ThemedSelectMenu("倍速补偿", options: speeds,
                             selection: Binding(get: { edit.asset.recipe.playbackSpeed }, set: { value in
                var updated = edit.recipe.wrappedValue
                updated.fpsOverride = nil
                updated.playbackSpeed = value
                edit.recipe.wrappedValue = updated
            }), compact: true) { "\($0.formatted(.number.precision(.fractionLength(0...2))))×" }
        }.fixedSize()
        .help("键盘播放偏慢时可提高倍速，超过刷新能力时自动抽帧。")
    }
}
