import KeyboardKit

enum RogWirePolicy {
    static let driverID = "asus.rog.v1"

    private static let fixedBlocked: [(prefix: [UInt8], reason: String)] = [
        ([0xb0], "device reset"), ([0xa2], "receiver pairing"),
        ([0x50, 0x40], "profile reset"), ([0x50, 0x60], "keymap reset"), ([0x50, 0x61], "lighting reset"),
        ([0x80], "calibration"), ([0x51, 0x52], "software mode"), ([0x51, 0x42], "demo mode"),
        ([0x51, 0x56], "Speed Tap reset"), ([0x51, 0x37], "mouse power command"),
        ([0x51, 0x18], "macro"), ([0x51, 0x26], "macro"), ([0x53], "macro"), ([0x54], "macro"),
        ([0x51, 0x30], "performance configuration"), ([0x51, 0x35], "manual calibration"),
        ([0x51, 0x41], "performance configuration"),
        ([0x75], "unsupported touch panel"),
        ([0x51, 0x62], "unverified switch command"), ([0x51, 0x63], "unverified switch command"),
        ([0x6c], "unverified OLED command"),
        ([0xc0, 0x82], "input-only lighting acknowledgement"), ([0xc0, 0x83], "lighting engine"),
        ([0xc1], "lighting engine"), ([0xe0], "lighting engine"), ([0x52], "unverified write"),
    ]

    private static let blockedSwitchCommands: [UInt8] = [
        0x21, 0x22, 0x23, 0x24, 0x2d, 0x4f, 0x50, 0x51, 0x54, 0x55, 0x57,
        0x58, 0x59, 0x5a, 0x5b, 0x5c, 0x61
    ]
    static let blocked: [(prefix: [UInt8], reason: String)] =
        fixedBlocked + blockedSwitchCommands.map { (prefix: [0x51, $0], reason: "magnetic switch configuration") }

    static func make(template: KeyboardTemplate) -> FramePolicy {
        let leds = Set(template.layout.keys.flatMap(\.resolvedLedIds))
        return FramePolicy(denyReason: { _, frame in
            if let blocked = blocked.first(where: { frame.starts(with: $0.prefix) }) {
                return blocked.reason
            }
            if frame.starts(with: [0x67, 0]), frame.count > 4, frame[4] == 3 {
                return "OLED layout 3 can hang the receiver"
            }
            return nil
        }, allowRejection: { endpoint, frame in
            guard endpoint.reportType == .output else { return "ROG writes require output reports" }
            guard frame.count >= 2, frame.count <= endpoint.payloadSize else { return "invalid payload size" }
            if endpoint.role == .receiver {
                return (frame[0] == 0xa0 || frame[0] == 0xa1) &&
                    frame[1] == 0 && frame.dropFirst(2).allSatisfy { $0 == 0 }
                    ? nil : "receiver permits paired list and serial reads only"
            }
            guard endpoint.role == .command else { return "event endpoint is input-only" }

            let sub = frame[1]
            func value(_ index: Int, max: UInt8) -> Bool { frame.count > index && frame[index] <= max }
            func reserved(_ indices: Range<Int>) -> Bool {
                frame.count >= indices.upperBound && frame[indices].allSatisfy { $0 == 0 }
            }
            let allowed: Bool
            switch frame[0] {
            case 0x12:
                allowed = sub == 0x14 ? frame.count >= 3 && frame[2] == 2 && frame.dropFirst(3).allSatisfy { $0 == 0 }
                    : [0x00, 0x01, 0x03, 0x12, 0x15, 0x16].contains(sub)
            case 0x21, 0x27: allowed = sub == 0
            case 0x22: allowed = sub == 1
            case 0x23: allowed = sub <= 4
            case 0x24: allowed = sub <= 3
            case 0x74:
                allowed = sub == 0 && reserved(2..<4) && value(4, max: 1) && frame.dropFirst(5).allSatisfy { $0 == 0 }
            case 0xc0:
                guard sub == 0x81, value(2, max: 14), frame[2] > 0, reserved(3..<4) else {
                    return "invalid direct-lighting header"
                }
                let end = 4 + Int(frame[2]) * 4
                guard frame.count >= end, frame.dropFirst(end).allSatisfy({ $0 == 0 }) else {
                    return "invalid direct-lighting length"
                }
                let ids = (0..<Int(frame[2])).map { frame[4 + $0 * 4] }
                allowed = Set(ids).count == ids.count && ids.allSatisfy { leds.contains(UInt16($0)) }
            case 0x50: allowed = sub == 0x55 && frame.dropFirst(2).allSatisfy { $0 == 0 }
            case 0x51:
                switch sub {
                case 0x00:
                    allowed = reserved(2..<4) && value(4, max: UInt8(clamping: min(6, template.capabilities.profileCount))) &&
                        frame[4] != 0 && frame.dropFirst(5).allSatisfy { $0 == 0 }
                case 0x0c, 0x3a: allowed = reserved(2..<4) && value(4, max: 100)
                case 0x20: allowed = frame.count >= 6 && (frame[3] == 0 || frame[3] == 0x9f) && frame[2] != 0
                case 0x2c: allowed = validLighting(frame)
                case 0x31: allowed = reserved(2..<4) && value(4, max: 3)
                case 0x38: allowed = reserved(2..<4) && (value(4, max: 4) || frame.dropFirst(4).first == 0xff)
                case 0x39: allowed = reserved(2..<4) && value(4, max: 2)
                case 0x60: allowed = reserved(2..<4) && frame.count >= 6
                default: allowed = false
                }
            case 0x61, 0x6b:
                switch sub {
                case 0 where frame[0] == 0x61, 4 where frame[0] == 0x6b:
                    allowed = reserved(2..<4) && value(4, max: 5)
                case 1:
                    allowed = reserved(2..<4) && frame.count >= 8 && frame[4..<8].contains { $0 != 0 }
                case 2: allowed = frame.count >= 7
                case 3: allowed = frame.dropFirst(2).allSatisfy { $0 == 0 }
                default: allowed = false
                }
            case 0x63...0x66: allowed = sub == 0
            case 0x67:
                allowed = sub == 0 ? reserved(2..<4) && value(4, max: 2) && value(5, max: 3) : sub <= 2
            case 0x68: allowed = sub == 0 && reserved(2..<4) && value(4, max: 100)
            case 0x69: allowed = sub == 0 && reserved(2..<4) && value(4, max: 1)
            case 0x6a:
                allowed = reserved(2..<4) && value(4, max: 4) && (sub == 1 || (sub == 0 && value(5, max: 1)))
            case 0x71:
                switch sub {
                case 0: allowed = reserved(2..<4) && value(4, max: 7) && value(5, max: 1)
                case 1:
                    allowed = reserved(2..<4) && frame.count >= 9 && frame[4] == 7 &&
                        (164...166).contains(frame[5]) && frame[6] == 0
                case 2: allowed = reserved(2..<4) && value(4, max: 7)
                default: allowed = false
                }
            default: allowed = false
            }
            return allowed ? nil : "command or arguments outside the ROG allow-list"
        })
    }

    // Reports may include zero padding. Validate each chunk independently, including
    // the unused color stops. Cross-chunk order and count are enforced by the encoder.
    private static func validLighting(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 4, let kind = EffectKind(rawValue: bytes[2]) else { return false }
        func length(_ n: Int) -> Bool { bytes.count >= n && bytes.dropFirst(n).allSatisfy { $0 == 0 } }
        func zero(_ range: Range<Int>) -> Bool { bytes[range].allSatisfy { $0 == 0 } }
        func stops(_ start: Int, _ count: Int, used: Int? = nil) -> Bool {
            var previous = -1
            for index in 0..<count {
                let offset = start + index * 4
                let position = Int(bytes[offset])
                if let used, (index < used) != (position != 255) { return false }
                if position == 255 {
                    guard zero(offset + 1..<offset + 4) else { return false }
                } else if position > 100 || position <= previous { return false }
                previous = position
            }
            return true
        }
        let chunk = bytes[3]
        switch kind {
        case .static:
            return chunk == 0 && length(12) && bytes[4] == 255 && bytes[5] <= 100 && bytes[6...8] == [0, 0, 2]
        case .rainbow, .ripple:
            switch chunk {
            case 2:
                return length(18) && bytes[5] <= 100 && bytes[6] <= 1 &&
                    (kind == .rainbow ? bytes[7] <= 8 : bytes[7] == 255) && bytes[8] <= 2 &&
                    (1...7).contains(bytes[9]) && stops(10, 2, used: Int(bytes[9]))
            case 1: return length(20) && stops(4, 4)
            case 0: return length(11) && stops(4, 1) && zero(8..<11)
            default: return false
            }
        case .quicksand:
            if chunk == 0 { return length(16) && zero(13..<16) }
            return chunk == 1 && length(18) && bytes[5] <= 100 && bytes[6] <= 1 &&
                [2, 6].contains(bytes[7]) && bytes[8] == 0
        default:
            guard chunk == 0, length(18), bytes[5] <= 100, bytes[7] == 255, bytes[8] == 255,
                  kind.descriptor.hasBackground || zero(15..<18) else { return false }
            if kind == .colorCycle { return bytes[6] == 0 && zero(9..<15) }
            switch bytes[6] {
            case 0: return kind == .breathing ? bytes[9..<12] == bytes[12..<15] : zero(12..<15)
            case 1: return zero(9..<15)
            case 0x10: return true
            default: return false
            }
        }
    }

    static func supports(_ rule: DeviceMatchRule) -> Bool {
        guard rule.vid == 0x0b05, rule.resolvedReceiverTopology != .dedicatedSingleDevice else { return false }
        return rule.endpoints.allSatisfy { endpoint in
            guard endpoint.usage == 1, endpoint.reportType == .output || (endpoint.role == .events && endpoint.reportType == .input) else { return false }
            switch endpoint.role {
            case .command:
                return endpoint.reportSize == 64 && (rule.link == .receiver
                    ? endpoint.usagePage == 0xff02 && endpoint.reportId == 2
                    : endpoint.usagePage == 0xff00 && endpoint.reportId == nil)
            case .receiver:
                return rule.link == .receiver && endpoint.reportSize == 64 &&
                    endpoint.usagePage == 0xff02 && endpoint.reportId == 1
            case .events:
                return endpoint.usagePage == 0xffc0 && endpoint.reportId == (rule.link == .receiver ? 4 : 3)
            }
        }
    }
}
