public struct FirmwareLayerDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var index: UInt8
    public var name: String
    public var isFnSemantic: Bool

    public init(id: String, index: UInt8, name: String, isFnSemantic: Bool = false) {
        self.id = id
        self.index = index
        self.name = name
        self.isFnSemantic = isFnSemantic
    }
}

/// The first two layers retain their original wire and on-disk names.
public struct KeyLayer: RawRepresentable, Codable, Sendable, Hashable {
    public let index: UInt8
    public static let base = KeyLayer(index: 0)
    public static let fn = KeyLayer(index: 1)
    public static func layer(_ index: UInt8) -> KeyLayer { KeyLayer(index: index) }

    public init(index: UInt8) { self.index = index }

    public var rawValue: String {
        switch index {
        case 0: "base"
        case 1: "fn"
        default: "layer\(index)"
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "base": self = .base
        case "fn": self = .fn
        default:
            guard rawValue.hasPrefix("layer"), rawValue.count == 6,
                  let index = UInt8(rawValue.suffix(1)), (2...7).contains(index) else { return nil }
            self.init(index: index)
        }
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let layer = try KeyLayer(rawValue: value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid firmware layer")
        }
        self = layer
    }

    public func encode(to encoder: any Encoder) throws {
        guard index < 8 else {
            throw EncodingError.invalidValue(index, .init(codingPath: encoder.codingPath,
                                                          debugDescription: "Invalid firmware layer"))
        }
        var value = encoder.singleValueContainer()
        try value.encode(rawValue)
    }
}

public enum LayerSwitchKind: String, Codable, Sendable { case momentary, toggle, to, tapToggle }
public enum AdvancedKeyMode: String, Codable, Sendable, CaseIterable { case modTap, rapidSelect, dks, toggle, socd, macro }

public struct AdvancedKeyCapability: Codable, Sendable, Equatable {
    public var supportedModes: [AdvancedKeyMode]
    public var maxMacros: Int?
    public var maxMacroSteps: Int?
    public var maxSOCDPairs: Int?

    public init(supportedModes: [AdvancedKeyMode], maxMacros: Int? = nil, maxMacroSteps: Int? = nil,
                maxSOCDPairs: Int? = nil) {
        self.supportedModes = supportedModes
        self.maxMacros = maxMacros
        self.maxMacroSteps = maxMacroSteps
        self.maxSOCDPairs = maxSOCDPairs
    }
}

public struct DKSConfig: Codable, Sendable, Equatable {
    public var down1: UInt16
    public var down2: UInt16
    public var up1: UInt16
    public var up2: UInt16

    public init(down1: UInt16, down2: UInt16, up1: UInt16, up2: UInt16) {
        self.down1 = down1
        self.down2 = down2
        self.up1 = up1
        self.up2 = up2
    }
}

public enum SOCDResolution: String, Codable, Sendable {
    case lastInputPriority, neutral, firstInputPriority
}

public struct SOCDConfig: Codable, Sendable, Equatable {
    public var partnerKeyID: String
    public var resolution: SOCDResolution

    public init(partnerKeyID: String, resolution: SOCDResolution) {
        self.partnerKeyID = partnerKeyID
        self.resolution = resolution
    }
}

public struct SOCDPair: Codable, Sendable, Equatable {
    public var id: String
    public var keyA: String
    public var keyB: String
    public var resolution: SOCDResolution
    public var layer: KeyLayer

    public init(id: String, keyA: String, keyB: String, resolution: SOCDResolution, layer: KeyLayer = .base) {
        self.id = id
        self.keyA = keyA
        self.keyB = keyB
        self.resolution = resolution
        self.layer = layer
    }
}

/// SOCD decisions are independent across firmware layers.
public func validateSOCDPairs(_ pairs: [SOCDPair]) -> [String] {
    var used: [KeyLayer: Set<String>] = [:]
    var issues: [String] = []
    for pair in pairs {
        let layer = pair.layer.index
        if pair.keyA == pair.keyB {
            issues.append("第 \(layer) 层的 \(pair.keyA) 不能与自身组成 SOCD 键对")
            continue
        }
        for key in [pair.keyA, pair.keyB] where !used[pair.layer, default: []].insert(key).inserted {
            issues.append("第 \(layer) 层的 \(key) 重复用于多个 SOCD 键对")
        }
    }
    return issues
}

public struct MacroStep: Codable, Sendable, Equatable {
    public var usage: UInt16
    public var isDown: Bool
    public var delayMs: UInt16

    public init(usage: UInt16, isDown: Bool, delayMs: UInt16) {
        self.usage = usage
        self.isDown = isDown
        self.delayMs = delayMs
    }
}

public struct MacroDefinition: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var steps: [MacroStep]

    public init(id: String, name: String, steps: [MacroStep]) {
        self.id = id
        self.name = name
        self.steps = steps
    }
}

public enum FirmwareAction: Codable, Sendable, Equatable {
    case key(UInt16)
    case restoreDefault
    case disabled
    case consumer(UInt16)
    case transparent
    case layerSwitch(LayerSwitchKind, targetLayer: UInt8)
    case modTap(tapUsage: UInt16, holdUsage: UInt16, termMs: UInt16)
    case dks(DKSConfig)
    case toggle(usage: UInt16)
    case socd(SOCDConfig)
    case rapidSelect(partnerKeyID: String)
    case macro(id: String, name: String)
}

public protocol AdvancedKeyControl: Sendable {
    var advancedKeyCapability: AdvancedKeyCapability? { get }
    func setSOCDPairs(_ pairs: [SOCDPair]) async throws
    func setMacros(_ macros: [MacroDefinition]) async throws
}
