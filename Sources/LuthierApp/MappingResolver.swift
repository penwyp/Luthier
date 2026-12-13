import Foundation
import KeyboardKit
import MacRemap

enum MappingApplyResult: Sendable, Equatable {
    case appliedToKeyboardRAM, savedToKeyboard, appliedToSystem, activeOnMac
    case savedAwaitingPermission, savedButDisabled, shadowed(String), failed(String)
    case simulated

    var title: String {
        switch self {
        case .appliedToKeyboardRAM: "键盘已应用 · ⌘S 持久保存"
        case .savedToKeyboard: "已存在键盘里"
        case .appliedToSystem: "这台 Mac · 系统级已生效"
        case .activeOnMac: "这台 Mac · Luthier 已生效"
        case .savedAwaitingPermission: "规则已保存 · 等待辅助功能授权"
        case .savedButDisabled: "规则已保存 · 未启用"
        case let .shadowed(reason), let .failed(reason): reason
        case .simulated: "仅在演示中生效"
        }
    }
}

struct ResolvedMapping: Equatable, Sendable {
    struct Output: Equatable, Sendable {
        let key: KeyDescriptor?
        let hidUsage: UInt16?
        let systemKey: KeyDescriptor?
        let input: KeyCombo?
        let matchedRuleID: UUID?
        let finalAction: MacAction?
    }

    let physicalKeyID: String
    let firmwareAction: FirmwareAction
    let advancedTrigger: String?
    // The first output drives the preview. Other stages can also be intercepted by L2.
    let outputs: [Output]

    var primaryOutputKey: KeyDescriptor? { outputs.first?.key }
    var hasAdvancedTrigger: Bool { advancedTrigger != nil }
    var firmwareKey: KeyDescriptor? { primaryOutputKey }
    var systemKey: KeyDescriptor? { outputs.first?.systemKey }
    var input: KeyCombo? { outputs.first?.input }
    var matchedRuleID: UUID? { outputs.first?.matchedRuleID }
    var finalAction: MacAction? { outputs.first?.finalAction }
    var effectiveHIDUsage: UInt16? { outputs.first?.hidUsage }
    var effectiveMacKeyCode: UInt16? { input?.keyCode }

    var advancedConflict: String? {
        guard let intercepted = outputs.first(where: { $0.finalAction != nil }) else { return nil }
        return warning(for: intercepted)
    }

    fileprivate func warning(for output: Output) -> String? {
        guard let advancedTrigger, let target = output.systemKey else { return nil }
        return "Mac L2 规则会拦截 \(physicalKeyID) 的高级触发（\(advancedTrigger)）输出 \(target.label)"
    }
}

struct MappingResolver: Sendable {
    static let defaultLayers = [
        FirmwareLayerDescriptor(id: "base", index: 0, name: "基础层"),
        FirmwareLayerDescriptor(id: "fn", index: 1, name: "Fn", isFnSemantic: true),
    ]

    let layout: KeyboardLayout
    var layers = defaultLayers
    var firmware: [FirmwareMapping] = []
    var macros: [MacroDefinition] = []
    var socdPairs: [SOCDPair] = []
    var system: [HidutilMapping] = []
    var config = MacRemapConfig()
    var running = false
    var postingDenied = false
    var frontmostBundleID: String?

    // Some keyboards report Fn combinations only in their physical key bitmap.
    // Leave reassigned firmware/system keys to the normal macOS event path.
    func hardwareFunctionKeys(_ pressed: Set<String>, layer: KeyLayer) -> Set<UInt16> {
        guard layers.contains(where: { $0.index == layer.index && $0.isFnSemantic }) else { return [] }
        return Set(layout.keys.compactMap { key in
            guard pressed.contains(key.id), let usage = key.hidUsage, (58...69).contains(usage),
                  !key.fnReserved, firmwareAction(for: key, layer: layer) == .restoreDefault,
                  !system.contains(where: { $0.sourceUsage == usage }) else { return nil }
            return key.macKeyCode
        })
    }

    private func firmwareAction(for key: KeyDescriptor, layer: KeyLayer) -> FirmwareAction {
        func binding(_ source: KeyLayer) -> FirmwareAction? {
            if let mapping = firmware.first(where: { $0.keyID == key.id && $0.layer == source }) {
                return mapping.action
            }
            if let pair = socdPairs.first(where: { $0.layer == source && ($0.keyA == key.id || $0.keyB == key.id) }) {
                let partner = pair.keyA == key.id ? pair.keyB : pair.keyA
                return .socd(.init(partnerKeyID: partner, resolution: pair.resolution))
            }
            return nil
        }

        // A missing binding retains the legacy default. Only explicit transparency starts a walk.
        var source = layer
        var action = binding(source) ?? .restoreDefault
        while action == .transparent, source.index > 0 {
            guard let parent = layers.lazy.map(\.index).filter({ $0 < source.index }).max() else { break }
            source = .layer(parent)
            action = binding(source) ?? .transparent
        }
        if action == .transparent || (source == .base && key.fwCode.map(FirmwareAction.key) == action) {
            return .restoreDefault
        }
        return action
    }

    func resolve(_ key: KeyDescriptor, layer: KeyLayer = .base, modifiers: MacModifiers = []) -> ResolvedMapping {
        let action = firmwareAction(for: key, layer: layer)
        let fn = layers.first { $0.index == layer.index }?.isFnSemantic == true
        // Keep any Fn bit reported by the caller (e.g. F1 diagnostics). Only a semantic Fn layer adds one.
        let flags = modifiers.union(fn ? .function : [])
        func output(_ key: KeyDescriptor?) -> ResolvedMapping.Output {
            route(key, usage: key?.hidUsage, flags: flags)
        }
        func usages(_ values: [UInt16]) -> [ResolvedMapping.Output] {
            var seen = Set<UInt16>()
            return values.filter { $0 != 0 && seen.insert($0).inserted }.map { usage in
                route(layout.keys.first { $0.hidUsage == usage }, usage: usage, flags: flags)
            }
        }

        let trigger: String?
        let outputs: [ResolvedMapping.Output]
        switch action {
        case .restoreDefault, .transparent: (trigger, outputs) = (nil, [output(key)])
        case .disabled: (trigger, outputs) = (nil, [])
        case let .key(code): (trigger, outputs) = (nil, [output(layout.keys.first { $0.fwCode == code })])
        case let .modTap(tap, hold, _): (trigger, outputs) = ("MT", usages([tap, hold]))
        case let .dks(dks): (trigger, outputs) = ("DKS", usages([dks.down1, dks.down2, dks.up1, dks.up2]))
        case let .toggle(usage): (trigger, outputs) = ("TGL", usages([usage]))
        case .socd: (trigger, outputs) = ("SOCD", [output(key)])
        case .rapidSelect: (trigger, outputs) = ("RS", [output(key)])
        case let .macro(id, name):
            let macro = macros.first { $0.id == id }
            let steps = macro?.steps ?? []
            (trigger, outputs) = ("宏 \(macro?.name ?? name)", usages(steps.filter(\.isDown).map(\.usage)))
        // Layer changes and consumer-page usages do not emit keyboard-page key codes.
        case .layerSwitch: (trigger, outputs) = ("切层", [])
        case .consumer: (trigger, outputs) = ("媒体键", [])
        }
        return .init(physicalKeyID: key.id, firmwareAction: action, advancedTrigger: trigger, outputs: outputs)
    }

    private func route(_ key: KeyDescriptor?, usage: UInt16?, flags: MacModifiers) -> ResolvedMapping.Output {
        var downstream = key
        if let usage, let mapping = system.first(where: { $0.sourceUsage == usage }) {
            downstream = layout.keys.first { $0.hidUsage == mapping.destinationUsage }
        }
        let modifiers = flags.subtracting(MacKeyCode.modifier(forHIDUsage: downstream?.hidUsage))
        let input = downstream?.macKeyCode.map { KeyCombo(keyCode: $0, modifiers: modifiers) }
        var ruleID: UUID?
        var final: MacAction?
        if running, config.l2Enabled, let input {
            let evaluator = RuleEvaluator(config: config)
            if case let .perform(action) = evaluator.evaluate(keyCode: input.keyCode, flags: input.modifiers,
                                                              hwFnHeld: false, frontmostBundleID: frontmostBundleID),
               !postingDenied || !action.needsPostAccess {
                ruleID = evaluator.matchingRule(input, frontmostBundleID: frontmostBundleID)?.id
                final = action
            }
        }
        return .init(key: key, hidUsage: usage, systemKey: downstream,
                     input: input, matchedRuleID: ruleID, finalAction: final)
    }

    func mergedInputs(for key: KeyDescriptor, layer: KeyLayer, systemOnly: Bool = false) -> [KeyDescriptor] {
        let input = resolve(key, layer: layer)
        return layout.keys.filter { other in
            guard other.id != key.id else { return false }
            let candidate = resolve(other, layer: layer)
            if systemOnly { return input.effectiveHIDUsage != nil && candidate.effectiveHIDUsage == input.effectiveHIDUsage }
            return input.input != nil && candidate.input == input.input
        }
    }

    func conflicts(for candidate: HostRemapRule) -> [RuleConflict] {
        var results = RuleConflictChecker.check(candidate: candidate, existing: config.customRules,
                                                 macFunctionRowEnabled: config.macFunctionRowEnabled)
        var sources = Set<String>()
        for layer in matchingLayers(for: candidate.input) {
            for key in layout.keys {
                let match = resolve(key, layer: layer, modifiers: candidate.input.modifiers)
                guard let output = match.outputs.first(where: { $0.input == candidate.input }) else { continue }
                sources.insert(key.id)
                if candidate.enabled, let warning = match.warning(for: output),
                   !results.contains(.advancedTriggerWarning(warning)) {
                    results.append(.advancedTriggerWarning(warning))
                }
            }
        }
        if sources.count > 1 { results.append(.mergedInputs(layout.keys.filter { sources.contains($0.id) }.map(\.label))) }
        return results
    }

    func matchingLayers(for combo: KeyCombo) -> [KeyLayer] {
        let fn = combo.modifiers.contains(.function)
        return layers.filter { $0.isFnSemantic == fn }.map { .layer($0.index) }
    }

    func highlights(_ combo: KeyCombo) -> Set<String> {
        let fn = combo.modifiers.contains(.function)
        let layers = matchingLayers(for: combo)
        return Set(layout.keys.filter { key in
            layers.contains { layer in
                (fn && key.fnReserved) || resolve(key, layer: layer).outputs.contains { output in
                    let modifier = MacKeyCode.modifier(forHIDUsage: output.systemKey?.hidUsage)
                    return output.input?.keyCode == combo.keyCode || (!modifier.isEmpty && combo.modifiers.contains(modifier))
                }
            }
        }.map(\.id))
    }

    static func readiness(for rule: HostRemapRule, config: MacRemapConfig, frontmostBundleID: String?,
                          trusted: Bool, running: Bool, demo: Bool) -> MappingApplyResult {
        guard config.l2Enabled, rule.enabled else { return .savedButDisabled }
        guard demo || trusted else { return .savedAwaitingPermission }
        guard demo || running else { return .failed("规则已保存 · Mac 增强未启动") }
        if let apps = rule.appScope, !apps.contains(frontmostBundleID ?? "") {
            return .shadowed("仅在指定 App 中生效")
        }
        if RuleEvaluator(config: config).matchingRule(rule.input, frontmostBundleID: frontmostBundleID)?.id != rule.id {
            return .shadowed("当前输入由其他规则优先处理")
        }
        return demo ? .simulated : .activeOnMac
    }
}
