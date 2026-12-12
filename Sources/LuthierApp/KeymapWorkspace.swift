import AppKit
import KeyboardKit
import MacRemap
import SwiftUI
import UniformTypeIdentifiers

enum KeymapSelection: Equatable {
    case none, key(String), rule(UUID), recording, knob
}

struct KeymapWorkspace: View {
    struct EscapeShortcut {
        let title: String
        let source: KeyDescriptor
        let target: KeyDescriptor
    }

    private enum Layer: String, CaseIterable {
        case mac = "Mac 最终语义"
        case base = "固件基础层 (L0)"
        case fn = "Fn 组合层"
    }

    private enum Tier: String, CaseIterable {
        case firmware = "键盘内置"
        case hidutil = "macOS 系统映射"
        case mac = "Mac 增强"
    }

    private enum Inspector: String, CaseIterable {
        case key = "单键绑定", combos = "组合键", apps = "按应用"
    }

    private enum Destination: String, CaseIterable {
        case key = "按键"
        case media = "媒体与 Mac 功能"
        case openApp = "启动 App"
        case shortcut = "运行快捷指令"
        case disabled = "禁用"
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
        var mediaAction = MacAction.media(.playPause)
        var launchApp: AppChoice?
        var shortcutName = ""
        var scoped = false
        var apps: [AppChoice] = []
    }

    private enum QuickBinding: String, CaseIterable {
        case escape = "Esc", playPause = "播放/暂停", missionControl = "调度中心", openApp = "启动 App"

        var icon: String {
            switch self {
            case .escape: "escape"
            case .playPause: "playpause"
            case .missionControl: "rectangle.3.group"
            case .openApp: "app.dashed"
            }
        }
    }

    @Environment(\.studioTheme) private var theme
    @Environment(\.undoManager) private var undoManager
    let studio: StudioModel
    var openOLED: () -> Void = {}
    @State private var layer = Layer.mac
    @State private var tier = Tier.mac
    @State private var inspector = Inspector.key
    @State private var selection = KeymapSelection.none

    private var selectedRule: UUID? {
        if case let .rule(id) = selection { return id }
        return nil
    }

    private var selected: String? {
        if case let .key(id) = selection { return id }
        guard case .rule = selection, let input = draft.input, let layout = studio.template?.layout else { return nil }
        let resolver = studio.resolver(layout)
        let source: KeyLayer = input.modifiers.contains(.function) ? .fn : .base
        return layout.keys.first { resolver.resolve($0, layer: source).effectiveMacKeyCode == input.keyCode }?.id
    }

    @State private var draft = Draft()
    @State private var pickingApp = false
    @State private var pickingLaunchTarget = false
    @State private var quickLaunchKey: String?
    @State private var knobPosition: UInt8 = 1
    @State private var knobAction: UInt16?
    @State private var customKnobAction = ""
    @State private var knobMode: UInt8 = 0

    private static let forwardDeleteTarget = "mac.forwardDelete"
    private var options: KnobOptions { studio.capability((any KnobControl).self)?.options ?? .init() }

    var body: some View {
        if let template = studio.template {
            let layout = template.layout
            StudioWorkspace {
                toolbar(layout)
            } stage: {
                KeyboardStage(studio: studio, template: template,
                              canvas: KeycapCanvas(layout: layout, mode: .keymapSelect, mappings: labels(layout),
                                                   selectedKey: selected, pressedKeys: studio.pressedKeys,
                                                   comboKeys: comboHighlights(layout), oledPreview: studio.oledPreview,
                                                   slotLabel: studio.previewSlotLabel, knobSelected: selection == .knob,
                                                   onOLED: openOLED, onOLEDDoubleTap: { studio.cycleOledSlot(); openOLED() },
                                                   onKnob: selectKnob, onKey: select))
            } workbench: {
                comboWorkbench(layout)
            } inspector: {
                if selection == .knob, template.capabilities.knob { knobInspector }
                else {
                    SegmentedControlRow(options: Inspector.allCases, selection: Binding(
                        get: { inspector }, set: { value in
                            guard value != inspector else { return }
                            cancelRecording()
                            if value == .combos || inspector == .combos {
                                selection = selected.map(KeymapSelection.key) ?? .none
                                draft = Draft()
                            }
                            inspector = value
                        }
                    )) { $0.rawValue }
                    switch inspector {
                    case .key: singleBinding(layout)
                    case .apps: scopeRules(layout)
                    case .combos: comboInspector(layout)
                    }
                }
            }
            .onChange(of: studio.selection) {
                cancelRecording()
                selection = .none
                inspector = .key
                draft = Draft()
            }
            .onChange(of: studio.activeProfile) {
                cancelRecording()
                selection = .none
                draft = Draft()
            }
            .onChange(of: studio.recording) {
                if !studio.recording && selection == .recording { restoreSelection() }
            }
            .onChange(of: knobPosition, initial: true) { loadKnobAction() }
            .onChange(of: studio.boardProfileSettings) { loadKnobAction() }
            .onChange(of: studio.status.knobMode, initial: true) {
                if let mode = studio.status.knobMode, options.knobModes.indices.contains(Int(mode)) { knobMode = mode }
            }
            .onDisappear { cancelRecording(); studio.testingInput = false }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                cancelRecording()
                studio.testingInput = false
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

    private func toolbar(_ layout: KeyboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                ForEach(Layer.allCases, id: \.self) { item in
                    StudioChip(title: item.rawValue, selected: layer == item) {
                        cancelRecording()
                        selection = selected.map(KeymapSelection.key) ?? .none
                        inspector = .key
                        layer = item
                        draft = Draft()
                        tier = item == .mac ? .mac : .firmware
                    }
                }
                Spacer(minLength: 1)
                StudioChip(title: studio.demo ? "演示权限" : studio.axTrusted ? "辅助功能已授权" : "授权辅助功能",
                           icon: studio.axTrusted ? "checkmark.shield" : "hand.raised", selected: studio.axTrusted) {
                    if !studio.demo, !studio.axTrusted { openAccessibilitySettings() }
                    studio.refreshPermission()
                }
            }
            HStack(spacing: 5) {
                StudioChip(title: "Mac F1–F12", selected: studio.remapConfig.macFunctionRowEnabled) {
                    studio.setFunctionRow(!studio.remapConfig.macFunctionRowEnabled)
                }
                ForEach(Self.escapeShortcuts(in: layout).prefix(1), id: \.source.id) { shortcut in
                    StudioChip(title: shortcut.title, selected: escapeTier(shortcut) != nil) { toggleEscape(shortcut) }
                }
                Spacer()
                if !studio.pressedKeys.isEmpty {
                    Text(pressedSummary(layout)).font(.caption2.monospaced()).lineLimit(1).foregroundStyle(theme.accent)
                }
            }
        }
    }

    private func selectKnob() {
        cancelRecording()
        selection = .knob
        draft = Draft()
    }

    private func select(_ key: KeyDescriptor) {
        cancelRecording()
        selection = .key(key.id)
        inspector = .key
        draft = Draft()
        quickLaunchKey = nil
        tier = layer == .mac ? .mac : .firmware
    }

    private func singleBinding(_ layout: KeyboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let id = selected, let key = layout.keys.first(where: { $0.id == id }) {
                let available = availableTiers(key, layout: layout, draft: draft)
                let effective = available.contains(tier) ? tier : available.first
                let match = studio.resolver(layout).resolve(key, layer: firmwareLayer)
                let rule = match.input.flatMap { candidate(input: $0, layout: layout) }
                singleHero(key, match: match, layout: layout)
                quickBindings(key, layout: layout)
                InspectorSection("绑定设置") {
                    InspectorFormGrid {
                        actionFields(layout, currentTier: effective)
                        scopeFields
                        FormRow("应用方式") {
                            if let effective {
                                Picker("应用方式", selection: Binding(get: { effective }, set: { tier = $0 })) {
                                    ForEach(available, id: \.self) { Text($0.rawValue) }
                                }
                            } else { Text("当前输入不支持此动作").foregroundStyle(.secondary) }
                        }
                    }
                    bindingNotes(key, layout: layout, effective: effective, rule: rule)
                    HStack {
                        Button(effective == .mac && selectedRule != nil ? "更新规则" : "应用绑定") {
                            applySingleBinding(key, layout: layout)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canApply(tier: effective, layout: layout, rule: rule))
                        if effective == .firmware {
                            Button("恢复默认") { studio.setMapping(key: key, layer: firmwareLayer, action: .restoreDefault) }
                        } else if effective == .hidutil, let usage = match.effectiveHIDUsage,
                                  studio.hidutilMappings.contains(where: { $0.sourceUsage == usage }) {
                            Button("移除映射") { studio.setHidutil(source: usage, destination: nil) }
                        }
                    }
                }
                if let input = match.input {
                    ForEach(studio.remapConfig.customRules.filter {
                        $0.input.keyCode == input.keyCode && $0.input.modifiers.contains(.function) == (layer == .fn)
                    }) { rule in ruleItem(rule, layout: layout) }
                }
            } else {
                InspectorSection("单键绑定", icon: "keyboard") {
                    Text("点按键帽查看当前动作和可用绑定。").font(.callout).foregroundStyle(theme.muted)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Toggle("启用 Mac 增强", isOn: Binding(get: { studio.remapConfig.l2Enabled }, set: studio.setL2Enabled))
                    .toggleStyle(.switch).controlSize(.small)
                if studio.remapConfig.macFunctionRowEnabled {
                    Text("按住任意修饰键或 Fn 时自动透传标准 F1–F12").font(.caption).foregroundStyle(theme.muted)
                }
            }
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
            Text("Mac 增强作用于当前 Mac 会话").font(.caption).foregroundStyle(theme.muted)
            if let rule { conflictNotes(rule) }
        } else if studio.hidutilTarget == nil && studio.device?.identity.link == .receiver {
            Text("接收器连接不支持 macOS 系统映射").font(.caption).foregroundStyle(theme.muted)
        }
    }

    private func singleHero(_ key: KeyDescriptor, match: ResolvedMapping, layout: KeyboardLayout) -> some View {
        let rules = studio.remapConfig.customRules
        let saved = rules.first { $0.id == selectedRule }
            ?? rules.first { $0.id == match.matchedRuleID }
            ?? rules.first { $0.input == match.input && match.finalAction == nil && match.systemKey == key }
        let target: String
        let result: MappingApplyResult?
        var context = ""
        if let saved, layer != .base {
            target = actionTitle(saved.action, layout)
            result = studio.readiness(for: saved)
        } else if let action = match.finalAction, layer != .base {
            target = actionTitle(action, layout)
            result = studio.demo ? .simulated : .activeOnMac
        } else if match.systemKey != match.firmwareKey && layer != .base {
            target = match.systemKey?.label ?? "未知输出"
            result = studio.demo ? .simulated : .appliedToSystem
        } else {
            target = match.firmwareKey?.label ?? (match.firmwareAction == .disabled ? "禁用" : "未知输出")
            context = layer == .fn ? "键盘 Fn 层" : "键盘基础层"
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
                    FormRow("键盘 L0") { Text(match?.firmwareKey?.label ?? (match?.firmwareAction == .disabled ? "禁用" : "—")) }
                    FormRow("系统 L1") {
                        Text((sample.input ?? match?.input).map { comboTitle($0, layout) } ?? match?.systemKey?.label ?? "—")
                    }
                    FormRow("规则 L2") {
                        if case let .perform(action) = decision {
                            Text(actionTitle(action, layout) + (sample.decision == nil ? "（推导）" : ""))
                        } else { Text(sample.decision == nil ? "—" : "未命中") }
                    }
                    FormRow("派发状态") { Text(sample.status) }
                }
            } else {
                Text(studio.demo ? "按下按键测试演示规则，不会派发系统事件。" : "按下一个物理键查看映射与派发状态。")
                    .font(.callout)
            }
        }
        .frame(width: 330).padding()
        .background {
            if studio.demo {
                WindowKeyMonitor { event in
                    guard let key = layout.keys.first(where: { $0.macKeyCode == event.keyCode }) else { return false }
                    var flags = MacModifiers()
                    if event.modifierFlags.contains(.command) { flags.insert(.command) }
                    if event.modifierFlags.contains(.control) { flags.insert(.control) }
                    if event.modifierFlags.contains(.shift) { flags.insert(.shift) }
                    if event.modifierFlags.contains(.option) { flags.insert(.option) }
                    studio.inspectPhysical(key, layer: firmwareLayer, modifiers: flags)
                    return true
                }
            }
        }
    }

    private func needsMac(_ draft: Draft) -> Bool {
        draft.scoped || draft.type == .media || draft.type == .openApp || draft.type == .shortcut || (draft.type == .key && !draft.output.isEmpty)
    }

    private var firmwareLayer: KeyLayer { layer == .fn ? .fn : .base }

    private func availableTiers(_ key: KeyDescriptor, layout: KeyboardLayout, draft: Draft) -> [Tier] {
        if selectedRule == draft.id { return [.mac] }
        var result: [Tier] = []
        let destination = layout.keys.first { $0.id == draft.target }
        if !needsMac(draft) {
            if !(layer == .fn && draft.type == .disabled), studio.capability((any FirmwareKeymap).self) != nil, key.fwCode != nil, !key.fnReserved,
               draft.target == nil || draft.type == .disabled || destination?.fwCode != nil {
                result.append(.firmware)
            }
            if layer != .fn, draft.type == .key, studio.hidutilTarget != nil, studio.resolver(layout).resolve(key).effectiveHIDUsage != nil,
               draft.target == nil || destination?.hidUsage != nil {
                result.append(.hidutil)
            }
        }
        if studio.resolver(layout).resolve(key, layer: firmwareLayer).input != nil,
           draft.type != .key || draft.target == nil || draft.target == Self.forwardDeleteTarget || destination?.macKeyCode != nil {
            result.append(.mac)
        }
        return result
    }

    private func quickBindings(_ key: KeyDescriptor, layout: KeyboardLayout) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
            ForEach(QuickBinding.allCases, id: \.self) { preset in
                let binding = quickDraft(preset, layout: layout)
                InspectorActionTile(title: preset.rawValue, icon: preset.icon) {
                    draft = binding
                    selection = .key(key.id)
                    if preset == .openApp {
                        quickLaunchKey = key.id
                        pickingLaunchTarget = true
                        pickingApp = true
                    } else {
                        applySingleBinding(key, layout: layout, quick: true)
                    }
                }
                .disabled((preset == .escape && binding.target == nil) ||
                          availableTiers(key, layout: layout, draft: binding).isEmpty)
            }
        }
        .accessibilityLabel("快捷绑定")
    }

    private func quickDraft(_ preset: QuickBinding, layout: KeyboardLayout) -> Draft {
        var binding = Draft()
        switch preset {
        case .escape:
            binding.target = layout.keys.first { $0.macKeyCode == MacKeyCode.escape }?.id
        case .playPause:
            binding.type = .media
        case .missionControl:
            binding.type = .media
            binding.mediaAction = .missionControl
        case .openApp:
            binding.type = .openApp
        }
        return binding
    }

    private func applySingleBinding(_ key: KeyDescriptor, layout: KeyboardLayout, quick: Bool = false) {
        let available = availableTiers(key, layout: layout, draft: draft)
        let effective = available.contains(tier) ? tier : available.first
        let input = studio.resolver(layout).resolve(key, layer: firmwareLayer).input
        let rule = input.flatMap { candidate(input: $0, layout: layout) }
        guard canApply(tier: effective, layout: layout, rule: rule) else { return }
        if quick, effective == .mac || effective == .hidutil {
            let merged = studio.resolver(layout).mergedInputs(for: key, layer: firmwareLayer, systemOnly: effective == .hidutil)
            if !merged.isEmpty {
                studio.message = "也会影响物理键 " + merged.map(\.label).joined(separator: "、") + "，请核对后应用绑定"
                return
            }
        }
        apply(key, tier: effective, layout: layout, rule: rule)
    }

    @ViewBuilder private func actionFields(_ layout: KeyboardLayout, currentTier: Tier?) -> some View {
        FormRow("目标动作") {
            Picker("目标动作", selection: $draft.type) {
                ForEach(Destination.allCases.filter { inspector != .key || layer != .fn || $0 != .disabled }, id: \.self) {
                    Text($0.rawValue)
                }
            }
        }
        switch draft.type {
        case .key:
            FormRow("目标按键") {
                Picker("目标按键", selection: $draft.target) {
                    Text("选择按键").tag(nil as String?)
                    ForEach(layout.keys.filter { $0.macKeyCode != nil || $0.fwCode != nil || $0.hidUsage != nil }, id: \.id) { key in
                        Text(key.macLegend ?? key.label).tag(Optional(key.id))
                    }
                    if !layout.keys.contains(where: { $0.macKeyCode == MacKeyCode.forwardDelete }) {
                        Text("Forward Delete").tag(Optional(Self.forwardDeleteTarget))
                    }
                }
            }
            if currentTier == .mac { FormRow("输出修饰") { ModifierButtonGroup(selection: $draft.output) } }
        case .media:
            FormRow("媒体功能") {
                Picker("媒体与 Mac 功能", selection: $draft.mediaAction) {
                    ForEach(MediaKey.allCases, id: \.self) { item in Text(item.title).tag(MacAction.media(item)) }
                    Text("调度中心").tag(MacAction.missionControl)
                    Text("聚焦搜索").tag(MacAction.spotlight)
                }
            }
        case .openApp:
            FormRow("启动 App") {
                Button(draft.launchApp?.name ?? "选择要启动的 App…", systemImage: "app") {
                    quickLaunchKey = nil
                    pickingLaunchTarget = true
                    pickingApp = true
                }.lineLimit(1)
            }
        case .shortcut:
            FormRow("快捷指令") { TextField("快捷指令名称", text: $draft.shortcutName) }
        case .disabled: EmptyView()
        }
    }

    @ViewBuilder private var scopeFields: some View {
        FormRow("生效范围") {
            Picker("生效范围", selection: $draft.scoped) {
                Text("全局").tag(false)
                Text("指定 App").tag(true)
            }
        }
        if draft.scoped {
            FormRow("指定 App") {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(draft.apps) { app in
                        HStack {
                            Text(app.name).lineLimit(1).help(app.id)
                            Spacer()
                            Button("移除此 App", systemImage: "minus.circle") { draft.apps.removeAll { $0.id == app.id } }
                                .labelStyle(.iconOnly).buttonStyle(.plain)
                        }
                    }
                    Button("添加本机 App…", systemImage: "plus") { pickingLaunchTarget = false; pickingApp = true }
                }
            }
        }
    }

    private func candidate(input: KeyCombo, layout: KeyboardLayout) -> HostRemapRule? {
        guard !draft.scoped || !draft.apps.isEmpty else { return nil }
        let action: MacAction
        switch draft.type {
        case .key:
            let key = layout.keys.first { $0.id == draft.target }
            let fallback = draft.target == Self.forwardDeleteTarget ? MacKeyCode.forwardDelete : nil
            guard let code = key?.macKeyCode ?? fallback else { return nil }
            action = .key(KeyCombo(keyCode: code, modifiers: draft.output))
        case .media:
            action = draft.mediaAction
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
        return HostRemapRule(id: draft.id, input: input, action: action, appScope: draft.scoped ? draft.apps.map(\.id) : nil,
                             enabled: draft.enabled)
    }

    private func canApply(tier: Tier?, layout: KeyboardLayout, rule: HostRemapRule?) -> Bool {
        let destination = layout.keys.first { $0.id == draft.target }
        switch tier {
        case .mac: return rule != nil
        case .firmware: return draft.type == .disabled || destination?.fwCode != nil
        case .hidutil: return destination?.hidUsage != nil
        case nil: return false
        }
    }

    private func apply(_ key: KeyDescriptor, tier: Tier?, layout: KeyboardLayout, rule: HostRemapRule?) {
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
            if let source = studio.resolver(layout).resolve(key).effectiveHIDUsage, let target = destination?.hidUsage {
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
        case .overridesGlobal:
            return "指定应用中优先于全局规则"
        case .overridesMacFunctionRow:
            return "优先于 Mac 功能键排"
        case let .mergedInputs(labels):
            return "该规则会同时影响物理键 " + labels.joined(separator: "、")
        case let .systemShortcutWarning(shortcut):
            return "与系统快捷键 \(shortcut) 重叠"
        }
    }

    private func comboWorkbench(_ layout: KeyboardLayout) -> some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    StudioSectionTitle(title: "组合键规则", icon: "command")
                    Spacer()
                    if layout.knob != nil, studio.capability((any KnobControl).self) != nil {
                        StudioChip(title: knobSummary, icon: "dial.medium") { selectKnob() }
                    }
                    StudioChip(title: "录制新组合键", icon: "plus", selected: studio.recording) {
                        startRecording(new: true)
                    }
                }
                let rules = studio.remapConfig.customRules.filter { !$0.input.modifiers.isEmpty }
                if rules.isEmpty {
                    Text("录制一个组合键，然后选择目标动作。").font(.caption).foregroundStyle(theme.muted)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(rules) { rule in
                                HStack(spacing: 6) {
                                    Button { edit(rule, layout: layout) } label: {
                                        HStack {
                                            Text(comboTitle(rule.input, layout)).foregroundStyle(selectedRule == rule.id ? theme.accent : theme.text)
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
        }
    }

    private func badges(_ flags: MacModifiers, key: String) -> [String] {
        [MacModifiers.command, .shift, .control, .option, .function].filter { flags.contains($0) }
            .map { $0.label.trimmingCharacters(in: .whitespaces) } + [key]
    }

    @ViewBuilder private func comboInspector(_ layout: KeyboardLayout) -> some View {
        let saved = studio.remapConfig.customRules.first { $0.id == selectedRule }
        let candidate = draft.input.flatMap { self.candidate(input: $0, layout: layout) }
        if let input = draft.input, !studio.recording {
            let key = comboTitle(KeyCombo(keyCode: input.keyCode), layout)
            let unchanged = saved != nil && saved == candidate
            hero(badges(input.modifiers, key: key), target: candidate.map { actionTitle($0.action, layout) } ?? "选择动作",
                 context: unchanged ? "" : "待保存", result: unchanged ? saved.map { studio.readiness(for: $0) } : nil, layout: layout)
        }
        InspectorSection("组合键录制器", icon: "record.circle") {
            if studio.recording {
                HStack {
                    KeyBadges(keys: badges(studio.recordingModifiers, key: "…"))
                    Spacer()
                    Text("Esc 取消").font(.caption).foregroundStyle(theme.muted)
                }
            } else {
                InspectorFormGrid {
                    actionFields(layout, currentTier: .mac)
                    scopeFields
                    FormRow("应用方式") { Text("Mac 增强") }
                }
                if let candidate { conflictNotes(candidate) }
                Button(saved == nil ? "保存规则" : "更新规则") {
                    guard let candidate else { return }
                    studio.saveRule(candidate)
                    if studio.remapConfig.customRules.contains(candidate) { edit(candidate, layout: layout) }
                }
                .buttonStyle(.borderedProminent).disabled(candidate == nil)
            }
        } accessory: {
            Button(studio.recording ? "取消录制" : draft.input == nil ? "开始录制" : "重新录制") {
                if studio.recording { cancelRecording() } else { startRecording(new: false) }
            }
            .buttonStyle(.link)
        }
        ForEach(studio.remapConfig.customRules.filter { !$0.input.modifiers.isEmpty }) { rule in
            ruleItem(rule, layout: layout)
        }
    }

    private func scopeRules(_ layout: KeyboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StudioSectionTitle(title: "按应用规则", icon: "app.badge")
            if let app = studio.frontmostBundleID { Text(app).font(.caption.monospaced()).foregroundStyle(theme.muted) }
            let rules = studio.remapConfig.customRules.filter { $0.appScope != nil }
            if rules.isEmpty { Text("选中按键后，将生效范围设为指定 App。").font(.caption).foregroundStyle(theme.muted) }
            ForEach(rules) { rule in ruleItem(rule, layout: layout) }
            if let id = selected, let key = layout.keys.first(where: { $0.id == id }) {
                Button("为 \(key.label) 添加应用规则", systemImage: "plus") {
                    select(key)
                    draft.scoped = true
                    tier = .mac
                }
            }
        }
    }

    private func ruleItem(_ rule: HostRemapRule, layout: KeyboardLayout) -> some View {
        HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                Button(comboTitle(rule.input, layout)) { edit(rule, layout: layout) }.buttonStyle(.plain)
                Text(actionTitle(rule.action, layout)).lineLimit(1).foregroundStyle(theme.muted)
                Text(studio.readiness(for: rule).title).font(.caption2).foregroundStyle(theme.muted)
                if let apps = rule.appScope { Text(apps.joined(separator: ", ")).lineLimit(1).foregroundStyle(theme.muted) }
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
            Button("编辑规则", systemImage: "pencil") { edit(rule, layout: layout) }.labelStyle(.iconOnly)
            Button("删除规则", systemImage: "trash") {
                guard studio.removeRule(rule.id, undoManager: undoManager) else { return }
                if selectedRule == rule.id { selection = .none }
                if draft.id == rule.id { draft = Draft() }
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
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
        selection = .rule(rule.id)
        layer = .mac
        tier = .mac
        inspector = rule.input.modifiers.isEmpty ? .key : .combos
        var edit = Draft(id: rule.id, enabled: rule.enabled, input: rule.input)
        edit.scoped = rule.appScope != nil
        edit.apps = (rule.appScope ?? []).map { id in
            AppChoice(id: id, name: NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?
                .deletingPathExtension().lastPathComponent ?? id)
        }
        switch rule.action {
        case let .key(combo):
            edit.target = layout.keys.first { $0.macKeyCode == combo.keyCode }?.id
                ?? (combo.keyCode == MacKeyCode.forwardDelete ? Self.forwardDeleteTarget : nil)
            edit.output = combo.modifiers
        case .media, .missionControl, .spotlight:
            edit.type = .media
            edit.mediaAction = rule.action
        case let .openApp(id, name):
            edit.type = .openApp
            edit.launchApp = AppChoice(id: id, name: name)
        case let .shortcut(name):
            edit.type = .shortcut
            edit.shortcutName = name
        case .disabled:
            edit.type = .disabled
        }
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
            let sourceLayer = layer == .mac && isDown ? studio.pressedLayer : firmwareLayer
            let match = resolver.resolve(key, layer: sourceLayer, modifiers: isDown ? actualModifiers : [])
            if layer != .base, let action = match.finalAction {
                result[key.id] = .init(label: Self.functionRowLegend(for: action) ?? actionTitle(action, layout), tier: "L2")
            } else if layer != .base, let output = match.systemKey, output != match.firmwareKey {
                result[key.id] = .init(label: output.macLegend ?? output.label, tier: "L1")
            } else if match.firmwareAction != .restoreDefault {
                let title = match.firmwareAction == .disabled ? "禁用" : match.firmwareKey?.label ?? "未知动作"
                result[key.id] = .init(label: title, tier: "L0")
            }
        }
        return result
    }

    private func pressedSummary(_ layout: KeyboardLayout) -> String {
        let resolved = labels(layout)
        let values = layout.keys.filter { studio.pressedKeys.contains($0.id) }.map { key in
            resolved[key.id].map { "\(key.label) → \($0.label)" } ?? (key.macLegend ?? key.label)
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

    private var knobSummary: String {
        if let mode = studio.status.knobMode, options.knobModes.indices.contains(Int(mode)) {
            return "旋钮 · " + options.knobModes[Int(mode)]
        }
        return "三向旋钮"
    }

    private var knobInspector: some View {
        InspectorSection("三向旋钮", icon: "dial.medium") {
            InspectorFormGrid {
                ForEach(options.directions.indices, id: \.self) { direction in
                    let saved = storedKnobAction(UInt8(direction))
                    FormRow(options.directions[direction]) {
                        Text(saved.flatMap { value in
                            options.knobPresets.first { $0.code == value }?.title ?? String(format: "%04X", value)
                        } ?? "设备默认")
                    }
                }
                FormRow("方向") {
                    SegmentedControlRow(options: options.directions.indices.map { UInt8($0) }, selection: $knobPosition) {
                        options.directions[Int($0)]
                    }
                }
                FormRow("旋钮动作") {
                    Picker("旋钮动作", selection: $knobAction) {
                        ForEach(options.knobPresets, id: \.code) { preset in Text(preset.title).tag(Optional(preset.code)) }
                        Text("自定义动作码").tag(nil as UInt16?)
                    }
                }
                if knobAction == nil {
                    FormRow("动作码") { TextField("十六进制动作码", text: $customKnobAction) }
                }
            }
            let action = knobAction ?? Self.parseKnobAction(customKnobAction)
            Button("应用旋钮动作") { if let action { studio.setKnobAction(position: knobPosition, action: action) } }
                .buttonStyle(.borderedProminent).disabled(action == nil)
            Divider()
            InspectorFormGrid {
                FormRow("旋钮模式") {
                    Picker("旋钮模式", selection: $knobMode) {
                        ForEach(options.knobModes.indices, id: \.self) { index in
                            Text(options.knobModes[index]).tag(UInt8(index))
                        }
                    }
                }
            }
            Button("切换模式") { studio.setKnobMode(knobMode) }
        } accessory: {
            Button("返回键位") { selection = .none; inspector = .key }.buttonStyle(.link)
        }
    }

    private func storedKnobAction(_ position: UInt8) -> UInt16? {
        let settings = studio.boardProfileSettings
        guard let low = settings["knobBinding.\(position).low"], let high = settings["knobBinding.\(position).high"] else { return nil }
        return (UInt16(high) << 8) | UInt16(low)
    }

    private func loadKnobAction() {
        let code = storedKnobAction(knobPosition) ?? options.knobPresets[0].code
        knobAction = options.knobPresets.contains { $0.code == code } ? code : nil
        customKnobAction = String(format: "%04X", code)
    }

    private func comboTitle(_ combo: KeyCombo, _ layout: KeyboardLayout) -> String {
        let key = layout.keys.first { $0.macKeyCode == combo.keyCode }
        let fallback = combo.keyCode == MacKeyCode.forwardDelete ? "Forward Delete" : "键 \(combo.keyCode)"
        return combo.modifiers.label + (key?.macLegend ?? key?.label ?? fallback)
    }

    private func actionTitle(_ action: MacAction, _ layout: KeyboardLayout) -> String {
        switch action {
        case let .key(combo): comboTitle(combo, layout)
        case let .media(key): key.title
        case .missionControl: "调度中心"
        case .spotlight: "聚焦搜索"
        case let .openApp(_, name): "打开 \(name)"
        case let .shortcut(name): "快捷指令 · \(name)"
        case .disabled: "禁用"
        }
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
        case .media(.brightnessDown): "☀−"
        case .media(.brightnessUp): "☀+"
        case .missionControl: "⊞"
        case .spotlight: "🔍"
        case .media(.previous): "⏮"
        case .media(.playPause): "⏯"
        case .media(.next): "⏭"
        case .media(.mute): "🔇"
        case .media(.volumeDown): "🔉"
        case .media(.volumeUp): "🔊"
        case .key, .openApp, .shortcut, .disabled: nil
        }
    }

}
