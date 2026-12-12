import KeyboardKit
import OledStudio
import SwiftUI
import UniformTypeIdentifiers

private extension PixelTool {
    var icon: String {
        switch self {
        case .brush: "paintbrush"
        case .eraser: "eraser"
        case .fill: "drop.fill"
        case .picker: "eyedropper"
        }
    }
}

struct PixelEditorView: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: DisplaySpec

    private struct Stroke {
        let id = UUID()
        let tool: PixelTool
        var previous: MatrixGrid.Cell?
    }

    @State private var stroke: Stroke?
    @State private var hover: MatrixGrid.Cell?
    @State private var onionSkin = false
    @State private var importing = false

    private var color: Binding<Color> {
        Binding(get: { Color(rgb: studio.pixelColor) }, set: {
            studio.pixelColor = $0.rgb
            if studio.pixelTool != .fill { studio.pixelTool = .brush }
        })
    }

    private var presets: [OledAssetSummary] {
        let available = Set(studio.displayAssets.map(\.id))
        return OledAssetRepository.dotMatrixBuiltIns.filter { available.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let editor = studio.pixelEditor {
                HStack(spacing: 6) {
                    Text(editor.name).fontWeight(.medium).lineLimit(1).help(editor.name)
                    Spacer(minLength: 0)
                    Toggle("洋葱皮", isOn: $onionSkin).toggleStyle(.switch).controlSize(.mini)
                        .help("从第二帧起，在画板上叠加上一帧的轮廓")
                }
                .font(.caption)
                board(editor)
                tools(editor)
                frameControls(editor)
                saveStatus(editor)
            } else if let error = studio.oledPreview.error {
                Text(error).font(.caption).foregroundStyle(theme.emphasisText)
            } else if studio.displayAssets.isEmpty {
                Text("新建空白画板，或导入图片和动画。").font(.caption).foregroundStyle(theme.muted)
            } else {
                ProgressView("正在载入画板").controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(theme.text)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            switch result {
            case let .success(url): studio.importMedia(url, crop: .cover)
            case let .failure(error): studio.present(error)
            }
        }
        .background {
            WindowKeyMonitor { event in
                guard !studio.isUploading, studio.pixelEditor != nil,
                      event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
                switch event.modifierFlags.intersection([.command, .option, .control, .shift]) {
                case .command: studio.undoPixelEdit()
                case [.command, .shift]: studio.redoPixelEdit()
                default: return false
                }
                return true
            }
        }
    }

    @ViewBuilder private var header: some View {
        HStack(spacing: 8) {
            StudioSectionTitle(title: "点阵画板", icon: "square.grid.3x3.fill")
            Spacer(minLength: 0)
            if !presets.isEmpty {
                Menu("表情") {
                    ForEach(presets) { asset in
                        Button(asset.name) { studio.previewOledAsset(asset.id) }
                    }
                }
                .fixedSize().controlSize(.small)
                .accessibilityLabel("载入表情")
            }
            StudioChip(title: "新建空白", icon: "plus", compact: true) { studio.createPixelAsset() }
        }
        HStack {
            StudioChip(title: "导入图片/GIF", icon: "photo.badge.plus", compact: true) { importing = true }
                .disabled(studio.importMediaTask != nil)
            Text(studio.importMediaTask == nil ? "按 \(spec.width) × \(spec.height) 点阵像素采样" : "正在导入…")
                .font(.caption).foregroundStyle(theme.muted)
        }
    }

    private func board(_ editor: PixelEditor) -> some View {
        GeometryReader { geometry in
            let grid = MatrixGrid(spec: spec, size: geometry.size)
            MatrixLEDPanel(spec: spec, rgba: editor.frame.rgba)
                .overlay {
                    if onionSkin, editor.index > 0 {
                        outlines(editor.frames[editor.index - 1].rgba, grid: grid)
                    }
                    if let hover {
                        let center = grid.center(x: hover.x, y: hover.y)
                        RoundedRectangle(cornerRadius: grid.pitch * 0.25)
                            .strokeBorder(studio.pixelTool == .eraser ? .white : color.wrappedValue, lineWidth: 1.5)
                            .frame(width: grid.pitch, height: grid.pitch)
                            .position(center)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { draw(at: grid.cell(at: $0.location)) }
                    .onEnded { _ in stroke = nil })
                .onDisappear { stroke = nil; hover = nil }
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(point): hover = grid.cell(at: point)
                    case .ended: hover = nil
                    }
                }
                .accessibilityChildren {
                    ZStack(alignment: .topLeading) {
                        ForEach(0..<spec.height, id: \.self) { y in
                            ForEach(0..<spec.width, id: \.self) { x in
                                Button { studio.applyPixelTool(x: x, y: y) } label: { Color.clear }
                                    .buttonStyle(.plain)
                                    .frame(width: grid.pitch, height: grid.pitch)
                                    .position(grid.center(x: x, y: y))
                                    .accessibilityLabel("第 \(y + 1) 行第 \(x + 1) 列")
                            }
                        }
                    }
                }
        }
        .aspectRatio(CGFloat(spec.width) / CGFloat(spec.height), contentMode: .fit)
        .frame(maxHeight: 182)
        .padding(7)
        .background(.black, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(theme.line).allowsHitTesting(false) }
        .shadow(color: theme.accent.opacity(0.2), radius: 8, y: 3)
        .frame(maxWidth: .infinity)
    }

    private func outlines(_ pixels: [UInt8], grid: MatrixGrid) -> some View {
        Canvas { context, _ in
            guard pixels.count == spec.width * spec.height * 4 else { return }
            let radius = grid.pitch * 0.42
            for y in 0..<spec.height {
                for x in 0..<spec.width {
                    let i = (y * spec.width + x) * 4
                    guard pixels[i + 3] > 0, max(pixels[i], pixels[i + 1], pixels[i + 2]) > 0 else { continue }
                    let center = grid.center(x: x, y: y)
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
                    let path = Path(roundedRect: rect, cornerRadius: radius * 0.65)
                    let tint = Color(rgb: RGB(pixels[i], pixels[i + 1], pixels[i + 2]))
                    context.stroke(path, with: .color(tint.opacity(0.52)), lineWidth: 1.5)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(at cell: MatrixGrid.Cell?) {
        guard let cell else { stroke?.previous = nil; return }
        // A picker returns to the brush immediately, but the same drag must never paint.
        if let stroke, stroke.tool == .picker || stroke.tool == .fill { return }
        var current = stroke ?? Stroke(tool: studio.pixelTool)
        cell.stroke(from: current.previous) { x, y in
            studio.applyPixelTool(x: x, y: y, stroke: current.id)
        }
        current.previous = cell
        stroke = current
    }

    private func tools(_ editor: PixelEditor) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 5) {
                ColorPicker("画笔颜色", selection: color, supportsOpacity: false).labelsHidden()
                Spacer(minLength: 0)
                ForEach(PixelTool.allCases, id: \.self) { tool in
                    StudioChip(title: tool.rawValue, icon: tool.icon, selected: studio.pixelTool == tool, compact: true) {
                        studio.pixelTool = tool
                    }
                }
            }
            PaletteGrid(color: color)
            HStack(spacing: 5) {
                StudioChip(title: "水平镜像", icon: "arrow.left.and.right", compact: true) { studio.mirrorPixelFrame() }
                StudioChip(title: "清空本帧", compact: true) { studio.clearPixelFrame() }
                Spacer(minLength: 0)
                StudioChip(title: "撤销", icon: "arrow.uturn.backward", compact: true) { studio.undoPixelEdit() }
                    .disabled(!editor.canUndo).help("撤销 ⌘Z")
                StudioChip(title: "重做", icon: "arrow.uturn.forward", compact: true) { studio.redoPixelEdit() }
                    .disabled(!editor.canRedo).help("重做 ⇧⌘Z")
            }
        }
    }

    private func frameControls(_ editor: PixelEditor) -> some View {
        let playing = studio.oledPreview.playing
        let count = editor.frames.count
        let durations = [spec.minFrameMs] + [50, 100, 200, 300, 500, 1000].filter { $0 > spec.minFrameMs }
        let frame = Binding(get: { editor.index + 1 }, set: { studio.selectPixelFrame($0 - 1) })
        let delay = Binding(get: { editor.frame.delayMs }, set: { studio.setPixelDuration($0) })
        return VStack(spacing: 7) {
            HStack(spacing: 5) {
                StudioChip(title: playing ? "暂停" : "播放", icon: playing ? "pause.fill" : "play.fill",
                           selected: playing, compact: true) { studio.oledPreview.playing.toggle() }
                    .disabled(count < 2)
                Spacer(minLength: 0)
                ThemedStepper("当前帧", value: frame, in: 1...count) { "\($0) / \(count)" }
                Spacer(minLength: 0)
                StudioChip(title: "", icon: "plus", compact: true) { studio.addPixelFrame() }
                    .disabled(count >= spec.maxFrames)
                    .help("插入空白帧").accessibilityLabel("插入空白帧")
                StudioChip(title: "", icon: "plus.square.on.square", compact: true) { studio.duplicatePixelFrame() }
                    .disabled(count >= spec.maxFrames)
                    .help("复制当前帧").accessibilityLabel("复制当前帧")
                StudioChip(title: "", icon: "trash", compact: true) { studio.deletePixelFrame() }
                    .disabled(count <= 1)
                    .help("删除当前帧").accessibilityLabel("删除当前帧")
            }
            InspectorFormGrid {
                FormRow("帧时长") {
                    HStack(spacing: 6) {
                        ThemedStepper("帧时长", value: delay, in: spec.minFrameMs...Int(UInt16.max)) { "\($0) ms" }
                        Menu("快选") {
                            ForEach(durations, id: \.self) { ms in
                                Button("\(ms) ms") { studio.setPixelDuration(ms) }
                            }
                        }
                        .fixedSize().accessibilityLabel("快选帧时长")
                    }
                }
            }
            frameStrip(editor)
        }
    }

    private func frameStrip(_ editor: PixelEditor) -> some View {
        HStack(spacing: 6) {
            StudioChip(title: "前移", compact: true) { studio.movePixelFrame(to: editor.index - 1) }
                .disabled(editor.index == 0).help("当前帧前移一位")
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 5) {
                        ForEach(editor.frames.indices, id: \.self) { i in
                            let selected = i == editor.index
                            Button { studio.selectPixelFrame(i) } label: {
                                VStack(spacing: 2) {
                                    MatrixLEDPanel(spec: spec, rgba: editor.frames[i].rgba)
                                        .frame(width: 31, height: 31).clipShape(.rect(cornerRadius: 4))
                                    Text("\(i + 1)").font(.caption2.monospacedDigit())
                                        .foregroundStyle(selected ? theme.accentText : theme.muted)
                                }
                                .padding(4)
                                .background(selected ? theme.accent.opacity(0.12) : theme.surface, in: .rect(cornerRadius: 7))
                                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? theme.accent : theme.line) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("第 \(i + 1) 帧，\(editor.frames[i].delayMs) 毫秒")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: editor.index, initial: true) { reader.scrollTo(editor.index, anchor: .center) }
            }
            .frame(height: 56)
            StudioChip(title: "后移", compact: true) { studio.movePixelFrame(to: editor.index + 1) }
                .disabled(editor.index == editor.frames.count - 1).help("当前帧后移一位")
        }
    }

    private func saveStatus(_ editor: PixelEditor) -> some View {
        HStack {
            Text(editor.isPreset ? "编辑表情时会自动创建副本。" : studio.pixelSaveStatus)
                .font(.caption).foregroundStyle(studio.pixelSaveFailed ? theme.emphasisText : theme.muted)
            if studio.pixelSaveFailed {
                Spacer(minLength: 0)
                StudioChip(title: "重试", icon: "arrow.clockwise", compact: true) { studio.retryPixelSave() }
            }
        }
    }
}
