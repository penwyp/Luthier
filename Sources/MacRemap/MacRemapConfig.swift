import Carbon
import Foundation
import KeyboardKit

public struct MacModifiers: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let control = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let command = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)
    public static let function = Self(rawValue: 1 << 4)
    public static let standard: Self = [.control, .option, .command, .shift]

    public var label: String {
        [(Self.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"), (.function, "Fn ")]
            .compactMap { contains($0.0) ? $0.1 : nil }.joined()
    }
}

public struct KeyCombo: Sendable, Codable, Hashable {
    public var keyCode: UInt16
    public var modifiers: MacModifiers

    public init(keyCode: UInt16, modifiers: MacModifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public enum MediaKey: UInt16, Sendable, Codable, CaseIterable {
    case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3
    case mute = 7, playPause = 16, next = 17, previous = 18

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(UInt16.self)
        // Older configs stored NX_KEYTYPE_FAST / REWIND for track navigation.
        switch value {
        case 19: self = .next
        case 20: self = .previous
        default:
            guard let key = Self(rawValue: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown media key \(value)")
            }
            self = key
        }
    }

    public var title: String {
        switch self {
        case .volumeUp: "增大音量"
        case .volumeDown: "减小音量"
        case .brightnessUp: "调高亮度"
        case .brightnessDown: "调低亮度"
        case .mute: "静音"
        case .playPause: "播放 / 暂停"
        case .next: "下一首"
        case .previous: "上一首"
        }
    }
}

public enum MacKeyCode {
    public static let forwardDelete = UInt16(kVK_ForwardDelete)
    public static let backspace = UInt16(kVK_Delete)
    public static let escape = UInt16(kVK_Escape)

    public static func hasImplicitFunctionFlag(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help,
             kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow: true
        default: false
        }
    }

    public static func modifier(forHIDUsage usage: UInt16?) -> MacModifiers {
        switch usage {
        case 224, 228: .control
        case 225, 229: .shift
        case 226, 230: .option
        case 227, 231: .command
        default: []
        }
    }
}

public enum MacAction: Sendable, Codable, Equatable, Hashable {
    case key(KeyCombo)
    case media(MediaKey)
    case missionControl
    case spotlight
    case openApp(bundleID: String, name: String)
    case shortcut(name: String)
    case disabled

    public var needsPostAccess: Bool {
        switch self {
        case .disabled, .openApp, .shortcut: false
        case .key, .media, .missionControl, .spotlight: true
        }
    }
}

public struct HostRemapRule: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var input: KeyCombo
    public var action: MacAction
    public var appScope: [String]?
    public var enabled: Bool = true

    public init(id: UUID = UUID(), input: KeyCombo, action: MacAction, appScope: [String]? = nil, enabled: Bool = true) {
        self.id = id
        self.input = input
        self.action = action
        self.appScope = appScope
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey { case id, input, action, appScope, enabled }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        input = try values.decode(KeyCombo.self, forKey: .input)
        action = try values.decode(MacAction.self, forKey: .action)
        appScope = try values.decodeIfPresent([String].self, forKey: .appScope)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

public struct MacRemapConfig: Codable, Sendable, Equatable {
    public var macFunctionRowEnabled = false
    // Kept for round trips with older config files. The hardware Fn report drives the current layer.
    public var fnToggleModifier: MacModifiers = .control
    public var customRules: [HostRemapRule] = []
    public var l2Enabled = false
    public var hidutilRules: [DeviceHidutilRules] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case macFunctionRowEnabled, fnToggleModifier, customRules, l2Enabled, hidutilRules
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        macFunctionRowEnabled = try values.decodeIfPresent(Bool.self, forKey: .macFunctionRowEnabled) ?? false
        fnToggleModifier = try values.decodeIfPresent(MacModifiers.self, forKey: .fnToggleModifier) ?? .control
        customRules = try values.decodeIfPresent([HostRemapRule].self, forKey: .customRules) ?? []
        l2Enabled = try values.decodeIfPresent(Bool.self, forKey: .l2Enabled) ?? false
        hidutilRules = try values.decodeIfPresent([DeviceHidutilRules].self, forKey: .hidutilRules) ?? []
    }
}

public struct MacRemapStore: Sendable {
    public let url: URL

    public init(url: URL = TemplateRegistry.applicationSupport.appendingPathComponent("mac-remap.json")) {
        self.url = url
    }

    public func load() throws -> MacRemapConfig {
        do { return try JSONDecoder().decode(MacRemapConfig.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return MacRemapConfig() }
    }

    public func save(_ config: MacRemapConfig) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: url, options: .atomic)
    }
}

public enum RemapDecision: Sendable, Equatable {
    case passThrough
    case perform(MacAction)
}

public struct RuleEvaluator: Sendable {
    public var config: MacRemapConfig

    public init(config: MacRemapConfig) { self.config = config }

    public func evaluate(keyCode: UInt16, flags: MacModifiers, hwFnHeld: Bool,
                         frontmostBundleID: String?) -> RemapDecision {
        let modifiers = flags.union(hwFnHeld ? .function : [])
        return evaluate(KeyCombo(keyCode: keyCode, modifiers: modifiers), frontmostBundleID: frontmostBundleID)
    }

    func evaluate(_ input: KeyCombo, frontmostBundleID: String?) -> RemapDecision {
        if let rule = matchingRule(input, frontmostBundleID: frontmostBundleID) {
            return .perform(rule.action)
        }
        guard config.macFunctionRowEnabled,
              input.modifiers.intersection([.standard, .function]).isEmpty,
              let action = Self.functionRow[input.keyCode] else { return .passThrough }
        return .perform(action)
    }

    public func matchingRule(_ input: KeyCombo, frontmostBundleID: String?) -> HostRemapRule? {
        let rules = config.customRules.lazy.filter { $0.enabled && $0.input == input }
        if let id = frontmostBundleID, let scoped = rules.first(where: { $0.appScope?.contains(id) == true }) {
            return scoped
        }
        return rules.first { $0.appScope == nil }
    }

    public static let functionRow: [UInt16: MacAction] = [
        UInt16(kVK_F1): .media(.brightnessDown), UInt16(kVK_F2): .media(.brightnessUp),
        UInt16(kVK_F3): .missionControl, UInt16(kVK_F4): .spotlight,
        UInt16(kVK_F7): .media(.previous), UInt16(kVK_F8): .media(.playPause), UInt16(kVK_F9): .media(.next),
        UInt16(kVK_F10): .media(.mute), UInt16(kVK_F11): .media(.volumeDown), UInt16(kVK_F12): .media(.volumeUp),
    ]
}
