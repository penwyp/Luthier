import Foundation

public enum DeviceLink: String, Codable, Sendable {
    case wired, receiver, bluetooth
}

public enum EndpointRole: String, Codable, Sendable {
    case command, events, receiver
}

public struct EndpointDescriptor: Codable, Sendable, Hashable {
    public var role: EndpointRole
    public var usagePage: UInt16
    public var usage: UInt16
    public var reportId: UInt8?
    public var reportSize: Int

    public init(role: EndpointRole, usagePage: UInt16, usage: UInt16, reportId: UInt8?, reportSize: Int) {
        self.role = role
        self.usagePage = usagePage
        self.usage = usage
        self.reportId = reportId
        self.reportSize = reportSize
    }

    public var payloadSize: Int { reportSize > 0 ? reportSize - (reportId == nil ? 0 : 1) : 0 }
}

public struct DeviceMatchRule: Codable, Sendable, Equatable {
    public var link: DeviceLink
    public var vid: UInt16
    public var pid: UInt16
    public var pairedPid: UInt16?
    public var endpoints: [EndpointDescriptor]

    public init(link: DeviceLink, vid: UInt16, pid: UInt16, pairedPid: UInt16? = nil,
                endpoints: [EndpointDescriptor]) {
        self.link = link
        self.vid = vid
        self.pid = pid
        self.pairedPid = pairedPid
        self.endpoints = endpoints
    }
}

public struct RectU: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

public struct KnobDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var rect: RectU?
}

public struct KeyDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var ledId: UInt8?
    public var fwCode: UInt16?
    public var hidUsage: UInt16?
    public var macKeyCode: UInt16?
    public var macLegend: String?
    public var fnReserved: Bool
    public var group: String?

    public var rect: RectU { RectU(x: x, y: y, w: w, h: h) }
}

public struct KeyboardLayout: Codable, Sendable, Equatable {
    public var unit: String
    public var width: Double
    public var height: Double
    public var oledRect: RectU?
    public var knob: KnobDescriptor?
    public var keys: [KeyDescriptor]
}

public struct OledSlotDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var opcode: UInt8
    public var page: UInt8
}

public struct OledPresetDescriptor: Codable, Sendable, Equatable {
    public var id: Int
    public var title: String
    public var subtitle: String?
    public var symbol: String

    public init(id: Int, title: String, subtitle: String? = nil, symbol: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
    }
}

public struct OledSpec: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var maxFrames: Int
    public var minFrameMs: Int
    public var nativePresets: Int
    public var nativePresetInfo: [OledPresetDescriptor]?
    public var slots: [OledSlotDescriptor]

    public func presetDescriptor(at index: Int) -> OledPresetDescriptor {
        nativePresetInfo?.first { $0.id == index }
            ?? OledPresetDescriptor(id: index, title: "内置 #\(index)", symbol: "display")
    }
}

public struct PollingOption: Codable, Sendable, Equatable {
    public var code: UInt8
    public var hz: Int
    public var links: [DeviceLink]?
    public var requiresAccessory: Bool?

    public init(code: UInt8, hz: Int, links: [DeviceLink]? = nil, requiresAccessory: Bool? = nil) {
        self.code = code
        self.hz = hz
        self.links = links
        self.requiresAccessory = requiresAccessory
    }

    public func supports(_ link: DeviceLink) -> Bool { links?.contains(link) ?? true }
}

public struct CapabilitySet: Codable, Sendable, Equatable {
    public var battery: Bool
    public var onboardEffects: Bool
    public var perKeyDirect: Bool
    public var firmwareKeymap: Bool
    public var oledSlots: Bool
    public var oledSpectrum: Bool
    public var oledOverlays: Bool
    public var knob: Bool
    public var saveToFlash: Bool
    public var profileCount: Int
    public var deviceSettings: Bool?
    public var pollingRates: [PollingOption]?

    public var enabledNames: [String] {
        [
            ("battery", battery), ("onboardEffects", onboardEffects), ("perKeyDirect", perKeyDirect),
            ("firmwareKeymap", firmwareKeymap), ("oledSlots", oledSlots), ("oledSpectrum", oledSpectrum),
            ("oledOverlays", oledOverlays), ("knob", knob), ("saveToFlash", saveToFlash),
        ].compactMap { $0.1 ? $0.0 : nil }
    }
}

public struct KeyboardTemplate: Codable, Sendable, Equatable {
    public var schema: Int
    public var id: String
    public var vendor: String
    public var model: String
    public var formFactor: String
    public var driver: String
    public var matches: [DeviceMatchRule]
    public var layout: KeyboardLayout
    public var oled: OledSpec?
    public var capabilities: CapabilitySet
}
