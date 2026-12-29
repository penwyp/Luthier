import AppKit
import KeyboardKit
import LightingEngine
import SwiftUI

struct LightingWorkspace: View {
    enum Page: String, CaseIterable {
        case onboard = "键盘灯效"
        case live = "动态光效"
        case frames = "自定义动画"
        case oled = "屏幕"
    }

    private enum Tool: String, CaseIterable {
        case brush = "画笔", eraser = "橡皮", fill = "填充", picker = "吸管"

        var hint: String {
            switch self {
            case .brush: "画笔 B"
            case .eraser: "橡皮 E"
            case .fill: "填充 G"
            case .picker: "吸管 I"
            }
        }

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
    @Environment(\.studioWorkspaceVisible) private var workspaceVisible
    let studio: StudioModel
    let onOpenOledAssets: (() -> Void)?
    @State private var page: Page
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

    init(studio: StudioModel, initialPage: Page? = nil, onOpenOledAssets: (() -> Void)? = nil) {
        self.studio = studio
        self.onOpenOledAssets = onOpenOledAssets
        _page = State(initialValue: initialPage ?? (studio.dynamicEffectDescriptors.isEmpty ? .live : .onboard))
    }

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
    private var showsRotation: Bool {
        studio.lightingRotating && (page != .frames || canvasPlayback)
    }

    private var canvasBrightness: Binding<Double> {
        if showsRotation || studio.playback == .playing(PlaybackSource(liveSettings)) {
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
            if page == .oled, let spec = template.oled, spec.kind != .dotMatrix {
                OledStudioWorkbench(studio: studio, spec: spec)
            }
            else if page == .frames { timeline }
        } inspector: {
            if page == .oled, let spec = template.oled {
                VStack(alignment: .leading, spacing: 12) {
                    if let roles = studio.matrixSlots {
                        OledQueueCards(studio: studio, spec: spec, standby: roles.a, trigger: roles.b, stacked: true)
                    }
                    OledInspector(studio: studio, spec: spec)
                }
                .modifier(OledPreviewBinding(studio: studio, spec: spec))
            } else { lightInspector(template) }
        } inspectorFooter: {
            if page == .oled, template.oled != nil, studio.capability((any OledSlots).self) != nil {
                OledSyncFooter(studio: studio)
            } else if page == .onboard {
                onboardFooter
            }
        }
        .onChange(of: page) { _, value in
            if value == .live || value == .frames { macPage = value }
            if value != .frames { finishStroke(); canvasPlayback = false; renaming = false }
        }
        .onChange(of: tool) { _, value in
            if value == .brush || value == .fill { previousTool = value }
        }
    }

    private var onboardFooter: some View {
        let syncing = studio.liveEffectTask != nil
        let local = studio.lightingDraft != nil
        let status = syncing ? "正在同步…" : local ? "仅本机预览 · 尚未生效" :
            studio.isBoardDirty ? "已实时生效 · 按 ⌘S 保存到键盘" : "无待保存更改"
        return HStack(spacing: 6) {
            Circle().fill(syncing || local ? theme.pink : studio.isBoardDirty ? theme.accent : .green).frame(width: 6, height: 6)
            Text(status).font(.caption).foregroundStyle(theme.muted)
                .lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .frame(height: 32).padding(12).background(theme.surface)
        .overlay(alignment: .top) { theme.line.frame(height: 1) }
    }

    private func toolbar(_ template: KeyboardTemplate) -> some View {
        HStack(spacing: 4) {
            let pages: [Page] = (studio.dynamicEffectDescriptors.isEmpty ? [] : [.onboard]) + [.live] + (template.oled == nil ? [] : [.oled])
            SegmentedControlRow(options: pages, selection: Binding(
                get: { page == .frames ? .live : page },
                set: { page = $0 == .live ? macPage : $0 }
            )) { $0 == .live ? "Mac 动画" : $0 == .oled ? studio.displayTitle : $0.rawValue }
            .frame(maxWidth: 340)
            Spacer(minLength: 4)
            if case let .playing(source) = studio.playback, let rate = studio.directMaxFPS {
                Text("● \(studio.playbackName(source)) · \(rate) FPS")
                    .font(.caption.weight(.medium)).foregroundStyle(theme.accentText).lineLimit(1)
                StudioChip(title: "停止", icon: "stop.fill", compact: true) { studio.stopLighting() }
            } else {
                Text(statusLabel).font(.caption).foregroundStyle(theme.muted).lineLimit(1)
            }
            if template.oled != nil, let onOpenOledAssets {
                Button("OLED 素材管理", systemImage: "rectangle.split.2x1", action: onOpenOledAssets)
                    .oledToolButton(.primary).fixedSize()
                    .help("打开当前窗口内的素材管理")
                    .accessibilityIdentifier("oled-assets-open")
            }
        }
    }

    private var undoButtons: some View {
        let _ = undoRevision
        return HStack(spacing: 4) {
            StudioChip(title: "", icon: "arrow.uturn.backward", compact: true) { undo.undo(); undoRevision += 1 }
                .disabled(!undo.canUndo)
                .accessibilityLabel("撤销")
                .help("撤销 ⌘Z")
            StudioChip(title: "", icon: "arrow.uturn.forward", compact: true) { undo.redo(); undoRevision += 1 }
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
            if let rate = studio.directMaxFPS {
                return studio.demo ? "演示播放 · \(rate) FPS 上限" : "\(rate) FPS \(studio.connectionTitle)"
            }
        case .restoringLighting: return studio.lightingRestoreHint ?? "正在恢复键盘灯效…"
        case .oledSyncing: return "\(studio.displayTitle) 正在同步"
        case .oledSpectrum: return "\(studio.displayTitle) · 实时频谱"
        case .oledInteraction: return "\(studio.displayTitle) · " + (studio.isRotating ? "交替显示" : "按键触发")
        case .idle: break
        }
        if page == .onboard {
            return studio.editingDynamicEffect != nil && effect == nil ? "颜色预览 · 动画以键盘为准" : "键盘灯效"
        }
        if page == .oled {
            if let index = studio.activeNativePreset, let spec = studio.template?.oled {
                return "\(studio.displayTitle) · \(spec.presetDescriptor(at: index).title)"
            }
            return studio.activeOledSlot.map { "\(studio.displayTitle) · \(studio.playbackRoleTitle($0))" } ?? "\(studio.displayTitle) · 本机预览"
        }
        return "画布预览"
    }

    private var animatesCanvas: Bool {
        guard workspaceVisible, studio.shouldAnimateUI, !showsRotation else { return false }
        if page == .onboard { return effect?.descriptor.hasSpeed == true }
        if studio.playback == .playing(PlaybackSource(liveSettings)) { return false }
        return page == .live || (page == .frames && canvasPlayback)
    }

    private func canvas(_ template: KeyboardTemplate, now: Date) -> KeycapCanvas {
        let settings = liveSettings
        let colors: [String: RGB]
        if showsRotation {
            colors = studio.liveColors
        } else if page == .frames && clip == nil {
            colors = PerKeyShader.render(time: 0, layout: template.layout, events: [], mode: shader,
                                         primary: settings.primary, secondary: settings.secondary, speed: speed, brightness: brightness)
        } else if page == .frames && !canvasPlayback {
            colors = PerKeyShader.render(time: 0, layout: template.layout, events: [], mode: .paint,
                                         primary: settings.primary, secondary: settings.secondary,
                                         speed: 1, paint: frame?.colors ?? [:], brightness: brightness)
        } else if page == .onboard, let boardEffect = studio.editingEffect {
            colors = PerKeyShader.renderOnboard(boardEffect, time: now.timeIntervalSince(previewStart),
                                                layout: template.layout, events: ripples)
        } else if page == .onboard, let value = studio.editingDynamicEffect {
            colors = value.colorPreview(layout: template.layout)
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
                            oledPreview: studio.oledPreview, nativePreset: studio.previewNativePreset, slotLabel: studio.previewSlotLabel,
                            oledSelected: page == .oled, onOLED: { page = .oled },
                            onOLEDDoubleTap: { page = .oled; studio.cycleOledSlot() },
                            onPaintFinished: finishStroke) { key in
            paint(key, layout: template.layout)
        }
    }

    private var timeline: some View {
        StudioPanel(padding: 8) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 5) {
                    timelineToolbar
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 7) {
                                ForEach(Array((clip?.frames ?? []).enumerated()), id: \.element.id) { index, item in
                                    frameCard(item, index: index).id(item.id)
                                }
                                StudioChip(title: "新增帧", icon: "plus") { addFrame(copy: false) }
                            }
                        }
                        .frame(height: 76)
                        .scrollIndicators(.hidden)
                        .onChange(of: frameID) { _, id in
                            if let id { reader.scrollTo(id) }
                        }
                    }
                    HStack(spacing: 12) {
                        clipControls
                        frameControls
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { WindowKeyMonitor(handle: shortcut) }
    }

    private var timelineToolbar: some View {
        HStack(spacing: 5) {
            ForEach(Tool.allCases, id: \.self) { item in
                StudioChip(title: item.rawValue, icon: item.icon, selected: tool == item, compact: true) { tool = item }
                    .help(item.hint)
            }
            undoButtons
            Spacer(minLength: 4)
            StudioChip(title: "画布预览", icon: canvasPlayback ? "pause.fill" : "play.fill",
                       selected: canvasPlayback, compact: true) {
                previewStart = .now
                canvasPlayback.toggle()
            }
            if studio.capability((any PerKeyLighting).self) != nil && !studio.isDirect {
                StudioChip(title: "在键盘上播放", icon: "play.fill", compact: true) {
                    var settings = liveSettings
                    settings.clip = ensureClip()
                    studio.startLighting(settings)
                }
            }
        }
    }

    private var clipControls: some View {
        HStack(spacing: 5) {
            if let clip {
                if renaming {
                    TextField("动画名称", text: $name)
                        .textFieldStyle(ThemedTextFieldStyle())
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
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .frame(width: 24, height: 24)
                        .inspectorCard(theme, radius: 12)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .fixedSize().accessibilityLabel("切换动画")
            }
            StudioChip(title: "新建动画", icon: "plus", compact: true) {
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
                            ThemedSelectMenu("起点", options: Start.allCases, selection: $start) { $0.rawValue }
                        }
                    }
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    ThemedPrimaryButton("创建动画", icon: "plus", fullWidth: true) {
                        newClip(title, start: start)
                        creating = false
                    }.keyboardShortcut(.defaultAction).disabled(title.isEmpty)
                }.frame(width: 300).padding().background(theme.surface)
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
            HStack(spacing: 2) {
                Text("帧 \(index + 1)")
                Spacer(minLength: 0)
                FrameDurationButton(frame: item, maxFPS: studio.directMaxFPS) { ms, all in
                    editClip { clip in
                        for i in clip.frames.indices where all || clip.frames[i].id == item.id {
                            clip.frames[i].holdMs = ms
                        }
                    }
                }
            }.font(.caption.monospacedDigit()).frame(width: 104)
        }
        .padding(4).inspectorCard(theme, selected: active)
    }

    private var frameControls: some View {
        HStack(spacing: 5) {
            if let frame, let clip, let index = clip.frames.firstIndex(where: { $0.id == frame.id }) {
                StudioChip(title: "", icon: "arrow.left", compact: true) { reorder(frame.id, by: -1) }
                    .disabled(index == 0).accessibilityLabel("帧左移")
                StudioChip(title: "", icon: "arrow.right", compact: true) { reorder(frame.id, by: 1) }
                    .disabled(index == clip.frames.count - 1).accessibilityLabel("帧右移")
                StudioChip(title: "复制帧", icon: "plus.square.on.square", compact: true) { addFrame(copy: true) }
                StudioChip(title: "删除帧", icon: "trash", compact: true) {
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
        if let stroke, let clip, stroke.id == clip.id, stroke != clip { registerUndo(stroke, replacing: clip) }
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
        case "i": tool = .picker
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
            SegmentedControlRow(options: [Page.live, .frames], selection: $page) { $0.rawValue }
            InspectorSection("Mac 动画", icon: "sparkles") {
                Text(studio.directMaxFPS == nil ? "当前设备仅支持画布预览" :
                    "由 Mac 实时播放，" + (studio.lightingRestoreHint ?? "退出 App 后恢复键盘灯效"))
                    .font(.system(size: 11)).foregroundStyle(theme.muted)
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
                        ThemedColorPicker.init(title: page == .frames ? "画笔颜色" : "主色", selection: primary)
                    }
                    if page == .live {
                        FormRow("辅色") { ThemedColorPicker.init(title: "辅色", selection: secondary) }
                        FormRow("速率") {
                            HStack {
                                Slider(value: $speed, in: 0.25...3)
                                Text("×\(speed, specifier: "%.1f")").monospacedDigit().fixedSize()
                            }
                        }
                    }
                    FormRow("动画亮度") {
                        HStack {
                            Slider(value: canvasBrightness, in: 0...1)
                            Text("\(Int((canvasBrightness.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 38)
                        }
                    }
                }
                PaletteGrid(color: primary)
                if page == .live && studio.capability((any PerKeyLighting).self) != nil && !studio.isDirect {
                    ThemedPrimaryButton("在键盘上播放", icon: "play.fill", fullWidth: true) {
                        studio.startLighting(liveSettings)
                    }
                }
            }
            if studio.directMaxFPS != nil {
                LightingRotationControls(studio: studio, speed: speed, brightness: brightness)
            }
            if page == .frames { patterns(template.layout) }
        }
    }
}

private struct LightingRotationControls: View {
    @Environment(\.studioTheme) private var theme
    @State private var editing = false
    @Bindable var studio: StudioModel
    let speed: Double
    let brightness: Double

    var body: some View {
        let running = studio.lightingRotating
        let count = studio.lightingRotationChoices.count
        let plan = studio.visibleLightingRotationPlan
        let blocker = MacLightingRotationSettings.timerBlocker(candidateCount: count, canPlayDirect: studio.canPlayDirect)
        ThemedCollapsibleSection("动画轮播", icon: "repeat", status: running ? "已开启" : nil, active: running) {
            Button("管理轮播 · \(count) 项", systemImage: "list.number") { editing = true }
                .oledToolButton().disabled(running)
            if running {
                HStack {
                    if let date = studio.nextLightingRotationDate {
                        Text("下次切换").font(.caption)
                        Text(date, style: .time).font(.caption.monospacedDigit())
                    }
                    Spacer()
                    Button("停止轮播", systemImage: "stop.fill") { studio.stopLightingRotation() }
                        .oledToolButton()
                }
            } else {
                HStack {
                    OledToolSegments(options: [false, true], selection: $studio.lightingRotationDraft.random) {
                        $0 ? "随机" : "顺序"
                    }.frame(width: 107)
                    Spacer(minLength: 0)
                    Menu {
                        ForEach(MacLightingRotationSettings.intervals, id: \.self) { seconds in
                            Button(interval(seconds)) { studio.lightingRotationDraft.seconds = seconds }
                        }
                    } label: {
                        OledToolMenuLabel(title: interval(plan.seconds), icon: "clock")
                    }.oledToolMenu()
                }
                Text(blocker ?? (plan.random ? "每次独立真随机 · 开启后立即抽取" : "按名单顺序 · 开启后先换一次"))
                    .font(.caption).foregroundStyle(theme.muted)
                HStack {
                    Button("换一次") { studio.runLightingRotation(timed: false, speed: speed, brightness: brightness) }
                        .oledToolButton().disabled(!studio.canPlayDirect || count == 0)
                    Button("开始轮播", systemImage: "timer") {
                        studio.runLightingRotation(timed: true, speed: speed, brightness: brightness)
                    }.oledToolButton(.primary).disabled(blocker != nil)
                }
            }
        }
        .sheet(isPresented: $editing) { roster }
    }

    private func interval(_ seconds: Int) -> String {
        seconds.isMultiple(of: 60) ? "每 \(seconds / 60) 分钟" : "每 \(seconds) 秒"
    }

    private var roster: some View {
        let selected = studio.lightingRotationChoices
        let others = studio.availableLightingRotationSources.filter { !selected.contains($0) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("灯光轮播 · \(selected.count) 项").font(.headline)
                Spacer()
                Button("完成") { editing = false }.oledToolButton(.primary).keyboardShortcut(.defaultAction)
            }
            Text("勾选动画加入名单，使用箭头调整顺序。").font(.caption).foregroundStyle(theme.muted)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(selected + others) { source in
                        let index = selected.firstIndex(of: source)
                        HStack {
                            Toggle(studio.playbackName(source), isOn: Binding(
                                get: { index != nil }, set: { _ in studio.toggleLightingRotationItem(source) }
                            )).toggleStyle(.checkbox).lineLimit(1)
                            Spacer()
                            if let index {
                                ForEach([-1, 1], id: \.self) { offset in
                                    StudioChip(title: "", icon: offset < 0 ? "arrow.up" : "arrow.down", compact: true) {
                                        studio.moveLightingRotationItem(at: index, by: offset)
                                    }
                                    .disabled(!selected.indices.contains(index + offset))
                                    .accessibilityLabel(offset < 0 ? "上移" : "下移")
                                }
                            }
                        }.padding(8).inspectorCard(theme, selected: index != nil)
                    }
                }
            }
        }
        .padding(18).frame(width: 420, height: 430)
        .foregroundStyle(theme.text).background(theme.surface)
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

    private var previewsRipple: Bool {
        (page == .live && shader == .typingRipple) ||
        (page == .onboard && (effect == .reactive || effect == .ripple))
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: studio.selection) { _, _ in
                clipID = nil
                frameID = nil
                page = studio.dynamicEffectDescriptors.isEmpty ? .live : .onboard
            }
            .onChange(of: studio.openOledWorkspace, initial: true) { _, opened in
                if opened {
                    studio.openOledWorkspace = false
                    if template.oled != nil { page = .oled }
                }
            }
            .onChange(of: previewsRipple, initial: true) { _, active in
                studio.shouldSwallowPreviewKeys = active
            }
            .onChange(of: page, initial: true) { _, active in
                studio.isFrameEditorActive = active == .frames
                previewStart = .now
                ripples.removeAll()
            }
            .onDisappear {
                studio.shouldSwallowPreviewKeys = false
                studio.isFrameEditorActive = false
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
                guard previewsRipple else { return }
                let time = Date.now.timeIntervalSince(previewStart)
                ripples.removeAll { time - $0.time > 8 || time < $0.time }
                for key in template.layout.keys where current.subtracting(old).contains(key.id) {
                    ripples.append(KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: time))
                }
                if ripples.count > 64 { ripples.removeFirst(ripples.count - 64) }
            }
    }

    private func syncLive() {
        guard page == .live else { return }
        if studio.lightingRotating { studio.updateLightingRotationParameters(speed: speed) }
        else { studio.updateLighting(liveSettings) }
    }
}

struct PaletteGrid: View {
    @Environment(\.studioTheme) private var theme
    @Binding var color: Color
    @State private var expanded = false
    private static let favorites = ThemedColorPicker.defaultSwatches

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.favorites.indices, id: \.self) { swatch(Self.favorites[$0]) }
            StudioChip(title: "更多", compact: true) { expanded = true }
                .fixedSize()
                .popover(isPresented: $expanded) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 16), spacing: 2) {
                        ForEach(PALETTE_256.indices, id: \.self) { swatch(PALETTE_256[$0]) }
                    }
                    .frame(width: 304).padding(12).background(theme.surface)
                    .accessibilityLabel("256 色调色板")
                }
        }
    }

    private func swatch(_ rgb: RGB) -> some View {
        Button { color = Color(rgb: rgb); expanded = false } label: {
            RoundedRectangle(cornerRadius: 4).fill(Color(rgb: rgb))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(theme.text.opacity(0.22)) }
                .frame(height: 17)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("RGB \(rgb.red), \(rgb.green), \(rgb.blue)")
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
    var preview: [Color]?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(selected ? theme.accentText : theme.text)
                    Spacer(minLength: 0)
                    if reported { Circle().fill(theme.accent).frame(width: 6, height: 6).accessibilityLabel("键盘当前灯效") }
                }
                Text(english).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(theme.muted)
                if let preview {
                    Capsule()
                        .fill(LinearGradient(colors: preview, startPoint: .leading, endPoint: .trailing))
                        .frame(height: 5).padding(.top, 2)
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(1).padding(.vertical, 8).padding(.horizontal, 11)
            .inspectorCard(theme, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension EffectKind {
    var swatches: [Color] {
        let cyan = Color(rgb: .init(21, 212, 243))
        let blue = Color(rgb: .init(69, 110, 250))
        let violet = Color(rgb: .init(155, 97, 255))
        let pink = Color(rgb: .init(250, 58, 144))
        let amber = Color(rgb: .init(255, 181, 58))
        let mint = Color(rgb: .init(29, 215, 153))
        let night = Color(rgb: .init(47, 48, 99))
        return switch self {
        case .static: [cyan, cyan]
        case .breathing: [pink.opacity(0.15), pink, pink.opacity(0.15)]
        case .colorCycle: [mint, blue, violet, pink, mint]
        case .reactive: [night, night, pink, amber, pink, night, night]
        case .rainbow: [pink, amber, .yellow, mint, cyan, blue, violet]
        case .ripple: [blue, cyan, night, violet, night, cyan, blue]
        case .starryNight: [night, violet, night, night, .white, night, night, cyan, night]
        case .quicksand: [amber, pink, amber, .yellow, amber]
        case .current: [mint, night, night, mint, cyan, night, night, mint]
        case .raindrop: [blue, cyan, blue, blue, cyan, blue, blue, cyan, blue]
        }
    }
}

private struct OnboardInspector: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        let catalog = studio.dynamicEffectDescriptors
        let current = studio.reportedDynamicEffect
        let editing = studio.editingDynamicEffect
        InspectorSection("键盘灯效", icon: "lightbulb") {
            Text(studio.unrecognizedEffectNotice ?? "点选即生效，保存到键盘后断电保留")
                .font(.system(size: 11))
                .foregroundStyle(studio.unrecognizedEffectNotice == nil ? theme.muted : theme.emphasisText)
                .lineLimit(1).minimumScaleFactor(0.85).help(studio.unrecognizedEffectNotice ?? "")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
                ForEach(catalog, id: \.id) { item in
                    EffectCard(title: item.title, english: item.englishName,
                               selected: editing?.effectID == item.id,
                               reported: current?.id == item.id,
                               preview: item.legacyKind?.swatches ?? [Color(rgb: studio.lightPrimary), Color(rgb: studio.lightSecondary)]) {
                        studio.selectDynamicEffect(item)
                    }
                }
            }
        } accessory: {
            Text("\(catalog.count) 种板载灯效")
                .font(.caption.weight(.medium)).foregroundStyle(theme.accentText)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(theme.accent.opacity(0.09), in: Capsule())
        }
        if let editing, let descriptor = catalog.first(where: { $0.id == editing.effectID }) {
            let saved = studio.savedEffectPreset(for: descriptor)
            InspectorSection("灯效参数") {
                EffectControls(effect: Binding(get: { studio.editingDynamicEffect ?? editing }, set: studio.editDynamicEffect),
                               descriptor: LightingParameters(descriptor), toggleBrightness: studio.toggleEditorBrightness)
                    .id(descriptor.id)
            } accessory: {
                StudioChip(title: "恢复默认", icon: "arrow.counterclockwise", compact: true) {
                    studio.resetEffectPreset(for: descriptor)
                }
                .disabled(saved == nil && editing == studio.newDynamicEffect(descriptor))
            }
        }
    }
}

private struct EffectControls: View {
    @Binding var effect: DynamicEffectValue
    let descriptor: LightingParameters
    let toggleBrightness: () -> Void

    private var mode: EffectColorMode { effect.editorColorMode }

    private func color(_ value: Binding<RGB>) -> Binding<Color> {
        Binding(get: { Color(rgb: value.wrappedValue) }, set: { value.wrappedValue = $0.rgb })
    }

    var body: some View {
        let hasPrimary = descriptor.hasSingleColor || (descriptor.supportsColorMode && mode != .random)
        InspectorFormGrid {
            FormRow("亮度") {
                HStack(spacing: 5) {
                    Slider(value: Binding(get: { Double(effect.brightness) }, set: { effect.brightness = UInt8($0) }),
                           in: 0...100, step: 1)
                    Text("\(effect.brightness)%").monospacedDigit().frame(width: 38)
                    StudioChip(title: effect.brightness == 0 ? "恢复亮度" : "关灯 (0%)",
                               compact: true, action: toggleBrightness).fixedSize()
                }
            }
            if descriptor.hasSpeed {
                FormRow("速度") {
                    SegmentedControlRow(options: EffectSpeed.allCases, selection: Binding(
                        get: { effect.speedLevel ?? .normal }, set: { effect.speedLevel = $0 }
                    )) {
                        $0 == .slow ? "慢速" : $0 == .fast ? "快速" : "标准"
                    }
                }
            }
            if descriptor.supportsColorMode {
                FormRow("颜色模式") {
                    SegmentedControlRow(options: EffectColorMode.allCases, selection: Binding(
                        get: { mode }, set: { effect.colorMode = $0 }
                    )) { $0 == .single ? "单色" : $0 == .dual ? "双色" : "随机" }
                }
            }
            if hasPrimary {
                FormRow("主色") { ThemedColorPicker.init(title: "主色", selection: color($effect.color)) }
                if descriptor.supportsColorMode && mode == .dual {
                    FormRow("辅色") { ThemedColorPicker.init(title: "辅色", selection: color($effect.secondaryColor)) }
                }
            }
            if descriptor.hasBackground {
                FormRow("背景") { ThemedColorPicker.init(title: "背景", selection: color($effect.background)) }
            }
            if !descriptor.directions.isEmpty {
                FormRow("方向") {
                    ThemedSelectMenu("方向", options: descriptor.directions.map(\.code), selection: $effect.direction) { code in
                        descriptor.directions.first { $0.code == code }?.label ?? "—"
                    }
                }
            }
            if !descriptor.widths.isEmpty {
                FormRow("波宽") {
                    SegmentedControlRow(options: descriptor.widths.map(\.code), selection: $effect.gradientWidth) { code in
                        descriptor.widths.first { $0.code == code }?.label ?? "—"
                    }
                }
            }
            ForEach(descriptor.sliders, id: \.id) { spec in
                FormRow(spec.title) {
                    DescriptorSlider(spec: spec, value: Binding(
                        get: { effect.customValues[spec.id]?.numeric ?? spec.min },
                        set: { effect.customValues[spec.id] = spec.effectValue($0) }
                    ))
                }
            }
            if !descriptor.supportsColorMode && (descriptor.maxStops > 0 || descriptor.paletteSize > 0) {
                FormRow("随机配色") {
                    Toggle("随机配色", isOn: Binding(get: { mode == .random },
                                                   set: { effect.colorMode = $0 ? .random : .single }))
                }
            }
        }
        if hasPrimary { PaletteGrid(color: color($effect.color)) }
        if mode != .random {
            if descriptor.maxStops > 0 { gradientControls }
            if descriptor.paletteSize > 0 { paletteControls }
        }
    }

    private var paletteControls: some View {
        let palette = Binding(get: {
            if effect.palette.count == descriptor.paletteSize { return effect.palette }
            return (0..<descriptor.paletteSize).map { $0.isMultiple(of: 2) ? effect.color : effect.secondaryColor }
        }, set: { effect.palette = $0 })
        return VStack {
            HStack(spacing: 4) {
                ForEach(palette.wrappedValue.indices, id: \.self) { index in
                    ThemedColorPicker.init(title: "颜色 \(index + 1)", selection: color(palette[index]), compact: true)
                }
            }
            HStack {
                StudioChip(title: "反转", icon: "arrow.left.arrow.right") { effect.palette = Array(palette.wrappedValue.reversed()) }
                StudioChip(title: "随机生成", icon: "shuffle") {
                    effect.palette = (0..<descriptor.paletteSize).map { _ in PALETTE_256.randomElement() ?? effect.color }
                }
            }
        }
    }

    private var gradientControls: some View {
        let stops = Binding(get: {
            if !effect.gradient.isEmpty { return effect.gradient }
            let defaults = [LightingStop(position: 0, color: effect.color), LightingStop(position: 100, color: effect.secondaryColor)]
            return Array(defaults.prefix(descriptor.maxStops))
        }, set: { effect.gradient = $0 })
        let values = stops.wrappedValue
        return VStack {
            LinearGradient(stops: values.map { .init(color: Color(rgb: $0.color), location: Double($0.position) / 100) },
                           startPoint: .leading, endPoint: .trailing).frame(height: 14).clipShape(.rect(cornerRadius: 6))
            ForEach(values.indices, id: \.self) { i in
                let low = i == 0 ? 0 : Int(values[i - 1].position) + 1
                let high = i == values.count - 1 ? 100 : Int(values[i + 1].position) - 1
                HStack {
                    ThemedColorPicker.init(title: "色标", selection: color(stops[i].color), compact: true)
                        .frame(width: 34)
                    if low <= high {
                        ThemedStepper("位置", value: stops[i].position, in: UInt8(low)...UInt8(high)) { "\($0)%" }
                    }
                    Spacer()
                    ThemedSecondaryButton("移除", icon: "minus") { stops.wrappedValue.remove(at: i) }
                        .disabled(values.count <= 2)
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
