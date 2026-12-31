public struct DeviceIdentity: Codable, Sendable, Equatable {
    public let link: DeviceLink
    public let vid: UInt16
    public let pid: UInt16
    public let serial: String?
    public let transportSerial: String?
    public let transportProductID: UInt16?
    public let locationID: UInt32?
    public let isBuiltIn: Bool
    public let receiverTopology: ReceiverTopology?

    public init(link: DeviceLink, vid: UInt16, pid: UInt16, serial: String?, transportSerial: String? = nil,
                transportProductID: UInt16? = nil, locationID: UInt32? = nil, isBuiltIn: Bool = false,
                receiverTopology: ReceiverTopology? = nil) {
        self.link = link
        self.vid = vid
        self.pid = pid
        self.serial = serial
        self.transportSerial = transportSerial
        self.transportProductID = transportProductID
        self.locationID = locationID
        self.isBuiltIn = isBuiltIn
        self.receiverTopology = receiverTopology
    }
}

public struct BatteryInfo: Codable, Sendable, Equatable {
    public var percent: UInt8
    public var idle: UInt8
    public var powerSaving: Bool
    public var charging: Bool
    public var lowBattery: Bool
    public var millivolts: UInt16?
    public var powerSavingCode: UInt8?
    public var lowBatteryThreshold: UInt8?

    public init(percent: UInt8, idle: UInt8 = 0, powerSaving: Bool = false,
                charging: Bool = false, lowBattery: Bool = false, millivolts: UInt16? = nil,
                powerSavingCode: UInt8? = nil, lowBatteryThreshold: UInt8? = nil) {
        self.percent = percent
        self.idle = idle
        self.powerSaving = powerSaving
        self.charging = charging
        self.lowBattery = lowBattery
        self.millivolts = millivolts
        self.powerSavingCode = powerSavingCode
        self.lowBatteryThreshold = lowBatteryThreshold
    }
}

public struct DeviceStatus: Codable, Sendable, Equatable {
    public var firmware: String?
    public var receiverFirmware: String?
    public var oledFirmware: String?
    public var oledController: String?
    public var battery: BatteryInfo?
    public var activeProfile: UInt8?
    public var profileCount: UInt8?
    public var effect: UInt8?
    public var oledPage: UInt8?
    public var oledSlot: UInt8?
    public var knobMode: UInt8?
    public var directLighting: Bool?
    public var linkStatus: UInt8?
    public var layoutCode: UInt8?
    public var pollingCode: UInt8?
    public var unavailable: [String] = []

    public init() {}
}

public struct RGB: Codable, Sendable, Hashable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public enum EffectKind: UInt8, Codable, Sendable, CaseIterable {
    case `static`, breathing, colorCycle, reactive, rainbow, ripple, starryNight, quicksand, current, raindrop
}

public enum EffectSpeed: String, Codable, Sendable, CaseIterable { case slow, normal, fast }
public enum EffectColorMode: String, Codable, Sendable, CaseIterable { case single, dual, random }

public struct EffectDescriptor: Sendable, Equatable {
    public let kind: EffectKind
    public let englishName: String
    public let chineseName: String
    public let hasSpeed: Bool
    public let supportsColorMode: Bool
    public let hasSingleColor: Bool
    public let hasBackground: Bool
    public let directionOptions: [UInt8]
    public let widthOptions: [UInt8]
    public let maxStops: Int
    public let paletteSize: Int
    public var hasGradient: Bool { maxStops > 0 }
    public var hasPalette: Bool { paletteSize > 0 }
    public var hasDirection: Bool { !directionOptions.isEmpty }
    public var hasWidth: Bool { !widthOptions.isEmpty }

    public init(_ kind: EffectKind) {
        self.kind = kind
        (englishName, chineseName) = switch kind {
        case .static: ("Static", "常亮")
        case .breathing: ("Breathing", "呼吸")
        case .colorCycle: ("Color Cycle", "色彩循环")
        case .reactive: ("Reactive", "按键响应")
        case .rainbow: ("Rainbow", "彩虹")
        case .ripple: ("Ripple", "涟漪")
        case .starryNight: ("Starry Night", "星夜")
        case .quicksand: ("Quicksand", "流沙")
        case .current: ("Current", "电流")
        case .raindrop: ("Raindrop", "雨滴")
        }
        hasSpeed = kind != .static
        hasSingleColor = kind == .static
        hasBackground = [.starryNight, .current, .raindrop].contains(kind)
        supportsColorMode = hasBackground || kind == .reactive || kind == .breathing
        directionOptions = kind == .rainbow ? Array(0...8) : kind == .quicksand ? [2, 6] : []
        maxStops = kind == .rainbow || kind == .ripple ? 7 : 0
        widthOptions = maxStops > 0 ? [0, 1, 2] : []
        paletteSize = kind == .quicksand ? 6 : 0
    }

    public func directionTitle(_ value: UInt8) -> String {
        guard directionOptions.contains(value) else { return "—" }
        return ["→", "↘", "↓", "↙", "←", "↖", "↑", "↗", "扩散"][Int(value)]
    }

    public func widthTitle(_ value: UInt8) -> String {
        widthOptions.contains(value) ? ["窄", "中", "宽"][Int(value)] : "—"
    }
}

public extension EffectKind {
    var descriptor: EffectDescriptor { EffectDescriptor(self) }
}

public struct LightingStop: Codable, Sendable, Equatable {
    public var position: UInt8
    public var color: RGB

    public init(position: UInt8, color: RGB) {
        self.position = position
        self.color = color
    }
}

public struct LightingEffect: Codable, Sendable, Equatable {
    public var kind: EffectKind
    public var color: RGB
    public var secondaryColor: RGB
    public var brightness: UInt8
    public var speedLevel: EffectSpeed?
    public var colorMode: EffectColorMode?
    public var resolvedColorMode: EffectColorMode {
        colorMode ?? (randomColor ? .random : dualColor || secondaryColor != RGB(0, 0, 0) ? .dual : .single)
    }
    public var resolvedGradient: [LightingStop] {
        gradient.isEmpty ? [.init(position: 0, color: color), .init(position: 100, color: secondaryColor)] : gradient
    }
    public var resolvedPalette: [RGB] {
        palette.isEmpty ? [color, secondaryColor, color, secondaryColor, color, secondaryColor] : palette
    }
    public var speed: UInt8
    public var direction: UInt8
    public var randomColor: Bool
    public var dualColor: Bool
    public var background: RGB
    public var gradient: [LightingStop]
    public var gradientWidth: UInt8
    public var palette: [RGB]

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(EffectKind.self, forKey: .kind)
        color = try values.decode(RGB.self, forKey: .color)
        secondaryColor = try values.decode(RGB.self, forKey: .secondaryColor)
        speed = try values.decode(UInt8.self, forKey: .speed)
        brightness = try values.decode(UInt8.self, forKey: .brightness)
        direction = try values.decode(UInt8.self, forKey: .direction)
        randomColor = try values.decode(Bool.self, forKey: .randomColor)
        dualColor = try values.decode(Bool.self, forKey: .dualColor)
        background = try values.decode(RGB.self, forKey: .background)
        gradient = try values.decode([LightingStop].self, forKey: .gradient)
        gradientWidth = try values.decode(UInt8.self, forKey: .gradientWidth)
        palette = try values.decode([RGB].self, forKey: .palette)
        speedLevel = try values.decodeIfPresent(EffectSpeed.self, forKey: .speedLevel)
        colorMode = try values.decodeIfPresent(EffectColorMode.self, forKey: .colorMode)
        if speedLevel == nil, colorMode == nil, kind == .quicksand, direction == 0 {
            direction = 2
        }
    }

    public init(kind: EffectKind, color: RGB = RGB(255, 255, 255), secondaryColor: RGB = RGB(0, 0, 0),
                brightness: UInt8 = 80, speed: UInt8 = 20, direction: UInt8? = nil, randomColor: Bool = false,
                dualColor: Bool = false, background: RGB = RGB(0, 0, 0), gradient: [LightingStop] = [],
                gradientWidth: UInt8 = 1, palette: [RGB] = [], speedLevel: EffectSpeed? = nil,
                colorMode: EffectColorMode? = nil) {
        self.kind = kind
        self.color = color
        self.secondaryColor = secondaryColor
        self.brightness = brightness
        self.speed = speed
        self.speedLevel = speedLevel
        self.colorMode = colorMode
        self.direction = direction ?? kind.descriptor.directionOptions.first ?? 0
        self.randomColor = randomColor
        self.dualColor = dualColor
        self.background = background
        self.gradient = gradient
        self.gradientWidth = gradientWidth
        self.palette = palette
    }
}

public struct FirmwareMapping: Codable, Sendable, Equatable {
    public let keyID: String
    public let layer: KeyLayer
    public let action: FirmwareAction

    public init(keyID: String, layer: KeyLayer, action: FirmwareAction) {
        self.keyID = keyID
        self.layer = layer
        self.action = action
    }

    public init(keyID: String, layer: KeyLayer, action: UInt16) {
        self.init(keyID: keyID, layer: layer, action: action == 0
                  ? (layer == .fn ? .restoreDefault : .disabled) : .key(action))
    }

    private enum CodingKeys: String, CodingKey { case keyID, layer, action }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let key = try values.decode(String.self, forKey: .keyID)
        let layer = try values.decode(KeyLayer.self, forKey: .layer)
        if let legacy = try? values.decode(UInt16.self, forKey: .action) {
            self.init(keyID: key, layer: layer, action: legacy)
        } else {
            self.init(keyID: key, layer: layer, action: try values.decode(FirmwareAction.self, forKey: .action))
        }
    }
}

public enum KeyboardEvent: Codable, Sendable, Equatable, CustomStringConvertible {
    case oledDoubleTap
    case oledSwipe(Int)
    case oledPage(UInt8)
    case keys(layer: KeyLayer, pressed: [String])
    case knob(UInt8)
    case battery(percent: UInt8?, charging: Bool?, link: UInt8?)
    case powerSaving(UInt8)
    case profile(profile: UInt8, effect: UInt8?)
    case lightingChanged

    public var description: String {
        switch self {
        case .oledDoubleTap: "OLED double-tap"
        case let .oledSwipe(step): "OLED swipe \(step)"
        case let .oledPage(page): "OLED page \(page)"
        case let .keys(layer, pressed): "Keys \(layer.rawValue) [\(pressed.joined(separator: ", "))]"
        case let .knob(action): "Knob \(action)"
        case let .battery(percent, charging, link):
            [percent.map { "Battery \($0)%" }, charging.map { "Charging \($0)" }, link.map { "Link \($0)" }]
                .compactMap { $0 }.joined(separator: " ")
        case let .powerSaving(mode): "Power saving \(mode)"
        case let .profile(profile, effect):
            "Profile \(profile)" + (effect.map { " effect=\($0)" } ?? "")
        case .lightingChanged: "Lighting changed"
        }
    }
}

public enum DeviceError: Error, Equatable {
    case unsupported(String)
    case invalidArgument(String)
    case busy
    case leaseEnded
    case missingSerial
}

public protocol KeyboardDevice: Sendable {
    var template: KeyboardTemplate { get }
    var identity: DeviceIdentity { get }
    func readStatus() async throws -> DeviceStatus
    func readBasicStatus() async throws -> DeviceStatus
    func capability<C>(_ type: C.Type) -> C?
}

public extension KeyboardDevice {
    func readBasicStatus() async throws -> DeviceStatus { try await readStatus() }
}

public struct DeviceSettingOptions: Sendable {
    public let idle: [(code: UInt8, title: String)] = [
        (0, "1 分钟"), (1, "2 分钟"), (2, "3 分钟"), (3, "5 分钟"), (4, "10 分钟"), (.max, "永不")
    ]
    public let power: [(code: UInt8, title: String)] = [(0, "关闭"), (1, "关闭背光"), (2, "降低背光")]
    public let thresholds: [UInt8] = [0, 10, 20, 30, 40, 50]
    public init() {}
}

extension KeyboardTemplate {
    package func settingDescriptors(for link: DeviceLink, options: DeviceSettingOptions = .init()) -> [DeviceSettingDescriptor] {
        if let dynamicSettings { return dynamicSettings }
        var descriptors: [DeviceSettingDescriptor] = []
        let rates = capabilities.pollingRates?.filter { $0.supports(link) } ?? []
        if let first = rates.first {
            let options = rates.map { rate in
                OptionItem(code: rate.code, label: "\(rate.hz) Hz" + (rate.requiresAccessory == true ? "（需加速配件）" : ""))
            }
            descriptors.append(.init(id: "pollingCode", group: "性能", title: "回报率",
                                     control: .picker(options), defaultValue: .uint8(first.code)))
        }
        if capabilities.deviceSettings == true {
            descriptors += [
                .init(id: "idleSleep", group: "电源", title: "自动休眠",
                      control: .picker(options.idle.map { .init(code: $0.code, label: $0.title) }),
                      defaultValue: .uint8(0)),
                .init(id: "powerSaving", group: "电源", title: "节电模式",
                      control: .segmented(options.power.map { .init(code: $0.code, label: $0.title) }),
                      defaultValue: .uint8(0)),
                .init(id: "lowBatteryThreshold", group: "电源", title: "低电量阈值",
                      control: .picker(options.thresholds.map { .init(code: $0, label: $0 == 0 ? "关闭" : "\($0)%") }),
                      defaultValue: .uint8(0)),
            ]
        }
        return descriptors
    }
}

extension DeviceStatus {
    package var legacySettings: [String: SettingValue] {
        var values: [String: SettingValue] = [:]
        values["pollingCode"] = self.pollingCode.map(SettingValue.uint8)
        if let battery = self.battery {
            values["idleSleep"] = .uint8(battery.idle)
            values["powerSaving"] = .uint8(battery.powerSavingCode ?? (battery.powerSaving ? 1 : 0))
            values["lowBatteryThreshold"] = battery.lowBatteryThreshold.map(SettingValue.uint8)
        }
        return values
    }
}

public extension DeviceSettings {
    var settingOptions: DeviceSettingOptions { .init() }

    var settingDescriptors: [DeviceSettingDescriptor] {
        guard let device = self as? any KeyboardDevice else { return [] }
        return device.template.settingDescriptors(for: device.identity.link, options: settingOptions)
    }

    func readSettings() async throws -> [String: SettingValue] {
        guard let device = self as? any KeyboardDevice else { return [:] }
        let status = try await device.readStatus()
        return status.legacySettings
    }

    func setSetting(_ id: String, value: SettingValue) async throws {
        let code: UInt8?
        switch value {
        case let .uint8(byte): code = byte
        case let .int(integer): code = UInt8(exactly: integer)
        case let .option(option): code = UInt8(option)
        default: code = nil
        }
        guard let code else { throw DeviceError.invalidArgument(id) }
        switch id {
        case "pollingCode": try await setPollingRate(code)
        case "idleSleep": try await setIdleSleep(code)
        case "powerSaving": try await setPowerSaving(code)
        case "lowBatteryThreshold": try await setLowBatteryThreshold(code)
        default: throw DeviceError.unsupported(id)
        }
    }
}

public protocol DeviceSettings: Sendable {
    var settingOptions: DeviceSettingOptions { get }
    var settingDescriptors: [DeviceSettingDescriptor] { get }
    func readSettings() async throws -> [String: SettingValue]
    func setSetting(_ id: String, value: SettingValue) async throws
    func setPollingRate(_ code: UInt8) async throws
    func setIdleSleep(_ code: UInt8) async throws
    func setPowerSaving(_ code: UInt8) async throws
    func setLowBatteryThreshold(_ percent: UInt8) async throws
}

public protocol BatteryReporting: Sendable {
    func readBattery() async throws -> BatteryInfo
}
public extension OnboardEffects {
    var descriptors: [EffectDescriptor] { EffectKind.allCases.map(\.descriptor) }
    var dynamicDescriptors: [DynamicEffectDescriptor] { descriptors.map(\.asDynamic) }
    func readDynamicEffect() async throws -> DynamicEffectValue? { nil }
    func setEffect(_ effect: DynamicEffectValue) async throws {
        guard let legacy = effect.legacyEffect, effect.customValues.isEmpty,
              descriptors.contains(where: { $0.kind == legacy.kind }) else {
            throw DeviceError.unsupported(effect.effectID)
        }
        try await setEffect(legacy)
    }
}

public protocol OnboardEffects: Sendable {
    var descriptors: [EffectDescriptor] { get }
    var dynamicDescriptors: [DynamicEffectDescriptor] { get }
    func setEffect(_ effect: LightingEffect) async throws
    func setEffect(_ effect: DynamicEffectValue) async throws
    func readDynamicEffect() async throws -> DynamicEffectValue?
}

public struct DirectLightingProfile: Sendable, Equatable {
    public var wiredMaxFPS: Int
    public var wirelessMaxFPS: Int
    public var restoreDelay: Duration

    public init(wiredMaxFPS: Int = 60, wirelessMaxFPS: Int = 15, restoreDelay: Duration = .zero) {
        self.wiredMaxFPS = wiredMaxFPS
        self.wirelessMaxFPS = wirelessMaxFPS
        self.restoreDelay = restoreDelay
    }

    public func maxFPS(for link: DeviceLink) -> Int {
        max(1, link == .wired ? wiredMaxFPS : wirelessMaxFPS)
    }
}

public protocol PerKeyLighting: Sendable {
    var directLightingProfile: DirectLightingProfile { get }
    func acquireDirectLighting() async throws -> DirectLightingLease
}
public extension PerKeyLighting {
    var directLightingProfile: DirectLightingProfile { .init() }
}
public protocol FirmwareKeymap: Sendable {
    func setMapping(_ mapping: FirmwareMapping) async throws
}
public protocol ProfileSwitching: Sendable {
    func selectProfile(_ index: UInt8) async throws
}
public protocol DirectLightingRecovery: Sendable {
    func recoverDirectLighting() async throws
}

public struct OledUploadProgress: Sendable, Equatable {
    public let completedPackets: Int
    public let totalPackets: Int
    public let packetsPerSecond: Double
    public var fraction: Double { totalPackets > 0 ? Double(completedPackets) / Double(totalPackets) : 0 }

    public init(completedPackets: Int, totalPackets: Int, packetsPerSecond: Double) {
        self.completedPackets = completedPackets
        self.totalPackets = totalPackets
        self.packetsPerSecond = packetsPerSecond
    }
}

public protocol OledSlots: Sendable {
    var nativePage: UInt8 { get }
    func upload(_ animation: OledAnimation, to slot: String,
                onProgress: (@Sendable (OledUploadProgress) -> Void)?) async throws
    func showSlot(_ slot: String) async throws
    func showNativePreset(_ preset: UInt8) async throws
    func setOledPage(_ page: UInt8, enabled: Bool) async throws
    func showOledPage(_ page: UInt8) async throws
}
public extension OledSlots {
    var nativePage: UInt8 { 0 }
    func upload(_ animation: OledAnimation, to slot: String) async throws {
        try await upload(animation, to: slot, onProgress: nil)
    }
}
public extension OledSpectrum {
    var defaultStyle: UInt8 { 1 }
}
public protocol OledSpectrum: Sendable {
    var defaultStyle: UInt8 { get }
    func configureSpectrum(layout: UInt8, style: UInt8) async throws
    func sendSpectrum(_ levels: [UInt8]) async throws
}
public protocol OledOverlays: Sendable {
    func setOledClock(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) async throws
    func setOledBrightness(_ brightness: UInt8) async throws
    func setOledPower(_ enabled: Bool) async throws
    func setVolumeOverlay(_ level: UInt8) async throws
}
public struct KnobOptions: Sendable {
    public init() {}
    public var knobPresets: [(code: UInt16, title: String)] = [
        (0x00BB, "音量加"), (0x00BC, "音量减"), (0x00B8, "静音"), (0x00B7, "播放暂停"),
        (0x00B4, "下一曲"), (0x00B5, "上一曲"), (0x01E8, "滚轮上"), (0x01E9, "滚轮下"),
        (0x01F2, "鼠标中键"), (0x00BD, "OLED 亮度+"), (0x00BE, "OLED 亮度−"),
        (0x00C7, "放大"), (0x00C8, "缩小"), (0x0000, "禁用"),
    ]
    public var knobModes = ["音量", "媒体控制", "背光亮度", "OLED 亮度", "灯效切换", "灯光速度", "预留模式", "自定义模式"]

    public var directions = ["向上", "按下", "向下"]
}

public extension KnobControl {
    var options: KnobOptions { .init() }
    func options(for knobID: String) -> KnobOptions { options }
    func setKnobAction(knobID: String, position: UInt8, action: UInt16) async throws {
        try await setKnobAction(position: position, action: action)
    }
    func setKnobMode(knobID: String, mode: UInt8) async throws {
        try await setKnobMode(mode)
    }
    func setKnobMode(knobID: String, mode: UInt8, enabled: Bool) async throws {
        try await setKnobMode(mode, enabled: enabled)
    }
}

public protocol KnobControl: Sendable {
    var options: KnobOptions { get }
    func options(for knobID: String) -> KnobOptions
    func setKnobAction(knobID: String, position: UInt8, action: UInt16) async throws
    func setKnobMode(knobID: String, mode: UInt8) async throws
    func setKnobMode(knobID: String, mode: UInt8, enabled: Bool) async throws
    func setKnobAction(position: UInt8, action: UInt16) async throws
    func setKnobMode(_ mode: UInt8) async throws
    func setKnobMode(_ mode: UInt8, enabled: Bool) async throws
}
public protocol FlashCommit: Sendable {
    func commitToFlash() async throws
}
public protocol RamDiscard: Sendable {
    func discardRAMChanges() async throws
}
public protocol KeyEventSource: Sendable {
    func events() async -> AsyncStream<KeyboardEvent>
}

/// Serializes use and release. Dropping the last reference also schedules a release.
public actor DirectLightingLease {
    private let sendColors: @Sendable ([String: RGB]) async throws -> Void
    private let restore: @Sendable () async throws -> Void
    private var sending = false
    private var released = false
    private var releaseTask: Task<Void, Error>?

    public init(send: @escaping @Sendable ([String: RGB]) async throws -> Void,
                release: @escaping @Sendable () async throws -> Void) {
        sendColors = send
        restore = release
    }

    public func send(_ colors: [String: RGB]) async throws {
        guard !released, releaseTask == nil else { throw DeviceError.leaseEnded }
        guard !sending else { throw DeviceError.busy }
        sending = true
        defer { sending = false }
        try await sendColors(colors)
    }

    public func release() async throws {
        if released { return }
        if let releaseTask { return try await releaseTask.value }
        // The driver owns the order of its hardware transactions.
        let restore = self.restore
        let task = Task { try await restore() }
        releaseTask = task
        do {
            try await task.value
            released = true
            releaseTask = nil
        } catch {
            releaseTask = nil
            throw error
        }
    }

    deinit {
        if !released, releaseTask == nil {
            let restore = self.restore
            Task { try? await restore() }
        }
    }
}

extension CapabilitySet {
    package func allows<C>(_ type: C.Type, events: Bool) -> Bool {
        switch type {
        case is (any DeviceSettings).Type: deviceSettings == true || pollingRates?.isEmpty == false
        case is (any BatteryReporting).Type: battery
        case is (any OnboardEffects).Type: onboardEffects
        case is (any PerKeyLighting).Type, is (any DirectLightingRecovery).Type: perKeyDirect
        case is (any ProfileSwitching).Type: profileCount > 0
        case is (any FirmwareKeymap).Type, is (any AdvancedKeyControl).Type: firmwareKeymap
        case is (any OledSlots).Type: oledSlots
        case is (any OledSpectrum).Type: oledSpectrum
        case is (any OledOverlays).Type: oledOverlays
        case is (any KnobControl).Type: knob
        case is (any FlashCommit).Type, is (any RamDiscard).Type: saveToFlash
        case is (any KeyEventSource).Type: events
        default: false
        }
    }
}
