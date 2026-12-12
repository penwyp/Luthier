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
    let physicalKeyID: String
    let firmwareAction: FirmwareAction
    let firmwareKey: KeyDescriptor?
    let systemKey: KeyDescriptor?
    let input: KeyCombo?
    let matchedRuleID: UUID?
    let finalAction: MacAction?

    var effectiveHIDUsage: UInt16? { firmwareKey?.hidUsage }
    var effectiveMacKeyCode: UInt16? { input?.keyCode }
}

struct MappingResolver: Sendable {
    let layout: KeyboardLayout
    var firmware: [FirmwareMapping] = []
    var system: [HidutilMapping] = []
    var config = MacRemapConfig()
    var running = false
    var postingDenied = false
    var frontmostBundleID: String?

    func resolve(_ key: KeyDescriptor, layer: KeyLayer = .base, modifiers: MacModifiers = []) -> ResolvedMapping {
        var action = firmware.first { $0.keyID == key.id && $0.layer == layer }?.action ?? .restoreDefault
        let output: KeyDescriptor?
        switch action {
        case .restoreDefault: output = key
        case .disabled: output = nil
        case let .key(code):
            if layer == .base && key.fwCode == code {
                action = .restoreDefault
                output = key
            } else { output = layout.keys.first { $0.fwCode == code } }
        }
        var downstream = output
        if let usage = output?.hidUsage, let mapping = system.first(where: { $0.sourceUsage == usage }) {
            downstream = layout.keys.first { $0.hidUsage == mapping.destinationUsage }
        }
        let flags = modifiers.subtracting(MacKeyCode.modifier(forHIDUsage: downstream?.hidUsage))
            .union(layer == .fn ? .function : [])
        let input = downstream?.macKeyCode.map { KeyCombo(keyCode: $0, modifiers: flags) }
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
        return .init(physicalKeyID: key.id, firmwareAction: action, firmwareKey: output, systemKey: downstream,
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
        let layer: KeyLayer = candidate.input.modifiers.contains(.function) ? .fn : .base
        let sources = layout.keys.filter { resolve($0, layer: layer).effectiveMacKeyCode == candidate.input.keyCode }
        if sources.count > 1 { results.append(.mergedInputs(sources.map(\.label))) }
        return results
    }

    func highlights(_ combo: KeyCombo) -> Set<String> {
        let fn = combo.modifiers.contains(.function)
        return Set(layout.keys.filter { key in
            let match = resolve(key, layer: fn ? .fn : .base)
            let modifier = MacKeyCode.modifier(forHIDUsage: match.systemKey?.hidUsage)
            return match.effectiveMacKeyCode == combo.keyCode || (!modifier.isEmpty && combo.modifiers.contains(modifier))
                || (fn && key.fnReserved)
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
