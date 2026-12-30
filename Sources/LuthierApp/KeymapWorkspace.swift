import AppKit
import KeyboardKit
import MacRemap
import SwiftUI
import UniformTypeIdentifiers

enum KeymapSelection: Equatable {
    case none, key(String), rule(UUID), recording, knob(String)
}

struct KeymapWorkspace: View {
    struct EscapeShortcut {
        let title: String
        let source: KeyDescriptor
        let target: KeyDescriptor
    }

    private enum Tier: String, CaseIterable {
        case firmware = "存在键盘里"
        case hidutil = "这台 Mac · 系统级"
        case mac = "这台 Mac · Luthier"

        var subtitle: String {
            switch self {
            case .firmware: "换电脑也有效，⌘S 后持久保存"
            case .hidutil: "仅作用于当前外接键盘，免权限"
            case .mac: "作用于当前 Mac 的所有键盘，需要辅助功能和输入监控权限"
            }
        }
    }

    private enum Inspector: String, CaseIterable {
        case key = "单键", combos = "组合键"
    }

    private enum Destination: Equatable {
        case key, preset(MacAction), openApp, shortcut, disabled, restore
    }

    private struct AppChoice: Equatable, Identifiable {
        let id: String
        let name: String
    }

    private struct Draft {
        var id = UUID()
        var enabled = true
        var input: KeyCombo?
        var type = Destination.key
        var target: String?
        var output = MacModifiers()
        var fallbackCode: UInt16?
        var launchApp: AppChoice?
        var shortcutName = ""
        var scoped = false
        var apps: [AppChoice] = []

        @MainActor static func forKey(_ id: String, studio: StudioModel, layer: KeyLayer) -> Self {
            var result = Self()
            guard let layout = studio.template?.layout, let key = layout.keys.first(where: { $0.id == id }) else { return result }
            let match = studio.resolver(layout).resolve(key, layer: layer)
            if let rule = studio.remapConfig.customRules.first(where: { $0.input == match.input && $0.appScope == nil }) {
                result.input = rule.input
                result.setAction(rule.action, layout: layout)
            }
            return result
        }

        mutating func setAction(_ action: MacAction, layout: KeyboardLayout) {
            switch action {
            case let .key(combo):
                type = .key
                let key = layout.keys.first { $0.macKeyCode == combo.keyCode }
                fallbackCode = key == nil ? combo.keyCode : nil
                target = key?.id ?? "mac.\(combo.keyCode)"
                output = combo.modifiers
            case .media, .missionControl, .spotlight, .system, .keyboard:
                type = .preset(action)
            case let .openApp(id, name):
                type = .openApp
                launchApp = AppChoice(id: id, name: name)
            case let .shortcut(name):
                type = .shortcut
                shortcutName = name
            case .disabled:
                type = .disabled
            }
        }
    }

    @State private var showLibrary = false
    @State private var showQuickLibrary = false
    @Environment(\.studioTheme) private var theme
    @Environment(\.undoManager) private var undoManager
    let studio: StudioModel
    var openOLED: () -> Void = {}
    @State private var selectedLayer = KeyLayer.base

    init(studio: StudioModel, initialLayer: KeyLayer = .base, initialKey: String? = nil, openOLED: @escaping () -> Void = {}) {
        self.studio = studio
        self.openOLED = openOLED
        _selectedLayer = State(initialValue: initialLayer)
        if let initialKey {
            _selection = State(initialValue: .key(initialKey))
            let initial = Draft.forKey(initialKey, studio: studio, layer: initialLayer)
            _draft = State(initialValue: initial)
            _tier = State(initialValue: initial.input == nil ? nil : .mac)
        }
    }

    @State private var tier: Tier?
    @State private var scopedOnly = false
    @State private var pendingQuick: [String] = []
    @State private var inspector = Inspector.key
    @State private var selection = KeymapSelection.none

    private var selectedRule: UUID? {
        if case let .rule(id) = selection { return id }
        return nil
    }

    private var selected: String? {
        if case let .key(id) = selection { return id }
        guard case .rule = selection, let input = draft.input, let layout = studio.template?.layout else { return nil }
        return sourceKey(for: input, in: studio.resolver(layout), layer: firmwareLayer)
    }

    private func sourceKey(for input: KeyCombo, in resolver: MappingResolver, layer: KeyLayer) -> String? {
        resolver.layout.keys.first {
            resolver.resolve($0, layer: layer, modifiers: input.modifiers).outputs.contains { $0.input == input }
        }?.id
    }

    @State private var draft = Draft()
    @State private var pickingApp = false
    @State private var pickingLaunchTarget = false
    @State private var quickLaunchKey: String?
    @State private var knobPosition: UInt8 = 0
    @State private var activeKnobID: String?
    @State private var customKnobAction = ""

    private static let forwardDeleteTarget = "mac.\(MacKeyCode.forwardDelete)"

    private var selectedKnobID: String? {
        if case let .knob(id) = selection { return id }
        return nil
    }

    private var activeKnob: KnobDescriptor? {
        studio.knobs.first { $0.id == activeKnobID } ?? studio.knobs.first
    }

    private var storedKnobAction: UInt16? {
        activeKnob.flatMap { studio.knobAction(knobID: $0.id, position: knobPosition) }
    }

    var body: some View {
        if let template = studio.template {
            let layout = template.layout
            StudioWorkspace {
                toolbar(layout)
            } stage: {
                keyboardStage(template)
            } workbench: {
                comboWorkbench(layout)
            } inspector: {
                permissionWarning
                SegmentedControlRow(options: Inspector.allCases, selection: Binding(
                    get: { inspector }, set: { value in
                        guard value != inspector else { return }
                        cancelRecording()
                        if value == .combos || inspector == .combos {
                            selection = selected.map(KeymapSelection.key) ?? .none
                            draft = Draft()
                        }
                        tier = nil
                        pendingQuick = []
                        inspector = value
                    }
                )) { $0.rawValue }
                switch inspector {
                case .key: singleBinding(layout)
                case .combos: comboInspector(layout)
                }
            }
            .onChange(of: studio.selection) {
                cancelRecording()
                pendingQuick = []
                selection = .none
                activeKnobID = nil
                knobPosition = 0
                selectedLayer = .base
                inspector = .key
                draft = Draft()
            }
            .onChange(of: studio.activeProfile) {
                cancelRecording()
                pendingQuick = []
                selection = .none
                draft = Draft()
            }
            .onChange(of: studio.recording) {
                if !studio.recording && selection == .recording { restoreSelection() }
            }
            .onChange(of: activeKnob?.id) { loadKnobAction() }
            .onChange(of: knobPosition) { loadKnobAction() }
            .onChange(of: storedKnobAction, initial: true) { loadKnobAction() }
            .onDisappear { cancelRecording(); studio.testingInput = false }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                cancelRecording()
                studio.testingInput = false
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignMainNotification)) { _ in
                if studio.recordingTarget == .output { cancelRecording() }
            }
            .fileImporter(isPresented: $pickingApp, allowedContentTypes: [.applicationBundle]) { result in
                switch result {
                case let .success(url):
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else {
                        studio.message = "无法读取此应用的标识"
                        return
                    }
                    let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ??
                        bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ??
                        url.deletingPathExtension().lastPathComponent
                    let app = AppChoice(id: id, name: name)
                    if pickingLaunchTarget {
                        draft.launchApp = app
                        if let quickLaunchKey, selected == quickLaunchKey, inspector == .key,
                           let key = layout.keys.first(where: { $0.id == quickLaunchKey }) {
                            applySingleBinding(key, layout: layout, quick: true)
                        }
                    } else if !draft.apps.contains(where: { $0.id == id }) { draft.apps.append(app) }
                case let .failure(error):
                    studio.present(error)
                }
                quickLaunchKey = nil
            }
        }
    }

    private func keyboardStage(_ template: KeyboardTemplate) -> some View {
        let layout = template.layout
        let knob: ((String) -> Void)?
        if studio.knobs.isEmpty { knob = nil }
        else { knob = { id in selectKnob(id) } }
        return KeyboardStage(studio: studio, template: template,
                              canvas: KeycapCanvas(layout: layout, mode: .keymapSelect, mappings: labels(layout),
                                                   selectedKey: selected, pressedKeys: studio.pressedKeys,
                                                   comboKeys: comboHighlights(layout), oledPreview: studio.oledPreview,
                                                   nativePreset: studio.previewNativePreset, slotLabel: studio.previewSlotLabel,
                                                   selectedKnobID: selectedKnobID,
                                                   onOLED: openOLED, onOLEDDoubleTap: { studio.cycleOledSlot(); openOLED() },
                                                   onKnob: knob, onKey: select))
    }

    private func toolbar(_ layout: KeyboardLayout) -> some View {
        HStack(spacing: 12) {
            let layers = studio.firmwareLayers.map { KeyLayer.layer($0.index) }
            if layers.count > 4 {
                ThemedSelectMenu("键盘层", options: layers, selection: layerSelection, icon: "square.3.layers.3d",
                                 title: layerTitle).frame(width: 184)
            } else if layers.count > 1 {
                SegmentedControlRow(options: layers, selection: layerSelection, title: layerTitle)
                    .frame(width: CGFloat(layers.count) * 92)
            } else if let layer = layers.first {
                Text(layerTitle(layer)).font(.callout.weight(.medium))
            }
            Spacer(minLength: 0)
            if !studio.pressedKeys.isEmpty {
                Text(pressedSummary(layout)).font(.caption.monospaced()).lineLimit(1).foregroundStyle(theme.accentText)
            }
            Text("● 键盘内   ○ 仅本机").font(.caption).foregroundStyle(theme.muted).fixedSize()
        }
    }

    @ViewBuilder private var permissionWarning: some View {
        if studio.needsMacPermissionHelp {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("本机增强暂未生效", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(theme.isDark ? Color.orange : Color.brown)
                    Spacer(minLength: 0)
                    StudioChip(title: "授权向导", emphasized: true, compact: true) { studio.onboarding.presentWizard() }
                }
                if !studio.axTrusted {
                    Text("请在「辅助功能」中允许 Luthier 控制键盘。")
                }
                if studio.tapKeyEventsDegraded {
                    Text("macOS 已拦截按键按下或松开事件。请在「输入监控」中重新勾选 Luthier，然后重启应用。")
                } else if let issue = studio.inputMonitoringIssue {
                    Text(issue)
                }
                HStack(spacing: 5) {
                    if !studio.axTrusted {
                        StudioChip(title: "辅助功能", compact: true) { openAccessibilitySettings() }
                    }
                    if studio.inputMonitoringIssue != nil {
                        StudioChip(title: "输入监控", compact: true) {
                            if !studio.inputMonitoringGranted { requestInputMonitoring() }
                            openInputMonitoringSettings()
                        }
                    }
                    StudioChip(title: "重新检查", compact: true) { studio.refreshPermission() }
                    if studio.tapKeyEventsDegraded {
                        StudioChip(title: "重启应用", emphasized: true, compact: true) { studio.relaunchApp() }
                    }
                }
            }
            .font(.caption).foregroundStyle(theme.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.1), in: .rect(cornerRadius: 12))
        }
    }

    private func setting(_ title: String, _ detail: String, _ binding: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: binding).toggleStyle(.switch).controlSize(.small).font(.callout.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func generalSettings(_ layout: KeyboardLayout) -> some View {
        InspectorSection("整体设置", icon: "slider.horizontal.3") {
            setting("顶排用作 Mac 媒体键", "F1–F12 直接调亮度与音量，按住 Fn 恢复标准 F 键",
                    Binding(get: { studio.remapConfig.macFunctionRowEnabled }, set: studio.setFunctionRow))
            if studio.hidutilTarget != nil,
               let win = layout.keys.first(where: { $0.id == "MetaLeft" })?.hidUsage, win == 227,
               let alt = layout.keys.first(where: { $0.id == "AltLeft" })?.hidUsage, alt == 226 {
                Divider()
                setting("交换左 Win 与左 Alt (Mac 键位)", "仅作用于当前外接键盘，免权限；如已用键盘 Fn+Tab 切到 Mac 模式则无需开启",
                        Binding(get: {
                            let mappings = studio.storedSystemMappings
                            return mappings.contains(.init(sourceUsage: win, destinationUsage: alt))
                                && mappings.contains(.init(sourceUsage: alt, destinationUsage: win))
                        }, set: { studio.setHidutilPair(win, alt, enabled: $0) }))
            }
            if let shortcut = Self.escapeShortcuts(in: layout).first {
                Divider()
                setting(shortcut.source.macKeyCode == MacKeyCode.forwardDelete ? "Delete 改为 Esc" : "Backspace 改为 Esc",
                        "直接按此键即可退出或取消操作", Binding(get: { escapeTier(shortcut) != nil },
                                                                  set: { _ in toggleEscape(shortcut) }))
            }
            Divider()
            setting("启用本机增强 (Luthier)", "支持启动 App、媒体键、组合键与指定 App 规则（作用于当前 Mac 的所有键盘）",
                    Binding(get: { studio.remapConfig.l2Enabled }, set: studio.setL2Enabled))
        }
    }

    private func selectKnob(_ id: String) {
        cancelRecording()
        pendingQuick = []
        inspector = .key
        activeKnobID = id
        selection = .knob(id)
        knobPosition = 0
        draft = Draft()
    }

    private func select(_ key: KeyDescriptor) {
        cancelRecording()
        selection = .key(key.id)
        inspector = .key
        draft = Draft.forKey(key.id, studio: studio, layer: firmwareLayer)
        quickLaunchKey = nil
        tier = draft.input == nil ? nil : .mac
        pendingQuick = []
    }

    private func singleBinding(_ layout: KeyboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let id = selected, let key = layout.keys.first(where: { $0.id == id }) {
                let available = availableTiers(key, layout: layout, draft: draft)
                let effective = effectiveTier(available)
                let match = studio.resolver(layout).resolve(key, layer: firmwareLayer)
                let rule = bindingInput(match).flatMap { candidate(input: $0, layout: layout) }
                singleHero(key, match: match, layout: layout)
                quickBindings(key, layout: layout)
                if !pendingQuick.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("同时会影响物理键 \(pendingQuick.joined(separator: "、"))，仍要应用？")
                        HStack {
                            ThemedPrimaryButton("仍要应用") {
                                pendingQuick = []
                                applySingleBinding(key, layout: layout)
                            }
                            ThemedSecondaryButton("取消") { select(key) }
                        }
                    }
                    .font(.callout).padding(10).background(.orange.opacity(0.12), in: .rect(cornerRadius: 9))
                }
                InspectorSection("绑定设置") {
                    InspectorFormGrid {
                        actionFields(layout)
                        if draft.type != .restore { scopeFields }
                        FormRow("生效位置") {
                            if let effective {
                                HStack {
                                    Text(effective.rawValue)
                                    Spacer(minLength: 2)
                                    if available.count > 1 {
                                        Menu {
                                            ForEach(available, id: \.self) { item in
                                                Button {
                                                    tier = item
                                                } label: {
                                                    if item == effective { Label(item.rawValue, systemImage: "checkmark") }
                                                    else { Text(item.rawValue) }
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text("更改")
                                                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                                            }
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(theme.accentText)
                                            .padding(.horizontal, 8).frame(minHeight: 24)
                                            .background(theme.accent.opacity(0.1), in: Capsule())
                                            .overlay { Capsule().strokeBorder(theme.accent.opacity(0.35)) }
                                            .contentShape(Capsule())
                                        }
                                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                                    }
                                }
                            } else { Text("当前输入不支持此动作").foregroundStyle(theme.muted) }
                        }
                    }
                    if let effective { Text(effective.subtitle).font(.caption).foregroundStyle(theme.muted) }
                    bindingNotes(key, layout: layout, effective: effective, rule: rule)
                    HStack {
                        let updating = effective == .mac && rule != nil && studio.remapConfig.customRules.contains { $0.id == rule?.id }
                        ThemedPrimaryButton(draft.type == .restore ? "恢复默认" : updating ? "更新规则" : "应用绑定",
                                            icon: "checkmark", fullWidth: true) {
                            applySingleBinding(key, layout: layout)
                        }
                        .disabled(studio.recording || !canApply(tier: effective, layout: layout, rule: rule))
                        if draft.type != .restore { revertButton(key, match: match, effective: effective) }
                    }
                }
                .disabled(!pendingQuick.isEmpty)
                if let capability = studio.advancedKeyCapability, !capability.supportedModes.isEmpty,
                   !key.fnReserved, key.fwCode != nil || key.matrix != nil {
                    AdvancedBindingEditor(studio: studio, layout: layout, key: key, layer: firmwareLayer,
                                          capability: capability, match: match)
                        .id(key.id + "." + firmwareLayer.rawValue)
                        .disabled(!pendingQuick.isEmpty)
                }
                ThemedSecondaryButton("整体设置", icon: "slider.horizontal.3") { cancelRecording(); selection = .none; draft = Draft() }
                if let input = bindingInput(match) {
                    ForEach(studio.remapConfig.customRules.filter {
                        $0.input == input && (!scopedOnly || $0.appScope != nil)
                    }) { rule in ruleItem(rule, layout: layout) }
                }
            } else {
                generalSettings(layout)
                if let activeKnob { expandedKnobSection(activeKnob) }
            }
        }
    }

    @ViewBuilder private func revertButton(_ key: KeyDescriptor, match: ResolvedMapping, effective: Tier?) -> some View {
        let active = savedRule(match)?.id
        let usage = match.effectiveHIDUsage
        let hasSystem = studio.storedSystemMappings.contains { $0.sourceUsage == usage }
        if let active, tier == nil || effective == .mac {
            ThemedSecondaryButton("移除绑定", icon: "minus.circle") {
                if studio.removeRule(active, undoManager: undoManager) { select(key) }
            }
        } else if hasSystem, let usage, !isFnLayer, tier == nil || effective == .hidutil {
            ThemedSecondaryButton("恢复默认", icon: "arrow.counterclockwise") {
                studio.setHidutil(source: usage, destination: nil)
            }
        } else if effective == .firmware {
            ThemedSecondaryButton("恢复默认", icon: "arrow.counterclockwise") {
                studio.setMapping(key: key, layer: firmwareLayer, action: .restoreDefault)
            }
            .disabled(!studio.boardMappings.contains { $0.keyID == key.id && $0.layer == firmwareLayer })
        }
    }

    @ViewBuilder private func bindingNotes(_ key: KeyDescriptor, layout: KeyboardLayout, effective: Tier?,
                                           rule: HostRemapRule?) -> some View {
        if effective == .hidutil || (effective == .mac && rule == nil) {
            let others = studio.resolver(layout).mergedInputs(for: key, layer: firmwareLayer, systemOnly: effective == .hidutil)
            if !others.isEmpty {
                Text("该规则也会影响物理键 " + others.map(\.label).joined(separator: "、"))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        if effective == .mac {
            if let rule { conflictNotes(rule) }
        } else if studio.hidutilTarget == nil && studio.device?.identity.link == .receiver {
            Text("仅单设备专属接收器支持系统级改键").font(.caption).foregroundStyle(theme.muted)
        }
    }

    private func savedRule(_ match: ResolvedMapping) -> HostRemapRule? {
        let rules = studio.remapConfig.customRules
        return rules.first { $0.id == selectedRule }
            ?? rules.first { $0.id == match.matchedRuleID }
            ?? rules.first { $0.input == match.input && match.finalAction == nil && $0.appScope == nil }
    }

    // A rule opened from the workbench may target a later stage of a macro or DKS.
    private func bindingInput(_ match: ResolvedMapping) -> KeyCombo? {
        selectedRule == draft.id ? draft.input : match.input
    }

    private func singleHero(_ key: KeyDescriptor, match: ResolvedMapping, layout: KeyboardLayout) -> some View {
        let saved = savedRule(match)
        let target: String
        let result: MappingApplyResult?
        var context = ""
        if let saved {
            target = actionTitle(saved.action, layout)
            result = studio.readiness(for: saved)
        } else if let action = match.finalAction {
            target = actionTitle(action, layout)
            result = studio.demo ? .simulated : .activeOnMac
        } else if match.systemKey != match.firmwareKey {
            target = match.systemKey?.label ?? "未知输出"
            result = studio.demo ? .simulated : .appliedToSystem
        } else {
            target = match.advancedTrigger ?? match.firmwareKey?.label ?? (match.firmwareAction == .disabled ? "禁用" : "未知输出")
            context = layerTitle(firmwareLayer)
            if let profile = studio.activeProfile { context += " · P\(profile)" }
            if match.firmwareAction == .restoreDefault {
                context += " · 默认"
                result = nil
            } else {
                result = studio.demo ? .simulated : studio.isBoardDirty ? .appliedToKeyboardRAM : .savedToKeyboard
            }
        }
        return hero([key.label], target: target, context: context, result: result, layout: layout)
    }

    private func hero(_ keys: [String], target: String, context: String, result: MappingApplyResult?,
                      layout: KeyboardLayout) -> some View {
        MappingHeroCard(input: keys, target: target, context: context, result: result,
                        testing: Binding(get: { studio.testingInput }, set: { studio.testingInput = $0 })) {
            diagnostic(layout)
        }
    }

    private func diagnostic(_ layout: KeyboardLayout) -> some View {
        InspectorSection("实键测试", icon: "waveform") {
            if let sample = studio.diagnostic {
                let match = sample.resolved
                let decision = sample.decision ?? match?.finalAction.map(RemapDecision.perform)
                InspectorFormGrid {
                    FormRow("物理输入") { Text(sample.physical?.label ?? "未收到硬件报告") }
                    FormRow("键盘发出") { Text(match?.firmwareKey?.label ?? (match?.firmwareAction == .disabled ? "禁用" : "—")) }
                    FormRow("Mac 收到") {
                        Text((sample.input ?? match?.input).map { comboTitle($0, layout) } ?? match?.systemKey?.label ?? "—")
                    }
                    FormRow("Luthier 执行") {
                        if case let .perform(action) = decision {
                            Text(actionTitle(action, layout) + (sample.decision == nil ? "（推导）" : ""))
                        } else { Text(sample.decision == nil ? "—" : "未命中") }
                    }
                    FormRow("派发状态") { Text(sample.status) }
                }
                if sample.decision == .passThrough, let input = sample.input, let flags = sample.rawFlags {
                    Text("原始事件 · keyCode \(input.keyCode) · flags \(flags)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } else {
                Text(studio.demo ? "按下按键测试演示规则，不会派发系统事件。" : "按下一个物理键查看映射与派发状态。")
                    .font(.callout)
            }
            if !studio.demo {
                Text("测试期间会记录按键码和前台应用，请避免输入敏感内容。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 330).padding()
        .background {
            if studio.demo {
                WindowKeyMonitor { event in
                    guard studio.testingInput, !studio.recording, !studio.isFrameEditorActive else { return false }
                    if let key = layout.keys.first(where: { $0.macKeyCode == event.keyCode }) {
                        var flags = MacModifiers()
                        if event.modifierFlags.contains(.command) { flags.insert(.command) }
                        if event.modifierFlags.contains(.control) { flags.insert(.control) }
                        if event.modifierFlags.contains(.shift) { flags.insert(.shift) }
                        if event.modifierFlags.contains(.option) { flags.insert(.option) }
                        studio.inspectPhysical(key, layer: firmwareLayer, modifiers: flags)
                    }
                    return KeyEventPolicy.shouldSwallowForLivePreview(event, studio: studio)
                }
            }
        }
    }

    private func needsMac(_ draft: Draft) -> Bool {
        switch draft.type {
        case .key: draft.scoped || !draft.output.isEmpty
        case .disabled: draft.scoped
        case .preset, .openApp, .shortcut: true
        case .restore: false
        }
    }

    private var firmwareLayer: KeyLayer {
        if studio.firmwareLayers.contains(where: { $0.index == selectedLayer.index }) { return selectedLayer }
        return studio.firmwareLayers.first.map { .layer($0.index) } ?? .base
    }

    private var isFnLayer: Bool {
        studio.firmwareLayers.first { $0.index == firmwareLayer.index }?.isFnSemantic == true
    }

    private func layerTitle(_ layer: KeyLayer) -> String {
        studio.firmwareLayers.first { $0.index == layer.index }?.name ?? layer.rawValue
    }

    private var layerSelection: Binding<KeyLayer> {
        Binding(get: { firmwareLayer }, set: { next in
            guard next != firmwareLayer else { return }
            cancelRecording()
            selection = selected.map(KeymapSelection.key) ?? .none
            inspector = .key
            selectedLayer = next
            pendingQuick = []
            draft = selected.map { Draft.forKey($0, studio: studio, layer: next) } ?? Draft()
            tier = draft.input == nil ? nil : .mac
        })
    }

    private func effectiveTier(_ available: [Tier]) -> Tier? {
        tier.flatMap { available.contains($0) ? $0 : nil } ?? available.first
    }

    private func availableTiers(_ key: KeyDescriptor, layout: KeyboardLayout, draft: Draft) -> [Tier] {
        if draft.type == .restore { return restoreTier(key, layout: layout).map { [$0] } ?? [] }
        if selectedRule == draft.id { return [.mac] }
        var result: [Tier] = []
        let destination = layout.keys.first { $0.id == draft.target }
        if !needsMac(draft) {
            if !(isFnLayer && draft.type == .disabled), studio.capability((any FirmwareKeymap).self) != nil,
               !studio.firmwareLayers.isEmpty, key.fwCode != nil || key.matrix != nil, !key.fnReserved,
               draft.target == nil || draft.type == .disabled || destination?.fwCode != nil {
                result.append(.firmware)
            }
            if !isFnLayer, draft.type == .key, studio.hidutilTarget != nil,
               studio.resolver(layout).resolve(key, layer: firmwareLayer).effectiveHIDUsage != nil,
               draft.target == nil || destination?.hidUsage != nil {
                result.append(.hidutil)
            }
        }
        if studio.resolver(layout).resolve(key, layer: firmwareLayer).input != nil,
           draft.type != .key || draft.target == nil || draft.target == Self.forwardDeleteTarget || draft.fallbackCode != nil || destination?.macKeyCode != nil {
            result.append(.mac)
        }
        return result
    }

    private func restoreTier(_ key: KeyDescriptor, layout: KeyboardLayout) -> Tier? {
        let match = studio.resolver(layout).resolve(key, layer: firmwareLayer)
        if savedRule(match) != nil { return .mac }
        if !isFnLayer, studio.storedSystemMappings.contains(where: { $0.sourceUsage == match.effectiveHIDUsage }) {
            return .hidutil
        }
        if studio.boardMappings.contains(where: { $0.keyID == key.id && $0.layer == firmwareLayer }) { return .firmware }
        return nil
    }

    private func quickBindings(_ key: KeyDescriptor, layout: KeyboardLayout) -> some View {
        let controls = KeyboardControlAction.allCases.filter { studio.isKeyboardControlSupported($0) }
        let hasInput = studio.resolver(layout).resolve(key, layer: firmwareLayer).input != nil
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            InspectorActionTile(title: "动作库…", icon: "sparkles.rectangle.stack") {
                cancelRecording()
                showQuickLibrary = true
            }
            .help("全部动作… · 一步绑定")
            .popover(isPresented: $showQuickLibrary) { library(layout, key: key, quick: true) }
            quickMenu("灯光控制", "lightbulb.fill") {
                ForEach(controls, id: \.self) { control in
                    Button { choose(.action(.keyboard(control)), layout: layout, quickKey: key) } label: {
                        Label(control.title, systemImage: control.symbol)
                    }
                }
            }.disabled(!hasInput || controls.isEmpty)
            quickMenu("Mac 效率", "macwindow") {
                let actions = ActionPickerPopover.media + [.system(.screenshotArea), .system(.lockScreen),
                                                           .system(.spaceLeft), .system(.spaceRight), .system(.switchApp)]
                ForEach(actions, id: \.self) { action in
                    Button { choose(.action(action), layout: layout, quickKey: key) } label: {
                        Label(action.actionTitle(layout), systemImage: action.actionSymbol)
                    }
                }
            }.disabled(!hasInput)
            quickMenu("启动 App", "app.dashed") {
                launchChoices { app in
                    choose(.action(.openApp(bundleID: app.id, name: app.name)), layout: layout, quickKey: key)
                } other: { choose(.otherApp, layout: layout, quickKey: key) }
            }.disabled(!hasInput)
        }
        .disabled(!pendingQuick.isEmpty)
        .accessibilityLabel("一步绑定")
    }

    private func quickMenu(_ title: String, _ symbol: String, @ViewBuilder content: () -> some View) -> some View {
        Menu(content: content) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(theme.accentText)
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(theme.muted)
            }
            .font(.system(size: 12, weight: .medium))
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 36).inspectorCard(theme)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }

    private func library(_ layout: KeyboardLayout, key: KeyDescriptor?, quick: Bool) -> some View {
        ActionPickerPopover(studio: studio, layout: layout, key: key,
                            canRestore: key.flatMap { restoreTier($0, layout: layout) } != nil,
                            allowDisabled: inspector != .key || !isFnLayer,
                            selected: draftAction(layout), quick: quick) { choice in
            showQuickLibrary = false
            showLibrary = false
            choose(choice, layout: layout, quickKey: quick ? key : nil)
        }
    }

    private func choose(_ choice: ActionChoice, layout: KeyboardLayout, quickKey: KeyDescriptor? = nil) {
        cancelRecording()
        if let quickKey, choice != .restore, choice != .record {
            selection = .key(quickKey.id)
            tier = nil
            draft = Draft()
        }
        switch choice {
        case let .action(action):
            draft.setAction(action, layout: layout)
        case .original:
            guard let key = layout.keys.first(where: { $0.id == selected }), let code = key.macKeyCode else { return }
            draft.setAction(.key(.init(keyCode: code)), layout: layout)
            tier = .mac
        case .restore:
            draft.type = .restore
        case .otherApp:
            draft.type = .openApp
            quickLaunchKey = quickKey?.id
            pickingLaunchTarget = true
            pickingApp = true
            return
        case .shortcut:
            draft.type = .shortcut
            return
        case let .target(id, modifiers):
            draft.type = .key
            draft.target = id
            draft.fallbackCode = nil
            draft.output = modifiers
            if !modifiers.isEmpty { tier = .mac }
        case .record:
            recordOutput(layout, quickKey: quickKey)
            return
        }
        if let quickKey { applySingleBinding(quickKey, layout: layout, quick: true) }
    }

    private func recordOutput(_ layout: KeyboardLayout, quickKey: KeyDescriptor? = nil) {
        studio.recordCombo(target: .output) { combo in
            guard let combo else { return }
            choose(.action(.key(combo)), layout: layout, quickKey: quickKey)
            if !combo.modifiers.isEmpty { tier = .mac }
        }
    }

    @ViewBuilder private func launchChoices(select: @escaping (AppChoice) -> Void, other: @escaping () -> Void) -> some View {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        ForEach(apps, id: \.processIdentifier) { app in
            if let id = app.bundleIdentifier {
                Button { select(AppChoice(id: id, name: app.localizedName ?? AppIconCache.shared.name(id))) } label: {
                    appLabel(id)
                }
            }
        }
        Divider()
        Button("选择其他 App…", action: other)
    }

    private func appLabel(_ id: String) -> some View {
        HStack(spacing: 4) {
            if let icon = AppIconCache.shared.icon(id) {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
            } else { Image(systemName: "app.dashed").foregroundStyle(theme.muted) }
            Text(AppIconCache.shared.name(id)).lineLimit(1)
        }
    }

    private func applySingleBinding(_ key: KeyDescriptor, layout: KeyboardLayout, quick: Bool = false) {
        let effective = effectiveTier(availableTiers(key, layout: layout, draft: draft))
        let input = bindingInput(studio.resolver(layout).resolve(key, layer: firmwareLayer))
        let rule = input.flatMap { candidate(input: $0, layout: layout) }
        guard canApply(tier: effective, layout: layout, rule: rule) else {
            studio.message = "当前输入不支持此动作"
            return
        }
        if quick, effective == .mac || effective == .hidutil {
            let merged = studio.resolver(layout).mergedInputs(for: key, layer: firmwareLayer, systemOnly: effective == .hidutil)
            if !merged.isEmpty {
                pendingQuick = merged.map(\.label)
                return
            }
        }
        apply(key, tier: effective, layout: layout, rule: rule)
    }

    @ViewBuilder private func actionFields(_ layout: KeyboardLayout) -> some View {
        let source = inspector == .key ? layout.keys.first { $0.id == selected } : nil
        let action = draftAction(layout)
        let target = layout.keys.first { $0.id == draft.target }
        let title = action?.actionTitle(layout) ?? draftTitle(target)
        FormRow("目标动作") {
            Button {
                cancelRecording()
                showLibrary = true
            } label: {
                HStack(spacing: 4) {
                    ActionCaption(title: title, symbol: action?.actionSymbol ?? "sparkles.rectangle.stack",
                                  badge: action?.shortcutBadge, appID: draft.type == .openApp ? draft.launchApp?.id : nil)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(theme.muted)
                }
                .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 30)
                .fieldSurface(theme, in: Capsule())
            }
            .buttonStyle(.plain).accessibilityLabel("目标动作").accessibilityValue(title)
            .popover(isPresented: $showLibrary) { library(layout, key: source, quick: false) }
        }
        if studio.recordingTarget == .output {
            FormRow("录制目标") {
                HStack {
                    KeyBadges(keys: badges(studio.recordingModifiers, key: "…"))
                    Spacer(minLength: 0)
                    Button("Esc 取消") { cancelRecording() }.buttonStyle(.plain)
                }
            }
        } else if draft.type == .key {
            FormRow("目标按键") {
                let keys = layout.keys.filter { $0.macKeyCode != nil || $0.fwCode != nil || $0.hidUsage != nil }
                let needsDelete = !keys.contains { $0.macKeyCode == MacKeyCode.forwardDelete }
                let targets = [nil] + keys.map { Optional($0.id) } + (needsDelete ? [Self.forwardDeleteTarget] : [])
                let labels = Dictionary(uniqueKeysWithValues: keys.map { ($0.id, $0.macLegend ?? $0.label) })
                HStack(spacing: 5) {
                    ThemedSelectMenu("目标按键", options: targets, selection: Binding(get: { draft.target }, set: {
                        draft.target = $0
                        draft.fallbackCode = nil
                    })) { id in
                        guard let id else { return "选择按键" }
                        return id == Self.forwardDeleteTarget ? "Forward Delete" : labels[id] ?? "键 \(draft.fallbackCode ?? 0)"
                    }
                    StudioChip(title: "录制按键", icon: "record.circle", compact: true) { recordOutput(layout) }
                        .fixedSize().help("录制目标快捷键")
                }
            }
            FormRow("输出修饰") { ModifierButtonGroup(selection: $draft.output) }
        } else if draft.type == .shortcut {
            FormRow("快捷指令") { TextField("快捷指令名称", text: $draft.shortcutName) }
        }
    }

    private func draftTitle(_ key: KeyDescriptor?) -> String {
        switch draft.type {
        case .key: key?.label ?? "全部动作…"
        case .shortcut: "运行快捷指令…"
        case .openApp: "选择其他 App…"
        case .restore: "恢复此键默认行为"
        case .preset, .disabled: "全部动作…"
        }
    }

    @ViewBuilder private var scopeFields: some View {
        FormRow("生效范围") {
            ThemedSelectMenu("生效范围", options: [false, true], selection: $draft.scoped) { $0 ? "指定 App" : "全局" }
        }
        if draft.scoped {
            FormRow("指定 App") {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(draft.apps) { app in
                        HStack {
                            appLabel(app.id)
                            Spacer()
                            ThemedSecondaryButton("移除此 App", icon: "minus") { draft.apps.removeAll { $0.id == app.id } }
                                .labelStyle(.iconOnly).help("移除 \(app.name)")
                        }
                    }
                    ThemedSecondaryButton("添加本机 App…", icon: "plus", fullWidth: true) {
                        pickingLaunchTarget = false
                        pickingApp = true
                    }
                }
            }
        }
    }

    private func candidate(input: KeyCombo, layout: KeyboardLayout) -> HostRemapRule? {
        guard !draft.scoped || !draft.apps.isEmpty, let action = draftAction(layout) else { return nil }
        // Editing a prefilled global binding keeps its identity. Adding an app override must leave it intact.
        if inspector == .key, selectedRule == nil, !draft.scoped, draft.input == input,
           var existing = studio.remapConfig.customRules.first(where: { $0.input == input && $0.appScope == nil }) {
            existing.action = action
            return existing
        }
        return HostRemapRule(id: draft.id, input: input, action: action, appScope: draft.scoped ? draft.apps.map(\.id) : nil,
                             enabled: draft.enabled)
    }

    private func draftAction(_ layout: KeyboardLayout) -> MacAction? {
        let action: MacAction
        switch draft.type {
        case .key:
            let key = layout.keys.first { $0.id == draft.target }
            let fallback = draft.target == Self.forwardDeleteTarget ? MacKeyCode.forwardDelete : draft.fallbackCode
            guard let code = key?.macKeyCode ?? fallback else { return nil }
            action = .key(KeyCombo(keyCode: code, modifiers: draft.output))
        case let .preset(preset): action = preset
        case .restore: return nil
        case .openApp:
            guard let app = draft.launchApp else { return nil }
            action = .openApp(bundleID: app.id, name: app.name)
        case .shortcut:
            let name = draft.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            action = .shortcut(name: name)
        case .disabled:
            action = .disabled
        }
        return action
    }

    private func canApply(tier: Tier?, layout: KeyboardLayout, rule: HostRemapRule?) -> Bool {
        if draft.type == .restore { return tier != nil }
        let destination = layout.keys.first { $0.id == draft.target }
        switch tier {
        case .mac: return rule != nil
        case .firmware: return draft.type == .disabled || destination?.fwCode != nil
        case .hidutil: return destination?.hidUsage != nil
        case nil: return false
        }
    }

    private func apply(_ key: KeyDescriptor, tier: Tier?, layout: KeyboardLayout, rule: HostRemapRule?) {
        if draft.type == .restore {
            let match = studio.resolver(layout).resolve(key, layer: firmwareLayer)
            switch tier {
            case .mac:
                guard let rule = savedRule(match), studio.removeRule(rule.id, undoManager: undoManager) else { return }
            case .hidutil:
                if let source = match.effectiveHIDUsage { studio.setHidutil(source: source, destination: nil) }
            case .firmware: studio.setMapping(key: key, layer: firmwareLayer, action: .restoreDefault)
            case nil: return
            }
            select(key)
            return
        }
        let destination = layout.keys.first { $0.id == draft.target }
        switch tier {
        case .mac:
            if let rule {
                studio.saveRule(rule)
                if studio.remapConfig.customRules.contains(rule) { edit(rule, layout: layout) }
            }
        case .firmware:
            if let action = draft.type == .disabled ? FirmwareAction.disabled : destination?.fwCode.map(FirmwareAction.key) {
                studio.setMapping(key: key, layer: firmwareLayer, action: action)
            }
        case .hidutil:
            if let source = studio.resolver(layout).resolve(key, layer: firmwareLayer).effectiveHIDUsage,
               let target = destination?.hidUsage {
                studio.setHidutil(source: source, destination: target)
            }
        case nil:
            break
        }
    }

    private func conflictNotes(_ rule: HostRemapRule) -> some View {
        let notes = studio.conflicts(for: rule)
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(notes.enumerated()), id: \.offset) { note in
                Label(conflictTitle(note.element), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func conflictTitle(_ conflict: RuleConflict) -> String {
        switch conflict {
        case let .replacesExisting(rule):
            return rule.appScope == nil ? "将替换同一输入的全局规则" : "将替换重叠应用中的同输入规则"
        case .shadowedByScoped:
            return "在指定 App 中仍优先执行原有应用规则"
        case .overridesGlobal:
            return "指定 App 中优先于全局规则"
        case .overridesMacFunctionRow:
            return "优先于 Mac 功能键排"
        case let .mergedInputs(labels):
            return "该规则会同时影响物理键 " + labels.joined(separator: "、")
        case let .systemShortcutWarning(shortcut):
            return "与系统快捷键 \(shortcut) 重叠"
        case let .advancedTriggerWarning(message):
            return message
        }
    }

    private func comboWorkbench(_ layout: KeyboardLayout) -> some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    StudioSectionTitle(title: "绑定规则", icon: "command")
                    StudioChip(title: "全部", selected: !scopedOnly, compact: true) { scopedOnly = false }
                    StudioChip(title: "仅限 App", selected: scopedOnly, compact: true) { scopedOnly = true }
                    Spacer()
                    StudioChip(title: "录制新组合键", icon: "plus", selected: studio.recordingTarget == .input) {
                        startRecording(new: true)
                    }
                }
                let rules = studio.remapConfig.customRules.filter { !scopedOnly || $0.appScope != nil }
                if rules.isEmpty {
                    Text(scopedOnly ? "尚无指定 App 的规则。" : "点按键帽或录制组合键，然后选择目标动作。").font(.caption).foregroundStyle(theme.muted)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(rules) { rule in
                                HStack(spacing: 6) {
                                    Button { edit(rule, layout: layout) } label: {
                                        HStack {
                                            if let apps = rule.appScope {
                                                ForEach(apps, id: \.self) { appLabel($0) }
                                            }
                                            Text(comboTitle(rule.input, layout)).foregroundStyle(selectedRule == rule.id ? theme.accentText : theme.text)
                                            Text(actionTitle(rule.action, layout)).font(.caption2).foregroundStyle(theme.muted)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    ruleButtons(rule, layout: layout)
                                }
                                .font(.caption.weight(.medium)).padding(6)
                                .background(theme.accent.opacity(selectedRule == rule.id ? 0.17 : 0.06),
                                            in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func badges(_ flags: MacModifiers, key: String) -> [String] {
        [MacModifiers.command, .shift, .control, .option, .function].filter { flags.contains($0) }
            .map { $0.label.trimmingCharacters(in: .whitespaces) } + [key]
    }

    @ViewBuilder private func comboInspector(_ layout: KeyboardLayout) -> some View {
        let saved = studio.remapConfig.customRules.first { $0.id == selectedRule }
        let candidate = draft.input.flatMap { self.candidate(input: $0, layout: layout) }
        if let input = draft.input, studio.recordingTarget != .input {
            let key = comboTitle(KeyCombo(keyCode: input.keyCode), layout)
            let unchanged = saved != nil && saved == candidate
            hero(badges(input.modifiers, key: key), target: candidate.map { actionTitle($0.action, layout) } ?? "选择动作",
                 context: unchanged ? "" : "待保存", result: unchanged ? saved.map { studio.readiness(for: $0) } : nil, layout: layout)
        }
        InspectorSection("组合键录制器", icon: "record.circle") {
            if studio.recordingTarget == .input {
                HStack {
                    KeyBadges(keys: badges(studio.recordingModifiers, key: "…"))
                    Spacer()
                    Text("Esc 取消").font(.caption).foregroundStyle(theme.muted)
                }
            } else {
                InspectorFormGrid {
                    actionFields(layout)
                    scopeFields
                    FormRow("生效位置") { Text(Tier.mac.rawValue) }
                }
                Text(Tier.mac.subtitle).font(.caption).foregroundStyle(theme.muted)
                if let candidate { conflictNotes(candidate) }
                ThemedPrimaryButton(saved == nil ? "保存规则" : "更新规则", icon: "checkmark", fullWidth: true) {
                    guard let candidate else { return }
                    studio.saveRule(candidate)
                    if studio.remapConfig.customRules.contains(candidate) { edit(candidate, layout: layout) }
                }
                .disabled(studio.recording || candidate == nil)
            }
        } accessory: {
            ThemedSecondaryButton(studio.recording ? "取消录制" : draft.input == nil ? "开始录制" : "重新录制",
                                  icon: studio.recording ? "stop.fill" : "record.circle") {
                if studio.recording { cancelRecording() } else { startRecording(new: false) }
            }
        }
    }

    private func ruleItem(_ rule: HostRemapRule, layout: KeyboardLayout) -> some View {
        HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                Button(comboTitle(rule.input, layout)) { edit(rule, layout: layout) }
                    .buttonStyle(.plain).foregroundStyle(selectedRule == rule.id ? theme.accentText : theme.text)
                Text(actionTitle(rule.action, layout)).lineLimit(1).foregroundStyle(theme.muted)
                Text(studio.readiness(for: rule).title).font(.caption2).foregroundStyle(theme.muted)
                if let apps = rule.appScope { ForEach(apps, id: \.self) { appLabel($0) } }
            }
            Spacer(minLength: 0)
            ruleButtons(rule, layout: layout)
        }
        .font(.caption)
        .padding(6)
        .background(theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }

    private func ruleButtons(_ rule: HostRemapRule, layout: KeyboardLayout) -> some View {
        HStack(spacing: 6) {
            Toggle("启用规则", isOn: Binding(get: { rule.enabled }, set: { enabled in
                studio.toggleRule(rule.id)
                if draft.id == rule.id { draft.enabled = studio.remapConfig.customRules.first { $0.id == rule.id }?.enabled ?? enabled }
            }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            ThemedSecondaryButton("编辑规则", icon: "pencil") { edit(rule, layout: layout) }
                .labelStyle(.iconOnly).help("编辑规则")
            ThemedSecondaryButton("删除规则", icon: "trash") {
                guard studio.removeRule(rule.id, undoManager: undoManager) else { return }
                if selectedRule == rule.id { selection = .none }
                if draft.id == rule.id { draft = Draft() }
            }
            .labelStyle(.iconOnly).help("删除规则")
        }
    }

    private func restoreSelection() {
        selection = studio.remapConfig.customRules.contains { $0.id == draft.id } ? .rule(draft.id) : .none
    }

    private func cancelRecording() {
        studio.cancelRecording()
        if selection == .recording { restoreSelection() }
        studio.testingInput = false
    }

    private func startRecording(new: Bool) {
        cancelRecording()
        pendingQuick = []
        if new { draft = Draft() }
        selection = .recording
        inspector = .combos
        studio.recordCombo { combo in
            if let combo { draft.input = combo }
            restoreSelection()
        }
    }

    private func edit(_ rule: HostRemapRule, layout: KeyboardLayout) {
        cancelRecording()
        pendingQuick = []
        selection = .rule(rule.id)
        let resolver = studio.resolver(layout)
        let layers = resolver.matchingLayers(for: rule.input)
        if !layers.contains(firmwareLayer) || sourceKey(for: rule.input, in: resolver, layer: firmwareLayer) == nil {
            selectedLayer = layers.first { sourceKey(for: rule.input, in: resolver, layer: $0) != nil } ?? layers.first ?? .base
        }
        tier = .mac
        inspector = rule.input.modifiers.isEmpty ? .key : .combos
        var edit = Draft(id: rule.id, enabled: rule.enabled, input: rule.input)
        edit.scoped = rule.appScope != nil
        edit.apps = (rule.appScope ?? []).map { id in
            AppChoice(id: id, name: AppIconCache.shared.name(id))
        }
        edit.setAction(rule.action, layout: layout)
        draft = edit
    }

    private func labels(_ layout: KeyboardLayout) -> [String: KeycapCanvas.MappingLabel] {
        let resolver = studio.resolver(layout)
        let actualModifiers = layout.keys.reduce(into: MacModifiers()) { flags, key in
            guard studio.pressedKeys.contains(key.id) else { return }
            let output = resolver.resolve(key, layer: studio.pressedLayer).systemKey
            flags.formUnion(MacKeyCode.modifier(forHIDUsage: output?.hidUsage))
        }
        var result: [String: KeycapCanvas.MappingLabel] = [:]
        for key in layout.keys {
            let isDown = studio.pressedKeys.contains(key.id)
            let sourceLayer = isDown ? studio.pressedLayer : firmwareLayer
            let match = resolver.resolve(key, layer: sourceLayer, modifiers: isDown ? actualModifiers : [])
            if let action = match.finalAction {
                let title = actionTitle(action, layout)
                let glyph: KeycapCanvas.MappingLabel.Glyph
                if case let .openApp(id, name) = action { glyph = .app(bundleID: id, name: name) }
                else if let symbol = Self.functionRowLegend(for: action) { glyph = .symbol(symbol) }
                else { glyph = .text(title) }
                result[key.id] = .init(glyph: glyph, origin: .mac, accessibilityText: title)
            } else if match.systemKey != match.firmwareKey {
                let title = match.systemKey?.macLegend ?? match.systemKey?.label ?? "未知输出"
                result[key.id] = .init(glyph: .text(title), origin: .mac, accessibilityText: title)
            } else if let trigger = match.advancedTrigger {
                result[key.id] = .init(glyph: .text(trigger), origin: .keyboard, accessibilityText: trigger)
            } else if match.firmwareKey != key && match.firmwareAction != .restoreDefault {
                let title = match.firmwareAction == .disabled ? "禁用" : match.firmwareKey?.label ?? "未知动作"
                result[key.id] = .init(glyph: .text(title), origin: .keyboard, accessibilityText: title)
            }
        }
        return result
    }

    private func pressedSummary(_ layout: KeyboardLayout) -> String {
        let resolved = labels(layout)
        let values = layout.keys.filter { studio.pressedKeys.contains($0.id) }.map { key in
            resolved[key.id].map { "\(key.label) → \($0.accessibilityText)" } ?? (key.macLegend ?? key.label)
        }
        return values.joined(separator: " · ")
    }

    private func comboHighlights(_ layout: KeyboardLayout) -> Set<String> {
        if selection == .recording {
            return Set(layout.keys.filter { key in
                let flag = MacKeyCode.modifier(forHIDUsage: key.hidUsage)
                return !flag.isEmpty && studio.recordingModifiers.contains(flag)
            }.map(\.id))
        }
        let input = inspector == .combos ? draft.input : studio.remapConfig.customRules.first { $0.id == selectedRule }?.input
        guard let input else { return [] }
        return studio.resolver(layout).highlights(input)
    }

    private func escapeTier(_ shortcut: EscapeShortcut) -> Tier? {
        guard let layout = studio.template?.layout else { return nil }
        let result = studio.resolver(layout).resolve(shortcut.source)
        if let action = result.finalAction {
            guard let target = shortcut.target.macKeyCode, action == .key(.init(keyCode: target)) else { return nil }
            return .mac
        }
        guard result.systemKey == shortcut.target else { return nil }
        return result.systemKey == result.firmwareKey ? .firmware : .hidutil
    }

    private func toggleEscape(_ shortcut: EscapeShortcut) {
        guard let layout = studio.template?.layout else { return }
        let match = studio.resolver(layout).resolve(shortcut.source)
        switch escapeTier(shortcut) {
        case .firmware: studio.setMapping(key: shortcut.source, layer: .base, action: .restoreDefault)
        case .hidutil:
            if let source = match.effectiveHIDUsage { studio.setHidutil(source: source, destination: nil) }
        case .mac:
            if let id = match.matchedRuleID { studio.removeRule(id, undoManager: undoManager) }
        case nil:
            if studio.capability((any FirmwareKeymap).self) != nil, shortcut.source.fwCode != nil,
               let code = shortcut.target.fwCode {
                studio.setMapping(key: shortcut.source, layer: .base, action: .key(code))
            } else if studio.hidutilTarget != nil, let source = match.effectiveHIDUsage, let target = shortcut.target.hidUsage {
                studio.setHidutil(source: source, destination: target)
            } else if let input = match.input, let target = shortcut.target.macKeyCode {
                studio.saveRule(input: input, action: .key(KeyCombo(keyCode: target)), scope: nil)
            }
        }
    }

    private func knobTitle(_ knob: KnobDescriptor) -> String {
        knob.name ?? (studio.knobs.count == 1 ? "旋钮" : "旋钮 · \(knob.id)")
    }

    private func expandedKnobSection(_ knob: KnobDescriptor) -> some View {
        let options = studio.capability((any KnobControl).self)?.options(for: knob.id) ?? KnobOptions()
        let positions = options.directions.indices.compactMap { UInt8(exactly: $0) }
        let modes = options.knobModes
        return InspectorSection(knobTitle(knob), icon: "dial.medium") {
            InspectorFormGrid {
                if !modes.isEmpty {
                    FormRow("旋钮模式") {
                        ThemedSelectMenu("旋钮模式", options: modes.indices.compactMap { UInt8(exactly: $0) }, selection: Binding(
                            get: { studio.knobMode(knobID: knob.id) ?? 0 },
                            set: { studio.setKnobMode(knobID: knob.id, mode: $0) }
                        )) {
                            modes.indices.contains(Int($0)) ? modes[Int($0)] : "未识别"
                        }
                    }
                }
                ForEach(positions, id: \.self) { direction in
                    let label = options.directions[Int(direction)]
                    FormRow(label) {
                        ThemedSelectMenu(label, options: options.knobPresets.map { Optional($0.code) }, selection: Binding(
                            get: { studio.knobAction(knobID: knob.id, position: direction) },
                            set: { code in
                                if let code { studio.setKnobAction(knobID: knob.id, position: direction, action: code) }
                            }
                        )) { code in
                            guard let code else { return "设备默认" }
                            return options.knobPresets.first { $0.code == code }?.title ?? "自定义动作码"
                        }
                        .disabled(options.knobPresets.isEmpty)
                    }
                }
            }
            .disabled(!studio.canWriteHardware)
            if !positions.isEmpty {
                ThemedCollapsibleSection("自定义动作码") {
                    ThemedSelectMenu("方向", options: positions, selection: $knobPosition) {
                        options.directions.indices.contains(Int($0)) ? options.directions[Int($0)] : "选择方向"
                    }
                    HStack {
                        TextField("十六进制动作码", text: $customKnobAction).textFieldStyle(ThemedTextFieldStyle())
                        let action = Self.parseKnobAction(customKnobAction)
                        ThemedPrimaryButton("应用") {
                            if let action { studio.setKnobAction(knobID: knob.id, position: knobPosition, action: action) }
                        }
                        .disabled(action == nil || !studio.canWriteHardware)
                    }
                }
            }
        } accessory: {
            if studio.knobs.count > 1 {
                ThemedSelectMenu("选择旋钮", options: studio.knobs.map(\.id),
                                 selection: Binding(get: { knob.id }, set: selectKnob), compact: true) { id in
                    studio.knobs.first { $0.id == id }.map(knobTitle) ?? id
                }
            }
        }
    }

    private func loadKnobAction() {
        customKnobAction = storedKnobAction.map { String(format: "%04X", $0) } ?? ""
    }

    private func comboTitle(_ combo: KeyCombo, _ layout: KeyboardLayout) -> String {
        MacAction.key(combo).actionTitle(layout)
    }

    private func actionTitle(_ action: MacAction, _ layout: KeyboardLayout) -> String {
        action.actionTitle(layout)
    }

    static func escapeShortcuts(in layout: KeyboardLayout) -> [EscapeShortcut] {
        guard let escape = layout.keys.first(where: { $0.macKeyCode == MacKeyCode.escape }) else { return [] }
        return [(MacKeyCode.forwardDelete, "Del → Esc"), (MacKeyCode.backspace, "Backspace → Esc")].compactMap { code, title in
            layout.keys.first { $0.macKeyCode == code }.map { EscapeShortcut(title: title, source: $0, target: escape) }
        }
    }

    static func parseKnobAction(_ input: String) -> UInt16? {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = code.lowercased().hasPrefix("0x") ? code.dropFirst(2) : code[...]
        guard (1...4).contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt16(digits, radix: 16)
    }

    static func functionRowLegend(for action: MacAction) -> String? {
        switch action {
        case .media, .missionControl, .spotlight, .system, .keyboard: action.actionSymbol
        case .key, .openApp, .shortcut, .disabled: nil
        }
    }

}

private struct AdvancedBindingEditor: View {
    let studio: StudioModel
    let layout: KeyboardLayout
    let key: KeyDescriptor
    let layer: KeyLayer
    let capability: AdvancedKeyCapability
    let match: ResolvedMapping

    @State private var mode = AdvancedKeyMode.modTap
    @State private var stages = DKSConfig(down1: 0, down2: 0, up1: 0, up2: 0)
    @State private var term: UInt16 = 200
    @State private var partner = ""
    @State private var resolution = SOCDResolution.neutral
    @State private var macro = MacroDefinition(id: UUID().uuidString, name: "", steps: [])
    @State private var step = MacroStep(usage: 0, isDown: true, delayMs: 0)

    private var pair: SOCDPair? {
        studio.boardSOCDPairs.first { $0.layer == layer && ($0.keyA == key.id || $0.keyB == key.id) }
    }

    private var binding: FirmwareAction? {
        studio.boardMappings.first { $0.keyID == key.id && $0.layer == layer }?.action
    }

    private var savedMacro: MacroDefinition? { studio.boardMacros.first { $0.id == macro.id } }

    private var action: FirmwareAction? {
        switch mode {
        case .modTap:
            guard stages.down1 != 0, stages.down2 != 0, term > 0 else { return nil }
            return .modTap(tapUsage: stages.down1, holdUsage: stages.down2, termMs: term)
        case .rapidSelect:
            return partner.isEmpty ? nil : .rapidSelect(partnerKeyID: partner)
        case .dks:
            let outputs = [stages.down1, stages.down2, stages.up1, stages.up2]
            return outputs.allSatisfy { $0 == 0 } ? nil : .dks(stages)
        case .toggle:
            return stages.down1 == 0 ? nil : .toggle(usage: stages.down1)
        case .socd:
            return partner.isEmpty ? nil : .socd(.init(partnerKeyID: partner, resolution: resolution))
        case .macro:
            return savedMacro == macro ? .macro(id: macro.id, name: macro.name) : nil
        }
    }

    var body: some View {
        ThemedCollapsibleSection("高级键", icon: "keyboard", status: match.advancedTrigger, active: match.hasAdvancedTrigger) {
            InspectorFormGrid {
                FormRow("触发方式") {
                    ThemedSelectMenu("触发方式", options: capability.supportedModes, selection: $mode, title: modeTitle)
                        .disabled(pair != nil)
                }
                switch mode {
                case .modTap:
                    usageRow("点按", $stages.down1)
                    usageRow("长按", $stages.down2)
                    FormRow("长按阈值") {
                        HStack { TextField("毫秒", value: $term, format: .number); Text("毫秒") }
                    }
                case .toggle:
                    usageRow("切换按键", $stages.down1)
                case .dks:
                    usageRow("按下 1", $stages.down1)
                    usageRow("按下 2", $stages.down2)
                    usageRow("松开 1", $stages.up1)
                    usageRow("松开 2", $stages.up2)
                case .rapidSelect, .socd:
                    partnerFields
                case .macro:
                    macroFields
                }
            }
            if mode == .macro { macroActions }
            if let warning = match.advancedConflict {
                Text(warning).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                ThemedPrimaryButton("应用高级键", icon: "checkmark", fullWidth: true, action: apply)
                    .disabled(action == nil || !studio.canWriteHardware)
                if let pair {
                    ThemedSecondaryButton("移除键对") { studio.removeSOCDPair(pair.id) }
                        .disabled(!studio.canWriteHardware)
                } else if binding != nil && match.hasAdvancedTrigger {
                    ThemedSecondaryButton("解除绑定") {
                        studio.setMapping(key: key, layer: layer, action: .restoreDefault)
                    }
                    .disabled(!studio.canWriteHardware)
                }
            }
        }
        .onChange(of: match.firmwareAction, initial: true) { loadBinding() }
        .onChange(of: studio.boardMacros) { previous, _ in
            if let savedMacro { macro = savedMacro }
            else if previous.contains(where: { $0.id == macro.id }) { selectMacro(nil) }
        }
    }

    private func usageRow(_ title: String, _ selection: Binding<UInt16>) -> some View {
        let usages = layout.keys.compactMap(\.hidUsage)
        var seen: Set<UInt16> = []
        let choices = ([0] + usages).filter { seen.insert($0).inserted }
        return FormRow(title) {
            ThemedSelectMenu(title, options: choices, selection: selection, title: usageTitle)
        }
    }

    private func usageTitle(_ usage: UInt16) -> String {
        guard usage != 0 else { return "未设置" }
        return layout.keys.first { $0.hidUsage == usage }?.label ?? "其他按键"
    }

    @ViewBuilder private var partnerFields: some View {
        FormRow("配对按键") {
            let keys = layout.keys.filter { $0.id != key.id && !$0.fnReserved && ($0.fwCode != nil || $0.matrix != nil) }
            ThemedSelectMenu("配对按键", options: keys.map(\.id), selection: $partner) { id in
                keys.first { $0.id == id }?.label ?? "选择按键"
            }
        }
        if mode == .socd {
            FormRow("同时按下") {
                let choices: [SOCDResolution] = [.neutral, .firstInputPriority, .lastInputPriority]
                ThemedSelectMenu("同时按下", options: choices, selection: $resolution) {
                    switch $0 {
                    case .neutral: "两键都不触发"
                    case .firstInputPriority: "先按优先"
                    case .lastInputPriority: "后按优先"
                    }
                }
            }
        }
    }

    @ViewBuilder private var macroFields: some View {
        FormRow("选择宏") {
            let ids = studio.boardMacros.map { Optional($0.id) } + [nil]
            ThemedSelectMenu("选择宏", options: ids, selection: Binding(get: { savedMacro?.id }, set: selectMacro)) { id in
                studio.boardMacros.first { $0.id == id }?.name ?? "新建宏"
            }
        }
        FormRow("名称") { TextField("宏名称", text: $macro.name) }
        usageRow("步骤按键", $step.usage)
        FormRow("按键动作") {
            SegmentedControlRow(options: [true, false], selection: $step.isDown) { $0 ? "按下" : "松开" }
        }
        FormRow("延迟") {
            HStack { TextField("毫秒", value: $step.delayMs, format: .number); Text("毫秒") }
        }
    }

    @ViewBuilder private var macroActions: some View {
        ForEach(Array(macro.steps.enumerated()), id: \.offset) { index, value in
            HStack {
                Text("\(index + 1) · \(usageTitle(value.usage)) \(value.isDown ? "按下" : "松开") · \(value.delayMs) 毫秒")
                    .font(.caption)
                Spacer()
                ThemedSecondaryButton("移除步骤", icon: "minus") {
                    if macro.steps.indices.contains(index) { macro.steps.remove(at: index) }
                }
                .labelStyle(.iconOnly)
            }
        }
        HStack {
            ThemedSecondaryButton("添加步骤", icon: "plus") {
                macro.steps.append(step)
                step.isDown.toggle()
            }
            .disabled(step.usage == 0 || macro.steps.count >= (capability.maxMacroSteps ?? .max))
            ThemedSecondaryButton("保存宏") { studio.saveMacro(macro) }
                .disabled(!studio.canWriteHardware || savedMacro == macro || macro.steps.isEmpty ||
                          macro.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (savedMacro == nil && studio.boardMacros.count >= (capability.maxMacros ?? .max)))
            if savedMacro != nil {
                ThemedSecondaryButton("删除宏", icon: "trash") { studio.removeMacro(macro.id) }
                    .disabled(!studio.canWriteHardware)
            }
        }
        if savedMacro != macro { Text("先保存宏，再绑定到当前按键。").font(.caption) }
    }

    private func selectMacro(_ id: String?) {
        macro = studio.boardMacros.first { $0.id == id } ?? .init(id: UUID().uuidString, name: "", steps: [])
    }

    private func apply() {
        guard let action else { return }
        if mode != .socd {
            studio.setMapping(key: key, layer: layer, action: action)
            return
        }
        if case .socd = binding {
            studio.setMapping(key: key, layer: layer, action: action)
            return
        }
        guard binding == nil, !studio.boardMappings.contains(where: { $0.keyID == partner && $0.layer == layer }) else {
            studio.reportMapping(.failed("请先解除这两个按键在当前层的绑定"))
            return
        }
        studio.saveSOCDPair(.init(id: pair?.id ?? UUID().uuidString, keyA: key.id, keyB: partner,
                                  resolution: resolution, layer: layer))
    }

    private func loadBinding() {
        mode = capability.supportedModes.first ?? .modTap
        stages = .init(down1: key.hidUsage ?? 0, down2: 0, up1: 0, up2: 0)
        partner = ""
        switch match.firmwareAction {
        case let .modTap(tap, hold, milliseconds):
            mode = .modTap
            stages.down1 = tap
            stages.down2 = hold
            term = milliseconds
        case let .dks(config): mode = .dks; stages = config
        case let .toggle(usage): mode = .toggle; stages.down1 = usage
        case let .rapidSelect(id): mode = .rapidSelect; partner = id
        case let .socd(config): mode = .socd; partner = config.partnerKeyID; resolution = config.resolution
        case let .macro(id, _): mode = .macro; selectMacro(id)
        default: break
        }
    }

    private func modeTitle(_ mode: AdvancedKeyMode) -> String {
        switch mode {
        case .modTap: "点按与长按 · MT"
        case .rapidSelect: "快速选择 · RS"
        case .dks: "分段触发 · DKS"
        case .toggle: "切换按键 · TGL"
        case .socd: "冲突键对 · SOCD"
        case .macro: "宏"
        }
    }
}
