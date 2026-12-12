import AppKit
import KeyboardKit
import LightingEngine
import SwiftUI

struct LightingWorkspace: View {
    enum Page: String, CaseIterable {
        case onboard = "键盘灯效"
        case live = "动态光效"
        case frames = "自定义动画"
        case oled = "OLED 屏幕"
    }

    private enum Tool: String, CaseIterable {
        case brush = "画笔", eraser = "橡皮", fill = "填充", picker = "吸管"

        var icon: String {
            switch self {
            case .brush: "paintbrush.pointed"
            case .eraser: "eraser"
            case .fill: "paintbrush.fill"
            case .picker: "eyedropper"
            }
        }
    }

    @Environment(\.studioTheme) private var theme
    @Environment(\.undoManager) private var windowUndo
    let studio: StudioModel
    @State private var page = Page.live
    @State private var tool = Tool.brush
    private enum Start: String, CaseIterable {
        case canvas = "当前画布", flow = "渐变流动", breath = "呼吸预设", blank = "空白动画"
    }
    @State private var start = Start.canvas
    @State private var creating = false
    @State private var renaming = false
    @FocusState private var editingName: Bool
    @State private var name = ""
    @State private var previousTool = Tool.brush
    @State private var sampled = false
    @State private var fillScope = FillScope.row
    @State private var macPage = Page.live
    @State private var selectedSlots = Set<String>()
    @State private var shader = PerKeyShaderMode.auroraWave
    private var effect: EffectKind? { studio.editingEffect?.kind }
    @State private var brightness = 0.8
    @State private var speed = 1.0
    @State private var clipID: UUID?
    @State private var frameID: UUID?
    @State private var canvasPlayback = false
    @State private var previewStart = Date.now
    @State private var stroke: KeyframeClip?
    @State private var fallbackUndo = UndoManager()
    @State private var undoRevision = 0
    @State private var ripples: [KeyRipple] = []

    private var undo: UndoManager { windowUndo ?? fallbackUndo }
    private var clips: [KeyframeClip] { studio.clips.filter { $0.templateID == studio.template?.id } }
    private var clip: KeyframeClip? { clips.first { $0.id == clipID } ?? clips.first }
    private var frame: Keyframe? { clip?.frames.first { $0.id == frameID } ?? clip?.frames.first }
    private var primary: Binding<Color> {
        Binding(get: { Color(rgb: studio.lightPrimary) }, set: { studio.lightPrimary = $0.rgb })
    }
    private var secondary: Binding<Color> {
        Binding(get: { Color(rgb: studio.lightSecondary) }, set: { studio.lightSecondary = $0.rgb })
    }
    private var liveSettings: LightingScheduler.Settings {
        .init(mode: page == .frames ? .keyframeClip : shader, primary: studio.lightPrimary,
              secondary: studio.lightSecondary, speed: speed, clip: clip, brightness: brightness)
    }
    private var canvasBrightness: Binding<Double> {
        if studio.playback == .playing(PlaybackSource(liveSettings)) {
            return Binding(get: { studio.directBrightness }, set: { studio.setDirectBrightness($0) })
        }
        return $brightness
    }

    var body: some View {
        if let template = studio.template {
            workspaceContent(template)
                .modifier(LightingSyncBindings(studio: studio, page: $page, clipID: $clipID, frameID: $frameID,
                                               previewStart: $previewStart, ripples: $ripples, shader: shader,
                                               effect: effect, speed: speed, clip: clip,
                                               template: template, liveSettings: liveSettings))
        }
    }

    private func workspaceContent(_ template: KeyboardTemplate) -> some View {
        StudioWorkspace {
            toolbar(template)
        } stage: {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animatesCanvas)) { timeline in
                KeyboardStage(studio: studio, template: template, canvas: canvas(template, now: timeline.date))
            }
        } workbench: {
            if page == .oled, let spec = template.oled { OledTrimmer(studio: studio, spec: spec) }
            else if page == .frames { timeline }
        } inspector: {
            if page == .oled, let spec = template.oled {
                VStack(alignment: .leading, spacing: 20) { OledInspector(studio: studio, spec: spec, selectedSlots: $selectedSlots) }
                    .modifier(OledPreviewBinding(studio: studio, spec: spec))
            }
            else { lightInspector(template) }
        } inspectorFooter: {
            if page == .oled, let spec = template.oled, studio.capability((any OledSlots).self) != nil {
                OledSyncFooter(studio: studio, spec: spec, selectedSlots: $selectedSlots)
            }
        }
        .onChange(of: page) { _, value in
            if value == .live || value == .frames { macPage = value }
            if value != .frames { canvasPlayback = false; renaming = false }
        }
        .onChange(of: tool) { _, value in
            if value == .brush || value == .fill { previousTool = value }
        }
    }

    private func toolbar(_ template: KeyboardTemplate) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                let pages: [Page] = (studio.effectDescriptors.isEmpty ? [] : [.onboard]) + [.live] + (template.oled == nil ? [] : [.oled])
                SegmentedControlRow(options: pages, selection: Binding(
                    get: { page == .frames ? .live : page },
                    set: { page = $0 == .live ? macPage : $0 }
                )) { $0 == .live ? "Mac 动画" : $0.rawValue }
                .frame(maxWidth: 340)
                Spacer(minLength: 4)
                if !studio.isDirect || studio.hardwareActivity == .restoringLighting {
                    Text(statusLabel).font(.caption).foregroundStyle(theme.muted).lineLimit(1)
                }
            }
            if page == .live || page == .frames {
                SegmentedControlRow(options: [Page.live, .frames], selection: $page) { $0.rawValue }
                    .frame(width: 230)
            }
            if page == .frames {
                HStack(spacing: 4) {
                    ForEach(Tool.allCases, id: \.self) { item in
                        StudioChip(title: item.rawValue, icon: item.icon, selected: tool == item) { tool = item }
                    }
                    Spacer()
                    undoButtons
                }
            }
        }
    }

    private var undoButtons: some View {
        let _ = undoRevision
        return HStack(spacing: 4) {
            StudioChip(title: "", icon: "arrow.uturn.backward") { undo.undo(); undoRevision += 1 }
                .disabled(!undo.canUndo)
                .accessibilityLabel("撤销")
                .help("撤销 ⌘Z")
            StudioChip(title: "", icon: "arrow.uturn.forward") { undo.redo(); undoRevision += 1 }
                .disabled(!undo.canRedo)
                .accessibilityLabel("重做")
                .help("重做 ⇧⌘Z")
        }
    }

    private var statusLabel: String {
        if studio.playback == .starting { return "正在启动播放…" }
        if case .failed = studio.playback { return "播放异常" }
        switch studio.hardwareActivity {
        case .directLighting:
            if let link = studio.device?.identity.link {
                return studio.demo ? "演示播放 · \(LightingScheduler.frameRate(for: link)) FPS 上限"
                    : "\(LightingScheduler.frameRate(for: link)) FPS \(studio.connectionTitle)"
            }
        case .restoringLighting: return "正在恢复键盘灯效…"
        case .oledSyncing: return "OLED 正在同步"
        case .oledSpectrum: return "OLED · 实时频谱"
        case .oledInteraction: return "OLED · 双槽互动"
        case .idle: break
        }
        if page == .onboard { return "键盘灯效" }
        if page == .oled { return studio.activeOledSlot.map { "OLED · Slot \($0)" } ?? "OLED · 本机预览" }
        return "画布预览"
    }

    private var animatesCanvas: Bool {
        if page == .onboard { return effect?.descriptor.hasSpeed == true }
        if studio.playback == .playing(PlaybackSource(liveSettings)) { return false }
        return page == .live || (page == .frames && canvasPlayback)
    }

    private func canvas(_ template: KeyboardTemplate, now: Date) -> KeycapCanvas {
        let settings = liveSettings
        let colors: [String: RGB]
        if page == .frames && clip == nil {
            colors = PerKeyShader.render(time: 0, layout: template.layout, events: [], mode: shader,
                                         primary: settings.primary, secondary: settings.secondary, speed: speed, brightness: brightness)
        } else if page == .frames && !canvasPlayback {
            colors = PerKeyShader.render(time: 0, layout: template.layout, events: [], mode: .paint,
                                         primary: settings.primary, secondary: settings.secondary,
                                         speed: 1, paint: frame?.colors ?? [:], brightness: brightness)
        } else if page == .onboard, let boardEffect = studio.editingEffect {
            colors = PerKeyShader.renderOnboard(boardEffect, time: now.timeIntervalSince(previewStart),
                                                layout: template.layout, events: ripples)
        } else if (page == .live || page == .frames), studio.playback == .playing(PlaybackSource(settings)), !studio.liveColors.isEmpty {
            colors = studio.liveColors
        } else if page == .live || page == .frames {
            colors = PerKeyShader.render(time: now.timeIntervalSince(previewStart), layout: template.layout,
                                         events: ripples, mode: settings.mode, primary: settings.primary,
                                         secondary: settings.secondary, speed: settings.speed,
                                         clip: settings.clip, brightness: settings.brightness)
        } else {
            colors = [:]
        }
        return KeycapCanvas(layout: template.layout, mode: page == .frames ? .paint : .lightingPreview,
                            colors: colors, pressedKeys: studio.pressedKeys,
                            oledPreview: studio.oledPreview, slotLabel: studio.previewSlotLabel,
                            oledSelected: page == .oled, onOLED: { page = .oled },
                            onOLEDDoubleTap: { page = .oled; studio.cycleOledSlot() },
                            onPaintFinished: finishStroke) { key in
            paint(key, layout: template.layout)
        }
    }

    private var timeline: some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    clipControls
                    Spacer(minLength: 4)
                    StudioChip(title: "画布预览", icon: canvasPlayback ? "pause.fill" : "play.fill", selected: canvasPlayback) {
                        page = .frames
                        previewStart = .now
                        canvasPlayback.toggle()
                    }
                    if studio.capability((any PerKeyLighting).self) != nil && !studio.isDirect {
                        StudioChip(title: "在键盘上播放", icon: "play.fill") {
                            var settings = liveSettings
                            settings.clip = ensureClip()
                            studio.startLighting(settings)
                        }
                    }
                }
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 7) {
                            ForEach(Array((clip?.frames ?? []).enumerated()), id: \.element.id) { index, item in
                                frameCard(item, index: index).id(item.id)
                            }
                            StudioChip(title: "新增帧", icon: "plus") { addFrame(copy: false) }
                        }
                    }
                    .frame(height: 80)
                    .scrollIndicators(.hidden)
                    .onChange(of: frameID) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
                frameControls
            }
        }
        .background { WindowKeyMonitor(handle: shortcut) }
    }

    private var clipControls: some View {
        HStack(spacing: 5) {
            if let clip {
                if renaming {
                    TextField("动画名称", text: $name)
                        .frame(maxWidth: 135).focused($editingName)
                        .onAppear { editingName = true }
                        .onSubmit {
                            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !title.isEmpty { editClip { $0.name = title } }
                            renaming = false
                        }
                        .onExitCommand { renaming = false }
                        .onChange(of: editingName) { if !editingName { renaming = false } }
                } else {
                    Text(clip.name).font(.headline).lineLimit(1).frame(maxWidth: 135, alignment: .leading)
                        .onTapGesture(count: 2) { name = clip.name; renaming = true }
                        .help("双击重命名")
                }
                Menu {
                    ForEach(clips) { item in
                        Button(item.name) {
                            renaming = false
                            clipID = item.id
                            frameID = item.frames.first?.id
                            canvasPlayback = false
                        }
                    }
                    Divider()
                    Button("重命名") { name = clip.name; renaming = true }
                    Button("删除当前动画", role: .destructive) {
                        studio.deleteClip(clip.id)
                        clipID = nil
                        frameID = nil
                        renaming = false
                        canvasPlayback = false
                    }
                } label: { Image(systemName: "chevron.down") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("切换动画")
            }
            StudioChip(title: "新建动画", icon: "plus") {
                renaming = false
                start = .canvas
                name = "灯光动画 \(clips.count + 1)"
                creating = true
            }
            .popover(isPresented: $creating) {
                InspectorSection("新建动画") {
                    InspectorFormGrid {
                        FormRow("名称") { TextField("动画名称", text: $name) }
                        FormRow("起点") {
                            Picker("起点", selection: $start) {
                                ForEach(Start.allCases, id: \.self) { Text($0.rawValue) }
                            }
                        }
                    }
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("创建动画") {
                        newClip(title, start: start)
                        creating = false
                    }.keyboardShortcut(.defaultAction).disabled(title.isEmpty)
                }.frame(width: 300).padding()
            }
        }
    }

    private func frameCard(_ item: Keyframe, index: Int) -> some View {
        let active = frame?.id == item.id
        return VStack(spacing: 4) {
            Button {
                frameID = item.id
                canvasPlayback = false
            } label: {
                if let layout = studio.template?.layout {
                    KeyframeThumbnail(layout: layout, colors: item.colors).equatable()
                }
            }
            .buttonStyle(.plain).accessibilityLabel("帧 \(index + 1)")
            .accessibilityAddTraits(active ? .isSelected : [])
            HStack {
                Text("帧 \(index + 1)")
                Spacer()
                FrameDurationButton(frame: item, link: studio.device?.identity.link) { ms, all in
                    editClip { clip in
                        for i in clip.frames.indices where all || clip.frames[i].id == item.id {
                            clip.frames[i].holdMs = ms
                        }
                    }
                }
            }.font(.caption.monospacedDigit()).frame(width: 104)
        }
        .padding(7).inspectorCard(theme, selected: active)
    }

    private var frameControls: some View {
        HStack(spacing: 5) {
            if let frame, let clip, let index = clip.frames.firstIndex(where: { $0.id == frame.id }) {
                StudioChip(title: "", icon: "arrow.left") { reorder(frame.id, by: -1) }
                    .disabled(index == 0).accessibilityLabel("帧左移")
                StudioChip(title: "", icon: "arrow.right") { reorder(frame.id, by: 1) }
                    .disabled(index == clip.frames.count - 1).accessibilityLabel("帧右移")
                StudioChip(title: "复制帧", icon: "plus.square.on.square") { addFrame(copy: true) }
                StudioChip(title: "删除帧", icon: "trash") {
                    guard clip.frames.count > 1 else { return }
                    let next = clip.frames[index > 0 ? index - 1 : 1].id
                    editClip { $0.frames.removeAll { $0.id == frame.id } }
                    frameID = next
                    canvasPlayback = false
                }
                .disabled(clip.frames.count <= 1)
            }
            Spacer(minLength: 0)
            Toggle("帧间插值", isOn: Binding(get: { clip?.interpolate ?? false }, set: { value in
                editClip { $0.interpolate = value }
            })).toggleStyle(.switch).controlSize(.mini).font(.caption).disabled(clip == nil)
        }
    }

    @discardableResult
    private func newClip(_ title: String? = nil, start: Start = .canvas) -> KeyframeClip {
        var file = KeyframeClip(name: title ?? "灯光动画 \(clips.count + 1)", templateID: studio.template?.id ?? "")
        if let layout = studio.template?.layout {
            func render(_ mode: PerKeyShaderMode, time: Double) -> [String: RGB] {
                PerKeyShader.render(time: time, layout: layout, events: [], mode: mode, primary: studio.lightPrimary,
                                    secondary: studio.lightSecondary, speed: 1)
            }
            switch start {
            case .canvas:
                if canvasPlayback, let clip {
                    let ms = Date.now.timeIntervalSince(previewStart) * 1000
                    file.frames[0].colors = clip.sample(at: ms, keys: layout.keys.map(\.id))
                } else { file.frames[0].colors = frame?.colors ?? render(shader, time: 0) }
            case .flow, .breath:
                let cycle = start == .flow ? 1 / 0.17 : 2 * Double.pi / 2.3
                file.frames = (0..<16).map { i in
                    Keyframe(colors: render(start == .flow ? .prismRainbow : .breathingGlow, time: Double(i) * cycle / 16))
                }
                file.interpolate = true
            case .blank: break
            }
        }
        if title != nil { tool = .brush }
        canvasPlayback = false
        studio.saveClip(file)
        clipID = file.id
        frameID = file.frames.first?.id
        page = .frames
        return file
    }

    private func ensureClip() -> KeyframeClip { clip ?? newClip() }

    private func editClip(recordUndo: Bool = true, _ edit: (inout KeyframeClip) -> Void) {
        let original = ensureClip()
        var updated = original
        edit(&updated)
        guard updated != original else { return }
        if recordUndo { registerUndo(original, replacing: updated) }
        studio.saveClip(updated)
    }

    private func registerUndo(_ old: KeyframeClip, replacing new: KeyframeClip) {
        Self.registerUndo(on: undo, studio: studio, old: old, new: new)
        undoRevision += 1
    }

    private static func registerUndo(on manager: UndoManager, studio: StudioModel,
                                     old: KeyframeClip, new: KeyframeClip) {
        manager.registerUndo(withTarget: studio) { target in
            MainActor.assumeIsolated {
                target.saveClip(old)
                registerUndo(on: manager, studio: target, old: new, new: old)
            }
        }
        manager.setActionName("编辑动态帧")
    }

    private func addFrame(copy: Bool) {
        if clip == nil { newClip(start: copy ? .canvas : .blank); return }
        let source = frame
        let new = Keyframe(holdMs: copy ? source?.holdMs ?? 120 : 120, colors: copy ? source?.colors ?? [:] : [:])
        editClip { clip in
            let index = clip.frames.firstIndex { $0.id == source?.id }.map { $0 + 1 } ?? clip.frames.count
            clip.frames.insert(new, at: index)
        }
        frameID = new.id
        page = .frames
        canvasPlayback = false
    }

    private func reorder(_ id: UUID, by offset: Int) {
        editClip {
            guard let index = $0.frames.firstIndex(where: { $0.id == id }),
                  $0.frames.indices.contains(index + offset) else { return }
            $0.frames.swapAt(index, index + offset)
        }
    }

    private func paint(_ key: KeyDescriptor, layout: KeyboardLayout) {
        canvasPlayback = false
        let original = ensureClip()
        guard let item = frame, let index = original.frames.firstIndex(where: { $0.id == item.id }) else { return }
        guard !sampled else { return }
        if tool == .picker || NSEvent.modifierFlags.contains(.option) {
            sampled = true
            if tool == .picker { tool = previousTool }
            studio.lightPrimary = item.colors[key.id] ?? RGB(0, 0, 0)
            return
        }
        if stroke == nil { stroke = original }
        editClip(recordUndo: false) {
            switch tool {
            case .brush: $0.frames[index].colors[key.id] = studio.lightPrimary
            case .eraser: $0.frames[index].colors.removeValue(forKey: key.id)
            case .fill:
                for target in layout.keys where fillScope.includes(target, from: key) {
                    $0.frames[index].colors[target.id] = studio.lightPrimary
                }
            case .picker: break
            }
        }
    }

    private func finishStroke() {
        defer { stroke = nil; sampled = false }
        if let stroke, let clip, stroke != clip { registerUndo(stroke, replacing: clip) }
    }

    private func shortcut(_ event: NSEvent) -> Bool {
        guard !renaming, !creating else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command && key == "d" { addFrame(copy: true); return true }
        if key == "z", flags == .command || flags == [.command, .shift] {
            if flags.contains(.shift) { undo.redo() } else { undo.undo() }
            undoRevision += 1
            return true
        }
        guard flags.isEmpty else { return false }
        switch key {
        case "b": tool = .brush
        case "g": tool = .fill
        case "e": tool = .eraser
        case " ":
            if !event.isARepeat { canvasPlayback.toggle(); previewStart = .now }
        default:
            guard let clip, let i = clip.frames.firstIndex(where: { $0.id == frame?.id }),
                  event.specialKey == .leftArrow || event.specialKey == .rightArrow else { return false }
            let next = i + (event.specialKey == .leftArrow ? -1 : 1)
            if clip.frames.indices.contains(next) { frameID = clip.frames[next].id; canvasPlayback = false }
        }
        return true
    }

    private func patterns(_ layout: KeyboardLayout) -> some View {
        InspectorSection("图案", icon: "square.on.square") {
            HStack {
                ForEach([true, false], id: \.self) { horizontal in
                    InspectorActionTile(title: horizontal ? "水平镜像" : "垂直镜像",
                                        icon: horizontal ? "arrow.left.and.right" : "arrow.up.and.down") {
                        guard let frame else { return }
                        editClip { clip in
                            if let i = clip.frames.firstIndex(where: { $0.id == frame.id }) {
                                clip.frames[i].colors = FramePattern.mirror(frame.colors, layout: layout, horizontal: horizontal)
                            }
                        }
                        canvasPlayback = false
                    }
                }
            }.disabled(frame == nil)
            InspectorActionTile(title: "生成过渡帧", icon: "square.stack.3d.forward.dottedline") {
                guard let frame, let clip, let i = clip.frames.firstIndex(where: { $0.id == frame.id }) else { return }
                let new = FramePattern.transition(from: frame, to: clip.frames[(i + 1) % clip.frames.count])
                editClip { $0.frames.insert(new, at: i + 1) }
                frameID = new.id
                canvasPlayback = false
            }.disabled((clip?.frames.count ?? 0) < 2)
        }
    }

    @ViewBuilder private func lightInspector(_ template: KeyboardTemplate) -> some View {
        if page == .onboard {
            OnboardInspector(studio: studio)
        } else {
            InspectorSection("Mac 动画", icon: "sparkles") {
                Text("由 Mac 实时播放，退出 App 后恢复键盘灯效").font(.system(size: 11)).foregroundStyle(theme.muted)
                if page == .live {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                        ForEach(PerKeyShaderMode.allCases.filter { $0 != .keyframeClip && $0 != .paint }, id: \.self) { mode in
                            EffectCard(title: mode.title, english: mode.english, selected: shader == mode) { shader = mode }
                        }
                    }
                }
                InspectorFormGrid {
                    if page == .frames && tool == .fill {
                        FormRow("填充范围") { SegmentedControlRow(options: FillScope.allCases, selection: $fillScope) { $0.rawValue } }
                    }
                    FormRow(page == .frames ? "画笔颜色" : "主色") {
                        ColorPicker("主色", selection: primary, supportsOpacity: false)
                    }
                    if page == .live {
                        FormRow("辅色") { ColorPicker("辅色", selection: secondary, supportsOpacity: false) }
                        FormRow("速率") { Slider(value: $speed, in: 0.25...3) }
                    }
                    FormRow("动画亮度") {
                        HStack {
                            Slider(value: canvasBrightness, in: 0...1)
                            Text("\(Int((canvasBrightness.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 38)
                        }
                    }
                }
                PaletteGrid(color: primary)
                if page == .live && template.capabilities.perKeyDirect && !studio.isDirect {
                    Button("在键盘上播放", systemImage: "play.fill") { studio.startLighting(liveSettings) }
                        .buttonStyle(.borderedProminent)
                }
            }
            if page == .frames { patterns(template.layout) }
        }
    }
}

private struct LightingSyncBindings: ViewModifier {
    let studio: StudioModel
    @Binding var page: LightingWorkspace.Page
    @Binding var clipID: UUID?
    @Binding var frameID: UUID?
    @Binding var previewStart: Date
    @Binding var ripples: [KeyRipple]
    let shader: PerKeyShaderMode
    let effect: EffectKind?
    let speed: Double
    let clip: KeyframeClip?
    let template: KeyboardTemplate
    let liveSettings: LightingScheduler.Settings

    func body(content: Content) -> some View {
        content
            .onChange(of: studio.selection, initial: true) { _, _ in
                clipID = nil
                frameID = nil
                page = studio.effectDescriptors.isEmpty ? .live : .onboard
            }
            .onChange(of: studio.openOledWorkspace, initial: true) { _, opened in
                if opened {
                    studio.openOledWorkspace = false
                    if template.oled != nil { page = .oled }
                }
            }
            .onChange(of: page) { _, _ in
                previewStart = .now
                ripples.removeAll()
            }
            .onChange(of: effect) { _, _ in
                previewStart = .now
                ripples.removeAll()
            }
            .onChange(of: shader) { _, _ in syncLive() }
            .onChange(of: speed) { _, _ in syncLive() }
            .onChange(of: studio.lightPrimary) { _, _ in syncLive() }
            .onChange(of: studio.lightSecondary) { _, _ in syncLive() }
            .onChange(of: clip) { _, _ in
                if page == .frames { studio.updateLighting(liveSettings) }
            }
            .onChange(of: studio.pressedKeys) { old, current in
                guard (page == .live && shader == .typingRipple) ||
                        (page == .onboard && (effect == .reactive || effect == .ripple)) else { return }
                let time = Date.now.timeIntervalSince(previewStart)
                ripples.removeAll { time - $0.time > 8 || time < $0.time }
                for key in template.layout.keys where current.subtracting(old).contains(key.id) {
                    ripples.append(KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: time))
                }
                if ripples.count > 64 { ripples.removeFirst(ripples.count - 64) }
            }
    }

    private func syncLive() {
        if page == .live { studio.updateLighting(liveSettings) }
    }
}

private struct PaletteGrid: View {
    @Binding var color: Color

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 7), spacing: 2), count: 16), spacing: 2) {
            ForEach(PALETTE_256.indices, id: \.self) { index in
                let rgb = PALETTE_256[index]
                Button { color = Color(rgb: rgb) } label: {
                    RoundedRectangle(cornerRadius: 2).fill(Color(rgb: rgb))
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.12)) }
                        .frame(height: 11)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("RGB \(rgb.red), \(rgb.green), \(rgb.blue)")
            }
        }
        .accessibilityLabel("256 色调色板")
    }
}

extension StudioModel {
    func playbackName(_ source: PlaybackSource) -> String {
        switch source {
        case let .shader(mode): mode.title
        case let .clip(id): clips.first { $0.id == id }?.name ?? "自定义动画"
        }
    }
}

private struct EffectCard: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    let english: String
    let selected: Bool
    var reported = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(selected ? theme.accent : theme.text)
                    Spacer(minLength: 0)
                    if reported { Circle().fill(theme.accent).frame(width: 6, height: 6).accessibilityLabel("键盘当前灯效") }
                }
                Text(english).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.muted)
            }
            .lineLimit(1).padding(.vertical, 9).padding(.horizontal, 11)
            .inspectorCard(theme, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct OnboardInspector: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        InspectorSection("键盘灯效", icon: "lightbulb") {
            Text("保存到键盘后，关闭 App 也能继续使用").font(.system(size: 11)).foregroundStyle(theme.muted)
            if let reported = studio.reportedEffect, reported != studio.editingEffect?.kind {
                Text("键盘当前 · \(reported.descriptor.englishName)").font(.caption).foregroundStyle(theme.accent)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                ForEach(studio.effectDescriptors, id: \.kind) { item in
                    EffectCard(title: item.chineseName, english: item.englishName,
                               selected: studio.editingEffect?.kind == item.kind, reported: studio.reportedEffect == item.kind) {
                        studio.draftEffect = studio.boardEffect?.kind == item.kind ? studio.boardEffect : studio.newEffect(item.kind)
                    }
                }
            }
        }
        if let effect = studio.editingEffect,
           let descriptor = studio.effectDescriptors.first(where: { $0.kind == effect.kind }) {
            InspectorSection(studio.draftEffect != nil ? "本次编辑" : studio.boardEffect == nil ? "示例参数" : "上次应用") {
                EffectControls(effect: Binding(get: { studio.editingEffect ?? effect }, set: { studio.draftEffect = $0 }),
                               descriptor: descriptor)
                Button("应用到键盘") { studio.setEffect(effect) }
                    .buttonStyle(.borderedProminent).disabled(!studio.canWriteHardware)
            } accessory: {
                if studio.draftEffect != nil { Button("放弃编辑") { studio.draftEffect = nil }.buttonStyle(.link) }
            }
        }
    }
}

private struct EffectControls: View {
    @Binding var effect: LightingEffect
    let descriptor: EffectDescriptor

    private func color(_ value: Binding<RGB>) -> Binding<Color> {
        Binding(get: { Color(rgb: value.wrappedValue) }, set: { value.wrappedValue = $0.rgb })
    }

    var body: some View {
        let hasPrimary = descriptor.hasSingleColor || (descriptor.supportsColorMode && effect.resolvedColorMode != .random)
        InspectorFormGrid {
            FormRow("亮度") {
                HStack {
                    Slider(value: Binding(get: { Double(effect.brightness) }, set: { effect.brightness = UInt8($0) }),
                           in: 0...100, step: 1)
                    Text("\(effect.brightness)%").monospacedDigit().frame(width: 38)
                }
            }
            if descriptor.hasSpeed {
                FormRow("速度") {
                    SegmentedControlRow(options: EffectSpeed.allCases.map(Optional.some), selection: $effect.speedLevel) {
                        $0 == .slow ? "慢速" : $0 == .fast ? "快速" : "标准"
                    }
                }
            }
            if descriptor.supportsColorMode {
                FormRow("颜色模式") {
                    SegmentedControlRow(options: EffectColorMode.allCases, selection: Binding(
                        get: { effect.resolvedColorMode }, set: { effect.colorMode = $0 }
                    )) { $0 == .single ? "单色" : $0 == .dual ? "双色" : "随机" }
                }
            }
            if hasPrimary {
                FormRow("主色") { ColorPicker("主色", selection: color($effect.color), supportsOpacity: false) }
                if descriptor.supportsColorMode && effect.resolvedColorMode == .dual {
                    FormRow("辅色") { ColorPicker("辅色", selection: color($effect.secondaryColor), supportsOpacity: false) }
                }
            }
            if descriptor.hasBackground {
                FormRow("背景") { ColorPicker("背景", selection: color($effect.background), supportsOpacity: false) }
            }
            if descriptor.hasDirection {
                FormRow("方向") {
                    Picker("方向", selection: $effect.direction) {
                        ForEach(descriptor.directionOptions, id: \.self) { Text(descriptor.directionTitle($0)).tag($0) }
                    }
                }
            }
            if descriptor.hasWidth {
                FormRow("波宽") {
                    SegmentedControlRow(options: descriptor.widthOptions, selection: $effect.gradientWidth, title: descriptor.widthTitle)
                }
            }
            if descriptor.hasGradient || descriptor.hasPalette {
                FormRow("随机配色") {
                    Toggle("随机配色", isOn: Binding(get: { effect.resolvedColorMode == .random },
                                                   set: { effect.colorMode = $0 ? .random : .single }))
                }
            }
        }
        if hasPrimary { PaletteGrid(color: color($effect.color)) }
        if effect.resolvedColorMode != .random {
            if descriptor.hasGradient { gradientControls }
            if descriptor.hasPalette { paletteControls }
        }
    }

    private var paletteControls: some View {
        let palette = Binding(get: { effect.resolvedPalette }, set: { effect.palette = $0 })
        return VStack {
            HStack(spacing: 4) {
                ForEach(palette.wrappedValue.indices, id: \.self) { index in
                    ColorPicker("颜色 \(index + 1)", selection: color(palette[index]), supportsOpacity: false)
                        .labelsHidden().controlSize(.small).frame(maxWidth: .infinity, minHeight: 30)
                        .background(Color(rgb: palette.wrappedValue[index]), in: .rect(cornerRadius: 6))
                }
            }
            HStack {
                StudioChip(title: "反转", icon: "arrow.left.arrow.right") { effect.palette = Array(effect.resolvedPalette.reversed()) }
                StudioChip(title: "随机生成", icon: "shuffle") {
                    effect.palette = (0..<descriptor.paletteSize).map { _ in PALETTE_256.randomElement() ?? effect.color }
                }
            }
        }
    }

    private var gradientControls: some View {
        let stops = Binding(get: { effect.resolvedGradient }, set: { effect.gradient = $0 })
        let values = stops.wrappedValue
        return VStack {
            LinearGradient(stops: values.map { .init(color: Color(rgb: $0.color), location: Double($0.position) / 100) },
                           startPoint: .leading, endPoint: .trailing).frame(height: 14).clipShape(.rect(cornerRadius: 6))
            ForEach(values.indices, id: \.self) { i in
                let low = i == 0 ? 0 : Int(values[i - 1].position) + 1
                let high = i == values.count - 1 ? 100 : Int(values[i + 1].position) - 1
                HStack {
                    ColorPicker("色标", selection: color(stops[i].color), supportsOpacity: false)
                        .labelsHidden()
                    Text("\(values[i].position)%").monospacedDigit().frame(width: 42)
                    Stepper("位置", value: stops[i].position, in: UInt8(low)...UInt8(high)).labelsHidden()
                    Spacer()
                    Button("移除") { stops.wrappedValue.remove(at: i) }.disabled(values.count <= 2)
                }
            }
            HStack {
                StudioChip(title: "反转渐变", icon: "arrow.left.arrow.right") {
                    effect.gradient = values.reversed().map { LightingStop(position: 100 - $0.position, color: $0.color) }
                }
                StudioChip(title: "添加色标", icon: "plus") {
                    var updated = values
                    let positions = [Int(-1)] + values.map { Int($0.position) } + [101]
                    let gaps = positions.indices.dropFirst()
                    if let i = gaps.max(by: { positions[$0] - positions[$0-1] < positions[$1] - positions[$1-1] }) {
                        let pos = UInt8((positions[i-1] + positions[i]) / 2)
                        updated.insert(.init(position: pos, color: effect.color), at: i-1)
                        effect.gradient = updated
                    }
                }.disabled(values.count >= descriptor.maxStops)
            }
        }
    }
}

private extension PerKeyShaderMode {
    var english: String {
        switch self {
        case .auroraWave: "Aurora Wave"
        case .prismRainbow: "Prism Rainbow"
        case .breathingGlow: "Breathing Glow"
        case .typingRipple: "Typing Ripple"
        case .cyberRain: "Cyber Rain"
        case .paint: "Paint"
        case .keyframeClip: "Keyframes"
        }
    }

    var title: String {
        switch self {
        case .paint: "逐键绘制"
        case .auroraWave: "极光"
        case .prismRainbow: "棱镜彩虹"
        case .breathingGlow: "律动呼吸"
        case .typingRipple: "输入涟漪"
        case .cyberRain: "霓虹雨"
        case .keyframeClip: "动态帧"
        }
    }
}
