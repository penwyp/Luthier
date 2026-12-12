import Carbon

public enum RuleConflict: Sendable, Equatable {
    case replacesExisting(HostRemapRule)
    case shadowedByScoped(HostRemapRule)
    case overridesGlobal(HostRemapRule)
    case overridesMacFunctionRow(UInt16)
    case systemShortcutWarning(String)
    case advancedTriggerWarning(String)
    case mergedInputs([String])
}

public enum RuleConflictChecker {
    public static func check(candidate: HostRemapRule, existing: [HostRemapRule],
                             macFunctionRowEnabled: Bool) -> [RuleConflict] {
        var conflicts: [RuleConflict] = []
        for rule in existing where rule.id != candidate.id && rule.input == candidate.input {
            switch (candidate.appScope, rule.appScope) {
            case (nil, nil):
                conflicts.append(.replacesExisting(rule))
            case let (candidateApps?, ruleApps?) where !Set(candidateApps).isDisjoint(with: ruleApps):
                conflicts.append(.replacesExisting(rule))
            case (nil, _?) where rule.enabled:
                conflicts.append(.shadowedByScoped(rule))
            case (_?, nil) where rule.enabled:
                conflicts.append(.overridesGlobal(rule))
            default:
                break
            }
        }
        if macFunctionRowEnabled, candidate.input.modifiers.isEmpty,
           RuleEvaluator.functionRow[candidate.input.keyCode] != nil {
            conflicts.append(.overridesMacFunctionRow(candidate.input.keyCode))
        }
        if let shortcut = systemShortcuts[candidate.input] {
            conflicts.append(.systemShortcutWarning(shortcut))
        }
        return conflicts
    }

    private static let systemShortcuts: [KeyCombo: String] = [
        KeyCombo(keyCode: UInt16(kVK_Space), modifiers: .command): "⌘Space",
        KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: .control): "⌃↑",
        KeyCombo(keyCode: UInt16(kVK_Tab), modifiers: .command): "⌘Tab",
        KeyCombo(keyCode: UInt16(kVK_ANSI_Q), modifiers: .command): "⌘Q",
    ]
}
