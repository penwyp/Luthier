import Foundation

public enum DeviceLink: String, Codable, Sendable {
    case wired, receiver, bluetooth
}

public enum EndpointRole: String, Codable, Sendable {
    case command, events, receiver
}

public enum HIDReportType: String, Codable, Sendable {
    case output, feature, input
}

public enum ReceiverTopology: String, Codable, Sendable {
    case sharedMultiDevice, dedicatedSingleDevice
}

public struct EndpointDescriptor: Codable, Sendable, Hashable {
    public var role: EndpointRole
    public var usagePage: UInt16
    public var usage: UInt16
    public var reportId: UInt8?
    public var reportSize: Int
    public var reportType: HIDReportType
    public var inputReportSize: Int?
    public var featureReportSize: Int?
    public var interfaceNumber: Int?

    public init(role: EndpointRole, usagePage: UInt16, usage: UInt16, reportId: UInt8?, reportSize: Int) {
        self.init(role: role, usagePage: usagePage, usage: usage, reportId: reportId,
                  reportSize: reportSize, reportType: .output)
    }

    public init(role: EndpointRole, usagePage: UInt16, usage: UInt16, reportId: UInt8?, reportSize: Int,
                reportType: HIDReportType = .output, inputReportSize: Int? = nil,
                featureReportSize: Int? = nil, interfaceNumber: Int? = nil) {
        self.role = role
        self.usagePage = usagePage
        self.usage = usage
        self.reportId = reportId
        self.reportSize = reportSize
        self.reportType = reportType
        self.inputReportSize = inputReportSize
        self.featureReportSize = featureReportSize
        self.interfaceNumber = interfaceNumber
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        role = try values.decode(EndpointRole.self, forKey: .role)
        usagePage = try values.decode(UInt16.self, forKey: .usagePage)
        usage = try values.decode(UInt16.self, forKey: .usage)
        reportId = try values.decodeIfPresent(UInt8.self, forKey: .reportId)
        reportSize = try values.decode(Int.self, forKey: .reportSize)
        reportType = try values.decodeIfPresent(HIDReportType.self, forKey: .reportType) ?? .output
        inputReportSize = try values.decodeIfPresent(Int.self, forKey: .inputReportSize)
        featureReportSize = try values.decodeIfPresent(Int.self, forKey: .featureReportSize)
        interfaceNumber = try values.decodeIfPresent(Int.self, forKey: .interfaceNumber)
    }

    public var payloadSize: Int { reportSize > 0 ? reportSize - (reportId == nil ? 0 : 1) : 0 }
}

public struct DeviceMatchRule: Codable, Sendable, Equatable {
    public var link: DeviceLink
    public var vid: UInt16
    public var pid: UInt16
    public var pairedPid: UInt16?
    public var endpoints: [EndpointDescriptor]
    public var receiverTopology: ReceiverTopology?
    public var productNameContains: [String]?
    public var interfaceNumber: Int?
    public var variantId: String?

    public init(link: DeviceLink, vid: UInt16, pid: UInt16, pairedPid: UInt16? = nil, endpoints: [EndpointDescriptor]) {
        self.init(link: link, vid: vid, pid: pid, pairedPid: pairedPid, endpoints: endpoints, receiverTopology: nil)
    }

    public init(link: DeviceLink, vid: UInt16, pid: UInt16, pairedPid: UInt16? = nil,
                endpoints: [EndpointDescriptor], receiverTopology: ReceiverTopology? = nil,
                productNameContains: [String]? = nil, interfaceNumber: Int? = nil, variantId: String? = nil) {
        self.link = link
        self.vid = vid
        self.pid = pid
        self.pairedPid = pairedPid
        self.endpoints = endpoints
        self.receiverTopology = receiverTopology
        self.productNameContains = productNameContains
        self.interfaceNumber = interfaceNumber
        self.variantId = variantId
    }

    public var resolvedReceiverTopology: ReceiverTopology? {
        link == .receiver ? receiverTopology ?? .sharedMultiDevice : nil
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

/// A placed rectangle in layout units. The projected half-extents include all
/// four corners without allocating a polygon per key on every redraw.
struct LayoutFootprint {
    let bounds: RectU
    let center: SIMD2<Double>
    let axis: SIMD2<Double>
    let halfSize: SIMD2<Double>

    init(_ rect: RectU, degrees: Double = 0, rx: Double? = nil, ry: Double? = nil) {
        halfSize = SIMD2(rect.w, rect.h) / 2
        let midpoint = SIMD2(rect.x, rect.y) + halfSize
        guard degrees != 0 else {
            bounds = rect
            center = midpoint
            axis = SIMD2(1, 0)
            return
        }
        let radians = degrees.truncatingRemainder(dividingBy: 360) * .pi / 180
        let c = cos(radians), s = sin(radians)
        axis = SIMD2(c, s)
        let pivot = SIMD2(rx ?? midpoint.x, ry ?? midpoint.y)
        let delta = midpoint - pivot
        center = pivot + SIMD2(delta.x * c - delta.y * s, delta.x * s + delta.y * c)
        let w = abs(rect.w * c) + abs(rect.h * s)
        let h = abs(rect.w * s) + abs(rect.h * c)
        bounds = RectU(x: center.x - w / 2, y: center.y - h / 2, w: w, h: h)
    }

    func overlaps(_ other: Self) -> Bool {
        let a = bounds, b = other.bounds
        guard a.x < b.x + b.w, b.x < a.x + a.w, a.y < b.y + b.h, b.y < a.y + a.h else { return false }
        if axis == SIMD2(1, 0), other.axis == SIMD2(1, 0) { return true }
        // Separating axis test in each rectangle's own frame. Adjacent rotated
        // keys can share an edge even when their axis-aligned bounds overlap.
        return overlapsOnAxes(of: other) && other.overlapsOnAxes(of: self)
    }

    private func overlapsOnAxes(of other: Self) -> Bool {
        let delta = center - other.center
        let c = abs(axis.x * other.axis.x + axis.y * other.axis.y)
        let s = abs(axis.y * other.axis.x - axis.x * other.axis.y)
        let dx = abs(delta.x * other.axis.x + delta.y * other.axis.y)
        let dy = abs(delta.y * other.axis.x - delta.x * other.axis.y)
        return dx + 1e-9 < other.halfSize.x + halfSize.x * c + halfSize.y * s &&
            dy + 1e-9 < other.halfSize.y + halfSize.y * c + halfSize.x * s
    }
}

public enum KnobKind: String, Codable, Sendable {
    case rotary3Way, encoderPress, roller
}

public struct KnobDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var rect: RectU?
    public var name: String?
    public var kind: KnobKind?
    public var directions: [String]?

    public init(id: String, rect: RectU? = nil, name: String? = nil, kind: KnobKind? = nil, directions: [String]? = nil) {
        self.id = id
        self.rect = rect
        self.name = name
        self.kind = kind
        self.directions = directions
    }
}

public struct MatrixCoord: Codable, Sendable, Hashable {
    public var row: UInt8
    public var col: UInt8

    public init(row: UInt8, col: UInt8) {
        self.row = row
        self.col = col
    }
}

public enum KeyShape: String, Codable, Sendable {
    case rect, isoEnter, steppedCaps, spacebar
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
    public var ledIds: [UInt16]?
    public var matrix: MatrixCoord?
    public var rotation: Double?
    public var rx: Double?
    public var ry: Double?
    public var shape: KeyShape?

    public init(id: String, label: String, x: Double, y: Double, w: Double = 1, h: Double = 1,
                ledId: UInt8? = nil, fwCode: UInt16? = nil, hidUsage: UInt16? = nil, macKeyCode: UInt16? = nil,
                macLegend: String? = nil, fnReserved: Bool = false, group: String? = nil,
                ledIds: [UInt16]? = nil, matrix: MatrixCoord? = nil, rotation: Double? = nil,
                rx: Double? = nil, ry: Double? = nil, shape: KeyShape? = nil) {
        self.id = id
        self.label = label
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.ledId = ledId
        self.fwCode = fwCode
        self.hidUsage = hidUsage
        self.macKeyCode = macKeyCode
        self.macLegend = macLegend
        self.fnReserved = fnReserved
        self.group = group
        self.ledIds = ledIds
        self.matrix = matrix
        self.rotation = rotation
        self.rx = rx
        self.ry = ry
        self.shape = shape
    }

    public var resolvedLedIds: [UInt16] { ledIds ?? ledId.map { [UInt16($0)] } ?? [] }

    public var rect: RectU { RectU(x: x, y: y, w: w, h: h) }

    /// Clockwise degrees in the y-down layout, around the key center by default.
    var footprint: LayoutFootprint { .init(rect, degrees: rotation ?? 0, rx: rx, ry: ry) }
}

public struct KeyboardLayout: Codable, Sendable, Equatable {
    public var unit: String
    public var width: Double
    public var height: Double
    public var oledRect: RectU?
    public var knob: KnobDescriptor?
    public var keys: [KeyDescriptor]
    public var knobs: [KnobDescriptor]?

    public init(unit: String = "u", width: Double, height: Double, oledRect: RectU? = nil,
                knob: KnobDescriptor? = nil, keys: [KeyDescriptor], knobs: [KnobDescriptor]? = nil) {
        self.unit = unit
        self.width = width
        self.height = height
        self.oledRect = oledRect
        self.knob = knob
        self.keys = keys
        self.knobs = knobs
    }

    public var resolvedKnobs: [KnobDescriptor] { knobs ?? knob.map { [$0] } ?? [] }

    public var boundingBox: RectU {
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        func include(_ rect: RectU) {
            minX = min(minX, rect.x)
            minY = min(minY, rect.y)
            maxX = max(maxX, rect.x + rect.w)
            maxY = max(maxY, rect.y + rect.h)
        }
        for key in keys { include(key.footprint.bounds) }
        for knob in resolvedKnobs {
            if let rect = knob.rect { include(rect) }
        }
        if let oledRect { include(oledRect) }
        if !minX.isFinite { return RectU(x: 0, y: 0, w: width, h: height) }
        return RectU(x: minX, y: minY, w: maxX - minX, h: maxY - minY)
    }
}

public struct OledSlotDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var opcode: UInt8
    public var page: UInt8
    public var label: String?
    public var protocolMeta: [String: Int]?

    public init(id: String, opcode: UInt8 = 0, page: UInt8 = 0, label: String? = nil,
                protocolMeta: [String: Int]? = nil) {
        self.id = id
        self.opcode = opcode
        self.page = page
        self.label = label
        self.protocolMeta = protocolMeta
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        opcode = try values.decodeIfPresent(UInt8.self, forKey: .opcode) ?? 0
        page = try values.decodeIfPresent(UInt8.self, forKey: .page) ?? 0
        label = try values.decodeIfPresent(String.self, forKey: .label)
        protocolMeta = try values.decodeIfPresent([String: Int].self, forKey: .protocolMeta)
    }
}

public typealias DisplaySlotDescriptor = OledSlotDescriptor

public enum DisplayTimingModel: String, Codable, Sendable, CaseIterable {
    case perFrameFloor, additiveOverhead, clockScale
}

public struct DisplaySlotCalibration: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let referenceFrames: Int
    public let referenceDelayMs: Int
    public let measuredDurationMs: Int
    public let timingModel: DisplayTimingModel

    public init?(referenceFrames: Int, referenceDelayMs: Int, measuredDurationMs: Int,
                 timingModel: DisplayTimingModel = .perFrameFloor) {
        guard (1...600).contains(referenceFrames), (10...65_535).contains(referenceDelayMs),
              (100...600_000).contains(measuredDurationMs) else { return nil }
        self.schemaVersion = Self.currentSchemaVersion
        self.referenceFrames = referenceFrames
        self.referenceDelayMs = referenceDelayMs
        self.measuredDurationMs = measuredDurationMs
        self.timingModel = timingModel
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .schemaVersion) == Self.currentSchemaVersion,
              let calibration = try Self(
                referenceFrames: values.decode(Int.self, forKey: .referenceFrames),
                referenceDelayMs: values.decode(Int.self, forKey: .referenceDelayMs),
                measuredDurationMs: values.decode(Int.self, forKey: .measuredDurationMs),
                timingModel: values.decode(DisplayTimingModel.self, forKey: .timingModel)
              ) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid slot calibration"))
        }
        self = calibration
    }

    public var observedFramePeriodMs: Int { max(1, (measuredDurationMs + referenceFrames / 2) / referenceFrames) }
    public var effectiveMaxFPS: Double { 1000 / Double(observedFramePeriodMs) }
    public var perFrameOverheadMs: Int { max(0, observedFramePeriodMs - referenceDelayMs) }
    public var clockScale: Double { Double(measuredDurationMs) / Double(referenceFrames * referenceDelayMs) }

    // Apply clock scaling once to the full duration, including for mixed frame delays.
    private func periodBeforeScaling(_ delay: Int) -> Double {
        let d = Double(max(0, delay))
        switch timingModel {
        case .perFrameFloor: return max(d, Double(observedFramePeriodMs))
        case .additiveOverhead: return d + Double(perFrameOverheadMs)
        case .clockScale: return d
        }
    }

    private func roundedDuration(_ total: Double) -> Int {
        let ms = timingModel == .clockScale ? total * clockScale : total
        return Int(exactly: ms.rounded()) ?? Int.max
    }

    public func estimatedPlaybackMs(delays: [Int]) -> Int {
        roundedDuration(delays.reduce(0.0) { $0 + periodBeforeScaling($1) })
    }

    public func estimatedPlaybackMs(frameCount: Int, wireDelayMs: Int) -> Int {
        roundedDuration(Double(max(0, frameCount)) * periodBeforeScaling(wireDelayMs))
    }

    public func recommendedCompensation(officialMinFrameMs: Int, wireMinFrameMs: Int)
        -> (targetFPS: Int?, playbackSpeed: Double) {
        let w = max(1, officialMinFrameMs)
        let minimum = max(1, wireMinFrameMs)
        // Size the output against the official frame period, never an already retimed recipe.
        let speed = timingModel == .clockScale ? clockScale : periodBeforeScaling(w) / Double(w)
        var fps = max(1, Int((1000 / Double(w)).rounded()))
        if timingModel == .clockScale, speed > 1, Double(w) / speed >= Double(minimum) {
            fps = max(1, min(1000 / minimum, Int((1000 * speed / Double(w)).rounded())))
        }
        return (fps, min(8, max(0.25, speed)))
    }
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

public enum DisplayKind: String, Codable, Sendable {
    case oled, tft, dotMatrix
}

public enum DisplayPixelFormat: String, Codable, Sendable {
    case rgb565, rgb888, mono1Bit
}

public struct DisplaySpectrumSpec: Codable, Sendable, Equatable {
    public var barCount: Int
    public var styles: [UInt8]
    public var layouts: [UInt8]
    public var defaultStyle: UInt8

    public init(barCount: Int, styles: [UInt8], layouts: [UInt8], defaultStyle: UInt8) {
        self.barCount = barCount
        self.styles = styles
        self.layouts = layouts
        self.defaultStyle = defaultStyle
    }
}

public struct DisplaySpec: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var maxFrames: Int
    public var minFrameMs: Int
    public var nativePresets: Int
    public var nativePresetInfo: [OledPresetDescriptor]?
    public var slots: [OledSlotDescriptor]
    public var kind: DisplayKind
    public var pixelFormat: DisplayPixelFormat
    public var spectrum: DisplaySpectrumSpec?
    public var supportsNativePresets: Bool?

    /// The recommended device rate is independent of the protocol's timing resolution.
    public var officialMaxFPS: Int { max(1, 1000 / max(1, minFrameMs)) }
    public var wireMinFrameMs: Int { kind == .dotMatrix ? minFrameMs : min(minFrameMs, OledEncoder.wireMinDelayMs) }
    public var wireMaxFPS: Int { max(1, 1000 / max(1, wireMinFrameMs)) }

    public init(width: Int, height: Int, maxFrames: Int, minFrameMs: Int, nativePresets: Int = 0,
                nativePresetInfo: [OledPresetDescriptor]? = nil, slots: [DisplaySlotDescriptor] = [],
                kind: DisplayKind = .oled, pixelFormat: DisplayPixelFormat = .rgb565,
                spectrum: DisplaySpectrumSpec? = nil, supportsNativePresets: Bool? = nil) {
        self.width = width
        self.height = height
        self.maxFrames = maxFrames
        self.minFrameMs = minFrameMs
        self.nativePresets = nativePresets
        self.nativePresetInfo = nativePresetInfo
        self.slots = slots
        self.kind = kind
        self.pixelFormat = pixelFormat
        self.spectrum = spectrum
        self.supportsNativePresets = supportsNativePresets
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        width = try values.decode(Int.self, forKey: .width)
        height = try values.decode(Int.self, forKey: .height)
        maxFrames = try values.decode(Int.self, forKey: .maxFrames)
        minFrameMs = try values.decode(Int.self, forKey: .minFrameMs)
        nativePresets = try values.decodeIfPresent(Int.self, forKey: .nativePresets) ?? 0
        nativePresetInfo = try values.decodeIfPresent([OledPresetDescriptor].self, forKey: .nativePresetInfo)
        slots = try values.decodeIfPresent([DisplaySlotDescriptor].self, forKey: .slots) ?? []
        kind = try values.decodeIfPresent(DisplayKind.self, forKey: .kind) ?? .oled
        pixelFormat = try values.decodeIfPresent(DisplayPixelFormat.self, forKey: .pixelFormat) ?? .rgb565
        spectrum = try values.decodeIfPresent(DisplaySpectrumSpec.self, forKey: .spectrum)
        supportsNativePresets = try values.decodeIfPresent(Bool.self, forKey: .supportsNativePresets)
    }

    public func presetDescriptor(at index: Int) -> OledPresetDescriptor {
        nativePresetInfo?.first { $0.id == index }
            ?? OledPresetDescriptor(id: index, title: "内置 #\(index)", symbol: "display")
    }
}

public typealias OledSpec = DisplaySpec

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
    public var firmwareLayers: [FirmwareLayerDescriptor]?
    public var advancedKeys: AdvancedKeyCapability?
    public var dynamicEffects: [DynamicEffectDescriptor]?
    public var dynamicSettings: [DeviceSettingDescriptor]?
}
