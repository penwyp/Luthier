import Foundation
import KeyboardKit
import HIDTransport

public enum RogRead: String, Sendable, CaseIterable {
    case info, battery, link, layout, serial, polling, animationSlot, knobMode
    case oledFirmware, oledController, oledPage, softwareDirect, pairedDevices, receiverSerial

    public var frame: [UInt8] {
        switch self {
        case .info: [0x12, 0]
        case .battery: [0x12, 1]
        case .link: [0x12, 3]
        case .layout: [0x12, 0x12]
        case .serial: [0x12, 0x14, 2]
        case .polling: [0x12, 0x15]
        case .animationSlot: [0x21, 0]
        case .knobMode: [0x22, 1]
        case .oledFirmware: [0x23, 0]
        case .oledController: [0x23, 1]
        case .oledPage: [0x24, 1]
        case .softwareDirect: [0x27, 0]
        case .pairedDevices: [0xa0, 0]
        case .receiverSerial: [0xa1, 0]
        }
    }

    public var role: EndpointRole {
        switch self {
        case .pairedDevices, .receiverSerial: .receiver
        default: .command
        }
    }
}

public enum RogProtocolError: Error, Equatable {
    case unexpectedReply
    case truncatedReply
    case invalidReply
    case retryBatch
}

public struct RogBasicInfo: Sendable, Equatable {
    public let firmware: String?
    public let receiverFirmware: String?
    public let profileCount: UInt8
    public let effect: UInt8
    public let activeProfile: UInt8
}

public struct RogPairedDevice: Sendable, Equatable {
    public let pid: UInt16
    public let controlReportID: UInt8
    public let eventReportID: UInt8
}

public enum RogReply {
    public static func info(_ reply: [UInt8], link: DeviceLink) throws -> RogBasicInfo {
        try require(reply, prefix: RogRead.info.frame, size: link == .receiver ? 15 : 11)
        let remote = link == .receiver
        return RogBasicInfo(firmware: version(reply, at: remote ? 11 : 4),
                            receiverFirmware: remote ? version(reply, at: 4) : nil,
                            profileCount: reply[8], effect: reply[9], activeProfile: reply[10])
    }

    public static func battery(_ reply: [UInt8]) throws -> BatteryInfo {
        try require(reply, prefix: RogRead.battery.frame, size: 13)
        guard reply[5] <= 100 else { throw RogProtocolError.invalidReply }
        let voltage = le16(reply, 11)
        return BatteryInfo(percent: reply[5], idle: reply[6], powerSaving: reply[7] != 0,
                           charging: reply[8] == 1, lowBattery: reply[9] != 0 && reply[5] <= reply[9],
                           millivolts: voltage == 0 ? nil : voltage,
                           powerSavingCode: reply[7], lowBatteryThreshold: reply[9])
    }

    public static func serial(_ reply: [UInt8], receiver: Bool = false) throws -> String? {
        let read: RogRead = receiver ? .receiverSerial : .serial
        try require(reply, prefix: Array(read.frame.prefix(2)), size: 5)
        let bytes = reply.dropFirst(4).prefix { $0 != 0 }
        guard bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else { throw RogProtocolError.invalidReply }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    public static func byte(_ reply: [UInt8], for query: RogRead) throws -> UInt8 {
        try require(reply, prefix: Array(query.frame.prefix(2)), size: 5)
        return reply[4]
    }

    public static func oledVersion(_ reply: [UInt8], controller: Bool = false) throws -> String? {
        try require(reply, prefix: (controller ? RogRead.oledController : RogRead.oledFirmware).frame, size: 8)
        return version(reply, at: 4)
    }

    public static func pairedDevices(_ reply: [UInt8]) throws -> [RogPairedDevice] {
        try require(reply, prefix: RogRead.pairedDevices.frame, size: 3)
        let count = Int(reply[2])
        if count == 0 { return [] }
        // Known firmware uses either an 8-bit count or a 16-bit LE count whose high byte is zero.
        let starts = reply.dropFirst(3).first == 0 ? [4, 3] : [3]
        for start in starts where reply.count >= start + count * 4 {
            let entries = (0..<count).map { index in
                let offset = start + 4 * index
                return RogPairedDevice(pid: le16(reply, offset), controlReportID: reply[offset + 2],
                                       eventReportID: reply[offset + 3])
            }
            if entries.allSatisfy({ $0.pid != 0 && $0.controlReportID != 0 && $0.eventReportID != 0 }) {
                return entries
            }
        }
        throw RogProtocolError.invalidReply
    }

    public static func checkOledBatch(_ reply: [UInt8], opcode: UInt8, remaining: UInt32) throws {
        try require(reply, prefix: [opcode, 2], size: 8)
        if reply[6] == 0xff && reply[7] == 0xaa { throw RogProtocolError.retryBatch }
        guard reply[2..<6].elementsEqual(RogFrame.le32(remaining)) else { throw RogProtocolError.invalidReply }
    }

    private static func require(_ reply: [UInt8], prefix: [UInt8], size: Int) throws {
        if RogResponseClassifier().classify(payload: reply, expectedPrefix: prefix) == .nak { throw TransportError.nak }
        guard reply.starts(with: prefix) else { throw RogProtocolError.unexpectedReply }
        guard reply.count >= size else { throw RogProtocolError.truncatedReply }
    }

    private static func version(_ bytes: [UInt8], at i: Int) -> String? {
        guard bytes[i..<i + 4].contains(where: { $0 != 0 }) else { return nil }
        return String(format: "%x.%02x.%02x", le16(bytes, i + 2), bytes[i + 1], bytes[i])
    }

    private static func le16(_ bytes: [UInt8], _ i: Int) -> UInt16 {
        UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
    }
}

public enum RogFrame {
    public static let flashSave: [UInt8] = [0x50, 0x55]
    public static let oledBatchSize = 20

    private static func speedByte(_ kind: EffectKind, _ level: EffectSpeed) -> UInt8 {
        let bytes: (slow: UInt8, normal: UInt8, fast: UInt8) = switch kind {
        case .static: (255, 255, 255)
        case .breathing: (42, 30, 15)
        case .colorCycle: (62, 31, 18)
        case .reactive: (22, 15, 8)
        case .rainbow: (85, 62, 35)
        case .ripple: (120, 100, 80)
        case .starryNight: (25, 15, 10)
        case .quicksand: (20, 15, 12)
        case .current: (12, 10, 7)
        case .raindrop: (27, 20, 14)
        }
        switch level {
        case .slow: return bytes.slow
        case .normal: return bytes.normal
        case .fast: return bytes.fast
        }
    }

    public static func lighting(_ effect: LightingEffect) throws -> [[UInt8]] {
        let descriptor = effect.kind.descriptor
        guard effect.brightness <= 100, effect.direction <= 8, effect.gradientWidth <= 6,
              !descriptor.hasDirection || descriptor.directionOptions.contains(effect.direction),
              !descriptor.hasWidth || descriptor.widthOptions.contains(effect.gradientWidth),
              effect.gradient.count <= 7, effect.gradient.allSatisfy({ $0.position <= 100 }),
              zip(effect.gradient, effect.gradient.dropFirst()).allSatisfy({ $0.position < $1.position }),
              effect.palette.isEmpty || effect.palette.count == 6 else {
            throw DeviceError.invalidArgument("lighting parameters")
        }
        let id = effect.kind.rawValue
        let main = rgb(effect.color)
        let secondary = rgb(effect.secondaryColor)
        let background = rgb(descriptor.hasBackground ? effect.background : RGB(0, 0, 0))
        let intensity = [effect.speedLevel.map { speedByte(effect.kind, $0) } ?? effect.speed, effect.brightness]
        let random: UInt8 = effect.resolvedColorMode == .random ? 1 : 0
        func headers(_ chunk: UInt8) -> [UInt8] { [0x51, 0x2c, id, chunk] }

        switch effect.kind {
        case .rainbow, .ripple:
            let gradient = effect.resolvedGradient
            var entries = gradient.map { [$0.position] + rgb($0.color) }
            entries += Array(repeating: [0xff, 0, 0, 0], count: 7 - entries.count)
            var first = headers(2)
            first += intensity + [random, effect.kind == .ripple ? 0xff : effect.direction,
                                  effect.gradientWidth, UInt8(gradient.count)]
            first += entries[0...1].flatMap { $0 }
            let middle = headers(1) + entries[2...5].flatMap { $0 }
            let final = headers(0) + entries[6] + background
            return [first, middle, final]
        case .quicksand:
            let palette = effect.resolvedPalette
            let direction = effect.direction
            let first = headers(1) + intensity + [random, direction, 0] + palette.prefix(3).flatMap(rgb)
            return [first, headers(0) + palette.suffix(3).flatMap(rgb) + background]
        case .static:
            return [headers(0) + [0xff, effect.brightness, 0, 0, 2] + main]
        case .breathing, .colorCycle, .reactive, .starryNight, .current, .raindrop:
            let black: [UInt8] = [0, 0, 0]
            let mode: UInt8 = effect.kind == .colorCycle ? 0 : random == 1 ? 1 : effect.resolvedColorMode == .dual ? 0x10 : 0
            let first = effect.kind == .colorCycle || mode == 1 ? black : main
            let second = mode == 0x10 ? secondary : effect.kind == .breathing && mode == 0 ? first : black
            var packet = headers(0) + intensity + [mode, 0xff, 0xff]
            packet += first + second + background
            return [packet]
        }
    }

    public static func pollingRate(_ code: UInt8) -> [UInt8] { [0x51, 0x31, 0, 0, code] }
    public static func idleSleep(_ code: UInt8) -> [UInt8] { [0x51, 0x38, 0, 0, code] }
    public static func powerSaving(_ code: UInt8) -> [UInt8] { [0x51, 0x39, 0, 0, code] }
    public static func lowBatteryThreshold(_ percent: UInt8) -> [UInt8] { [0x51, 0x3a, 0, 0, percent] }

    public static func profile(_ index: UInt8) throws -> [UInt8] {
        guard (1...6).contains(index) else { throw DeviceError.invalidArgument("profile index") }
        return data(0x51, 0, [index])
    }

    public static func softwareDirect(_ enabled: Bool) -> [UInt8] { data(0x74, 0, [enabled ? 1 : 0]) }

    public static func directColors(_ colors: [(UInt8, RGB)]) throws -> [[UInt8]] {
        guard Set(colors.map(\.0)).count == colors.count else { throw DeviceError.invalidArgument("duplicate LED ID") }
        return stride(from: 0, to: colors.count, by: 14).map { index in
            let chunk = colors[index..<min(index + 14, colors.count)]
            return [0xc0, 0x81, UInt8(chunk.count), 0] + chunk.flatMap { [$0.0] + rgb($0.1) }
        }
    }

    public static func keymap(code: UInt16, layer: KeyLayer, action: UInt16) throws -> [UInt8] {
        guard (1...255).contains(code) else { throw DeviceError.invalidArgument("firmware key code") }
        guard layer == .base || layer == .fn else { throw DeviceError.unsupported("ROG firmware layer") }
        let source = layer == .fn ? 0x9f00 | code : code
        return [0x51, 0x20] + le16(source) + le16(action)
    }

    public static func oledStart(opcode: UInt8, packetCount: UInt32) -> [UInt8] {
        data(opcode, 1, le32(packetCount))
    }

    public static func oledData(opcode: UInt8, remaining: UInt32, bytes: [UInt8]) -> [UInt8] {
        [opcode, 2] + le32(remaining) + bytes
    }

    public static func oledPackets(opcode: UInt8, blob: [UInt8], payloadSize: Int) throws -> [[UInt8]] {
        guard [0x61, 0x6b].contains(opcode), [63, 64].contains(payloadSize), !blob.isEmpty,
              blob.count <= 2 + 180 * (2 + 184 * 97 * 2) else {
            throw DeviceError.invalidArgument("OLED transfer dimensions")
        }
        let chunkSize = payloadSize - 6
        let count = (blob.count + chunkSize - 1) / chunkSize
        return (0..<count).map { i in
            let start = i * chunkSize
            return oledData(opcode: opcode, remaining: UInt32(count - i - 1),
                            bytes: Array(blob[start..<min(start + chunkSize, blob.count)]))
        }
    }

    public static func playSlot(opcode: UInt8) -> [UInt8] { [opcode, 3] }
    public static func oledPreset(_ preset: UInt8, keystrokesPage: Bool = false) -> [UInt8] {
        data(keystrokesPage ? 0x6b : 0x61, keystrokesPage ? 4 : 0, [preset])
    }
    public static func enablePage(_ page: UInt8, enabled: Bool) -> [UInt8] { data(0x6a, 0, [page, enabled ? 1 : 0]) }
    public static func showPage(_ page: UInt8) -> [UInt8] { data(0x6a, 1, [page]) }

    public static func spectrumMode(layout: UInt8, style: UInt8) -> [UInt8] {
        data(0x67, 0, [layout, style, 0, 0, 0, 0, 0, 0])
    }
    public static func spectrum(_ levels: [UInt8]) throws -> [UInt8] {
        guard levels.count == 32 else { throw DeviceError.invalidArgument("spectrum requires 32 levels") }
        return data(0x67, 2, levels)
    }

    public static func oledClock(year: Int, month: Int, day: Int, hour: Int, minute: Int,
                                 second: Int) throws -> [UInt8] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard (1...Int(UInt16.max)).contains(year), date.isValidDate(in: calendar) else {
            throw DeviceError.invalidArgument("invalid OLED clock date")
        }
        return data(0x63, 0, [0] + le16(UInt16(year)) + [UInt8(month), UInt8(day), UInt8(hour), UInt8(minute)])
    }

    public static func oledBrightness(_ value: UInt8) -> [UInt8] { data(0x68, 0, [value]) }
    public static func oledPower(_ enabled: Bool) -> [UInt8] { data(0x69, 0, [enabled ? 1 : 0]) }
    public static func volumeOverlay(_ level: UInt8) -> [UInt8] { data(0x51, 0x0c, [level]) }
    public static func knobMode(_ mode: UInt8) -> [UInt8] { data(0x71, 2, [mode]) }
    public static func enableKnobMode(_ mode: UInt8, enabled: Bool) -> [UInt8] {
        data(0x71, 0, [mode, enabled ? 1 : 0])
    }
    public static func knobBinding(position: UInt8, action: UInt16) throws -> [UInt8] {
        guard position < 3 else { throw DeviceError.invalidArgument("knob position") }
        return data(0x71, 1, [7] + le16(164 + UInt16(position)) + le16(action))
    }

    private static func data(_ opcode: UInt8, _ sub: UInt8, _ bytes: [UInt8]) -> [UInt8] {
        [opcode, sub, 0, 0] + bytes
    }

    private static func rgb(_ color: RGB) -> [UInt8] { [color.red, color.green, color.blue] }

    private static func le16(_ value: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
    }

    static func le32(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}
