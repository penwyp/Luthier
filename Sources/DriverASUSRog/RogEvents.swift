import KeyboardKit

public struct RogEventParser: Sendable {
    // Protocol bitmap slots describe firmware key numbers. User templates determine visible key IDs.
    private static let firmwareCodes: [[UInt16?]] = [
        [110, 1, 16, 30, 44, 58, nil, nil],
        [159, 112, 2, 17, 31, nil, 59, nil],
        [nil, nil, 113, 3, 18, 32, 46, 60],
        [nil, nil, nil, 114, 4, 19, 33, 47],
        [nil, 85, nil, nil, 115, 5, 20, 34],
        [48, nil, nil, nil, nil, 116, 6, 21],
        [35, 49, 61, nil, nil, nil, 117, 7],
        [22, 36, 50, nil, nil, nil, nil, 118],
        [8, 23, 37, 51, nil, nil, nil, nil],
        [119, 9, 24, 38, 52, nil, nil, nil],
        [nil, 120, 10, 25, 39, 53, 62, 86],
        [nil, nil, 121, 11, 26, 40, 54, 159],
        [nil, nil, nil, 122, 12, 27, 41, 55],
        [nil, nil, nil, nil, 123, 13, 28, nil],
        [nil, 64, nil, nil, nil, nil, nil, 29],
        [43, 57, 79, nil, nil, nil, nil, 15],
        [75, 76, 83, 84, 89, nil, nil, nil],
    ]
    private let bitmapKeyIDs: [[String?]]

    public init(template: KeyboardTemplate) {
        let ids = Dictionary(template.layout.keys.compactMap { key in key.fwCode.map { ($0, key.id) } },
                             uniquingKeysWith: { first, _ in first })
        bitmapKeyIDs = Self.firmwareCodes.map { $0.map { $0.flatMap { ids[$0] } } }
    }

    public func parse(_ payload: [UInt8]) -> KeyboardEvent? {
        guard let opcode = payload.first else { return nil }
        switch opcode {
        case 0x94: return .oledDoubleTap
        case 0x95: return .oledSwipe(-1)
        case 0x96: return .oledSwipe(1)
        case 0x93: return payload.count >= 4 ? .oledPage(payload[3]) : nil
        case 0x71, 0x61:
            guard payload.count > 1 else { return nil }
            var pressed: [String] = []
            var unique = Set<String>()
            for (bits, mapping) in zip(payload.dropFirst(), bitmapKeyIDs) {
                for (index, id) in mapping.enumerated() where bits & (1 << index) != 0 {
                    if let id, unique.insert(id).inserted { pressed.append(id) }
                }
            }
            return .keys(layer: opcode == 0x61 ? .fn : .base, pressed: pressed)
        case 0x72:
            guard payload.count >= 2, (1...7).contains(payload[1]) else { return nil }
            return .knob(payload[1])
        case 0x81:
            guard payload.count >= 4 else { return nil }
            switch (payload[1], payload[2]) {
            case (2, 0): return .battery(percent: nil, charging: payload[3] == 1, link: nil)
            case (2, 1) where payload[3] <= 100: return .battery(percent: payload[3], charging: nil, link: nil)
            case (2, 2): return .powerSaving(payload[3])
            case (3, 0): return .battery(percent: nil, charging: nil, link: payload[3])
            default: return nil
            }
        case 0x70:
            guard payload.count >= 2 else { return nil }
            if payload[1] == 8 { return .lightingChanged }
            guard payload.count >= 4, payload[1] == 0, payload[2] == 0,
                  let profile = (1...6).first(where: { payload[3] == 1 << $0 }) else { return nil }
            return .profile(profile: UInt8(profile), effect: nil)
        default: return nil
        }
    }
}
