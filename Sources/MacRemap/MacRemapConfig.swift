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

public enum SystemPresetAction: String, Sendable, Codable, CaseIterable, Hashable {
    public enum Category: String, CaseIterable, Sendable {
        case spacesAndWindows, systemAndCapture, editingAndBrowser
    }

    case appExpose, spaceLeft, spaceRight, switchApp, switchAppWindow, minimizeWindow, hideApp
    case lockScreen, screenshotArea, screenshotFull, screenshotTool, emojiPicker, switchInputSource
    case closeTab, newTab, reopenTab, browserBack, browserForward, copy, paste, undo, redo

    public var category: Category {
        switch self {
        case .appExpose, .spaceLeft, .spaceRight, .switchApp, .switchAppWindow, .minimizeWindow, .hideApp:
            .spacesAndWindows
        case .lockScreen, .screenshotArea, .screenshotFull, .screenshotTool, .emojiPicker, .switchInputSource:
            .systemAndCapture
        case .closeTab, .newTab, .reopenTab, .browserBack, .browserForward, .copy, .paste, .undo, .redo:
            .editingAndBrowser
        }
    }

    public var title: String { definition.title }
    public var symbol: String { definition.symbol }
    public var shortcutHint: String { definition.modifiers.label + definition.key }
    public var combo: KeyCombo { KeyCombo(keyCode: UInt16(definition.code), modifiers: definition.modifiers) }

    private var definition: (title: String, symbol: String, key: String, code: Int, modifiers: MacModifiers) {
        switch self {
        case .appExpose: ("应用窗口", "rectangle.on.rectangle", "↓", kVK_DownArrow, .control)
        case .spaceLeft: ("左侧桌面", "arrow.left.to.line.compact", "←", kVK_LeftArrow, .control)
        case .spaceRight: ("右侧桌面", "arrow.right.to.line.compact", "→", kVK_RightArrow, .control)
        case .switchApp: ("切换应用", "square.2.layers.3d", "Tab", kVK_Tab, .command)
        case .switchAppWindow: ("同应用切窗", "macwindow.on.rectangle", "`", kVK_ANSI_Grave, .command)
        case .minimizeWindow: ("最小化窗口", "minus.rectangle", "M", kVK_ANSI_M, .command)
        case .hideApp: ("隐藏当前 App", "eye.slash", "H", kVK_ANSI_H, .command)
        case .lockScreen: ("锁定屏幕", "lock.fill", "Q", kVK_ANSI_Q, [.control, .command])
        case .screenshotArea: ("区域截屏", "viewfinder", "4", kVK_ANSI_4, [.shift, .command])
        case .screenshotFull: ("全屏截屏", "camera.viewfinder", "3", kVK_ANSI_3, [.shift, .command])
        case .screenshotTool: ("截屏与录屏", "record.circle", "5", kVK_ANSI_5, [.shift, .command])
        case .emojiPicker: ("表情与符号", "face.smiling", "Space", kVK_Space, [.control, .command])
        case .switchInputSource: ("切换输入法", "globe", "Space", kVK_Space, .control)
        case .closeTab: ("关闭标签页", "xmark.square", "W", kVK_ANSI_W, .command)
        case .newTab: ("新建标签页", "plus.square", "T", kVK_ANSI_T, .command)
        case .reopenTab: ("恢复标签页", "arrow.uturn.backward.square", "T", kVK_ANSI_T, [.shift, .command])
        case .browserBack: ("后退", "chevron.backward", "[", kVK_ANSI_LeftBracket, .command)
        case .browserForward: ("前进", "chevron.forward", "]", kVK_ANSI_RightBracket, .command)
        case .copy: ("复制", "doc.on.doc", "C", kVK_ANSI_C, .command)
        case .paste: ("粘贴", "doc.on.clipboard", "V", kVK_ANSI_V, .command)
        case .undo: ("撤销", "arrow.uturn.backward", "Z", kVK_ANSI_Z, .command)
        case .redo: ("重做", "arrow.uturn.forward", "Z", kVK_ANSI_Z, [.shift, .command])
        }
    }
}

public enum KeyboardControlAction: String, Sendable, Codable, CaseIterable, Hashable {
    case backlightToggle, backlightBrightnessUp, backlightBrightnessDown
    case nextLightingEffect, previousLightingEffect, stopMacLighting
    case cycleOledDisplay, toggleOledSpectrum, nextProfile, previousProfile

    public var title: String { definition.title }
    public var shortLabel: String { definition.label }
    public var symbol: String { definition.symbol }

    private var definition: (title: String, label: String, symbol: String) {
        switch self {
        case .backlightToggle: ("键盘背光开 / 关", "背光", "lightbulb.slash")
        case .backlightBrightnessUp: ("键盘背光调亮", "背光 +", "light.max")
        case .backlightBrightnessDown: ("键盘背光调暗", "背光 −", "light.min")
        case .nextLightingEffect: ("下一个板载灯效", "灯效 +", "sparkles")
        case .previousLightingEffect: ("上一个板载灯效", "灯效 −", "wand.and.stars")
        case .stopMacLighting: ("恢复板载灯效", "停动效", "stop.circle")
        case .cycleOledDisplay: ("切换屏幕画面", "切屏", "tv")
        case .toggleOledSpectrum: ("开关实时频谱", "频谱", "waveform")
        case .nextProfile: ("下一个配置 (P+)", "P+", "rectangle.stack")
        case .previousProfile: ("上一个配置 (P−)", "P−", "rectangle.stack.badge.minus")
        }
    }
}

public enum MacAction: Sendable, Codable, Equatable, Hashable {
    case key(KeyCombo)
    case media(MediaKey)
    case system(SystemPresetAction)
    case keyboard(KeyboardControlAction)
    case missionControl
    case spotlight
    case openApp(bundleID: String, name: String)
    case shortcut(name: String)
    case disabled

    public var needsPostAccess: Bool {
        switch self {
        case .disabled, .openApp, .shortcut, .keyboard: false
        case .key, .media, .missionControl, .spotlight, .system: true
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
