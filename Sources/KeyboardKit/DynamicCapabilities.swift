public struct OptionItem: Codable, Sendable, Equatable {
    public var value: String
    public var code: Int?
    public var label: String

    public init(value: String, code: Int? = nil, label: String) {
        self.value = value
        self.code = code
        self.label = label
    }

    init(code: UInt8, label: String) {
        self.init(value: String(code), code: Int(code), label: label)
    }
}

public struct NumericSettingSpec: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var unit: String?
    public var min: Double
    public var max: Double
    public var step: Double

    public init(id: String, title: String, unit: String? = nil, min: Double, max: Double, step: Double) {
        self.id = id
        self.title = title
        self.unit = unit
        self.min = min
        self.max = max
        self.step = step
    }
}

public enum EffectParamSpec: Codable, Sendable, Equatable {
    case singleColor, colorMode, background, speed
    case direction([OptionItem])
    case width([OptionItem])
    case gradient(maxStops: Int)
    case palette(size: Int)
    case slider(NumericSettingSpec)
}

public struct DynamicEffectDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var englishName: String
    public var protocolCode: UInt8?
    public var params: [EffectParamSpec]

    public init(id: String, title: String, englishName: String, protocolCode: UInt8? = nil,
                params: [EffectParamSpec] = []) {
        self.id = id
        self.title = title
        self.englishName = englishName
        self.protocolCode = protocolCode
        self.params = params
    }

    public init(from descriptor: EffectDescriptor) {
        var params: [EffectParamSpec] = []
        if descriptor.hasSingleColor { params.append(.singleColor) }
        if descriptor.supportsColorMode { params.append(.colorMode) }
        if descriptor.hasBackground { params.append(.background) }
        if descriptor.hasSpeed { params.append(.speed) }
        if descriptor.hasDirection {
            params.append(.direction(descriptor.directionOptions.map { .init(code: $0, label: descriptor.directionTitle($0)) }))
        }
        if descriptor.hasWidth {
            params.append(.width(descriptor.widthOptions.map { .init(code: $0, label: descriptor.widthTitle($0)) }))
        }
        if descriptor.hasGradient { params.append(.gradient(maxStops: descriptor.maxStops)) }
        if descriptor.hasPalette { params.append(.palette(size: descriptor.paletteSize)) }
        self.init(id: String(describing: descriptor.kind), title: descriptor.chineseName,
                  englishName: descriptor.englishName, protocolCode: descriptor.kind.rawValue, params: params)
    }
}

public extension EffectDescriptor {
    var asDynamic: DynamicEffectDescriptor { DynamicEffectDescriptor(from: self) }
}

public struct DynamicEffectValue: Codable, Sendable, Equatable {
    public var effectID: String
    public var brightness: UInt8
    public var color: RGB
    public var secondaryColor: RGB
    public var background: RGB
    public var colorMode: EffectColorMode?
    public var speedLevel: EffectSpeed?
    public var speed: UInt8
    public var direction: UInt8
    public var gradientWidth: UInt8
    public var gradient: [LightingStop]
    public var palette: [RGB]
    public var customValues: [String: SettingValue]

    public init(effectID: String, brightness: UInt8 = 80, color: RGB = RGB(255, 255, 255),
                secondaryColor: RGB = RGB(0, 0, 0), background: RGB = RGB(0, 0, 0),
                colorMode: EffectColorMode? = nil, speedLevel: EffectSpeed? = nil, speed: UInt8 = 20,
                direction: UInt8 = 0, gradientWidth: UInt8 = 1, gradient: [LightingStop] = [],
                palette: [RGB] = [], customValues: [String: SettingValue] = [:]) {
        self.effectID = effectID
        self.brightness = brightness
        self.color = color
        self.secondaryColor = secondaryColor
        self.background = background
        self.colorMode = colorMode
        self.speedLevel = speedLevel
        self.speed = speed
        self.direction = direction
        self.gradientWidth = gradientWidth
        self.gradient = gradient
        self.palette = palette
        self.customValues = customValues
    }
}

public enum SettingValue: Codable, Sendable, Equatable {
    case uint8(UInt8)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case option(String)
    case keyPair(String, String)

    // Legacy scalar numbers in the byte range are UInt8. Tag Int and Double so
    // small integers and integral floating-point values round-trip unambiguously.
    private enum Tag: String, CodingKey { case int, double, keyPair }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let byte = try? value.decode(UInt8.self) { self = .uint8(byte) }
        else if let flag = try? value.decode(Bool.self) { self = .bool(flag) }
        else if let integer = try? value.decode(Int.self) { self = .int(integer) }
        else if let number = try? value.decode(Double.self) { self = .double(number) }
        else if let option = try? value.decode(String.self) { self = .option(option) }
        else {
            let values = try decoder.container(keyedBy: Tag.self)
            guard values.allKeys.count == 1, let tag = values.allKeys.first else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid setting value")
            }
            switch tag {
            case .int: self = .int(try values.decode(Int.self, forKey: tag))
            case .double: self = .double(try values.decode(Double.self, forKey: tag))
            case .keyPair:
                let pair = try values.decode([String].self, forKey: tag)
                guard pair.count == 2 else {
                    throw DecodingError.dataCorruptedError(in: value, debugDescription: "Expected two key IDs")
                }
                self = .keyPair(pair[0], pair[1])
            }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case let .uint8(byte):
            var value = encoder.singleValueContainer()
            try value.encode(byte)
        case let .bool(flag):
            var value = encoder.singleValueContainer()
            try value.encode(flag)
        case let .option(option):
            var value = encoder.singleValueContainer()
            try value.encode(option)
        case let .int(integer):
            var values = encoder.container(keyedBy: Tag.self)
            try values.encode(integer, forKey: .int)
        case let .double(number):
            var values = encoder.container(keyedBy: Tag.self)
            try values.encode(number, forKey: .double)
        case let .keyPair(first, second):
            var values = encoder.container(keyedBy: Tag.self)
            try values.encode([first, second], forKey: .keyPair)
        }
    }
}

public enum SettingControlKind: Codable, Sendable, Equatable {
    case picker([OptionItem])
    case segmented([OptionItem])
    case toggle
    case slider(NumericSettingSpec)
}

public struct DeviceSettingDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var group: String
    public var title: String
    public var subtitle: String?
    public var control: SettingControlKind
    public var defaultValue: SettingValue
    public var requiresWired: Bool
    public var links: [DeviceLink]?

    public init(id: String, group: String, title: String, subtitle: String? = nil,
                control: SettingControlKind, defaultValue: SettingValue, requiresWired: Bool = false,
                links: [DeviceLink]? = nil) {
        self.id = id
        self.group = group
        self.title = title
        self.subtitle = subtitle
        self.control = control
        self.defaultValue = defaultValue
        self.requiresWired = requiresWired
        self.links = links
    }
}

public extension DynamicEffectValue {
    init(_ effect: LightingEffect) {
        self.init(effectID: String(describing: effect.kind), brightness: effect.brightness, color: effect.color,
                  secondaryColor: effect.secondaryColor, background: effect.background,
                  colorMode: effect.colorMode ?? (effect.randomColor || effect.dualColor ? effect.resolvedColorMode : nil),
                  speedLevel: effect.speedLevel, speed: effect.speed, direction: effect.direction,
                  gradientWidth: effect.gradientWidth, gradient: effect.gradient, palette: effect.palette)
    }

    var legacyEffect: LightingEffect? {
        guard let kind = EffectKind.allCases.first(where: { String(describing: $0) == effectID }) else { return nil }
        return LightingEffect(kind: kind, color: color, secondaryColor: secondaryColor, brightness: brightness,
                              speed: speed, direction: direction, randomColor: colorMode == .random,
                              dualColor: colorMode == .dual, background: background, gradient: gradient,
                              gradientWidth: gradientWidth, palette: palette, speedLevel: speedLevel, colorMode: colorMode)
    }
}

private extension NumericSettingSpec {
    func accepts(_ value: SettingValue) -> Bool {
        let number: Double
        switch value {
        case let .uint8(n): number = Double(n)
        case let .int(n): number = Double(n)
        case let .double(n): number = n
        default: return false
        }
        guard number.isFinite, number >= min, number <= max, step.isFinite, step > 0 else { return false }
        let steps = (number - min) / step
        return abs(steps - steps.rounded()) < 1e-8
    }
}

extension OptionItem {
    package func matches(_ candidate: SettingValue) -> Bool {
        switch candidate {
        case let .option(id): value == id
        case let .uint8(byte): (code ?? Int(value)) == Int(byte)
        case let .int(number): (code ?? Int(value)) == number
        default: false
        }
    }
}

extension DeviceSettingDescriptor {
    package func byteCode(for value: SettingValue) -> UInt8? {
        switch value {
        case let .uint8(code): return code
        case let .int(number): return UInt8(exactly: number)
        case let .double(number): return UInt8(exactly: number)
        case let .bool(enabled): return enabled ? 1 : 0
        case let .option(id):
            switch control {
            case let .picker(options), let .segmented(options):
                if let code = options.first(where: { $0.value == id })?.code { return UInt8(exactly: code) }
            default: break
            }
            return UInt8(id)
        case .keyPair: return nil
        }
    }

    package func validate(_ value: SettingValue, link: DeviceLink) throws {
        guard (!requiresWired || link == .wired), links?.contains(link) != false else {
            throw DeviceError.unsupported("\(title)不支持当前连接方式")
        }
        let valid: Bool
        switch control {
        case .toggle:
            if case .bool = value { valid = true } else { valid = false }
        case let .picker(options), let .segmented(options): valid = options.contains { $0.matches(value) }
        case let .slider(spec): valid = spec.accepts(value)
        }
        guard valid else { throw DeviceError.invalidArgument("\(title)的设置值无效") }
    }
}

extension DynamicEffectDescriptor {
    package func validate(_ effect: DynamicEffectValue) throws {
        guard effect.effectID == id, effect.brightness <= 100 else { throw DeviceError.invalidArgument(id) }
        var custom = effect.customValues
        for parameter in params {
            let valid: Bool
            switch parameter {
            case let .direction(items): valid = items.contains { $0.matches(.uint8(effect.direction)) }
            case let .width(items): valid = items.contains { $0.matches(.uint8(effect.gradientWidth)) }
            case let .gradient(limit):
                valid = effect.gradient.count <= limit && effect.gradient.allSatisfy { $0.position <= 100 }
            case let .palette(size): valid = effect.palette.isEmpty || effect.palette.count == size
            case let .slider(spec): valid = custom.removeValue(forKey: spec.id).map(spec.accepts) ?? true
            default: continue
            }
            guard valid else { throw DeviceError.invalidArgument("\(title)的灯效参数无效") }
        }
        guard custom.isEmpty else { throw DeviceError.invalidArgument("\(title)包含未知灯效参数") }
    }
}
