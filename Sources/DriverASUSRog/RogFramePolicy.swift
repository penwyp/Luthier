import KeyboardKit

public enum RogFramePolicy {
    public static func make(template: KeyboardTemplate) -> FramePolicy {
        RogWirePolicy.make(template: template)
    }

    public static func accepts(template: KeyboardTemplate, rule: DeviceMatchRule) -> Bool {
        template.driver == RogWirePolicy.driverID && template.capabilities.profileCount <= 6 && RogWirePolicy.supports(rule)
    }

    public static func validate(template: KeyboardTemplate) throws {
        try TemplateValidator.validate(template)
        guard template.driver == RogWirePolicy.driverID,
              template.matches.allSatisfy({ accepts(template: template, rule: $0) }),
              template.layout.keys.allSatisfy({ $0.resolvedLedIds.allSatisfy { $0 <= UInt8.max } }) else {
            throw TemplateError.invalid("Unsupported ROG endpoint or LED address")
        }
        if let spec = template.oled {
            guard spec.pixelFormat == .rgb565, spec.maxFrames <= OledEncoder.maxFrames,
                  spec.minFrameMs >= OledEncoder.minDelayMs,
                  spec.slots.allSatisfy({ $0.opcode != 0 }),
                  Set(spec.slots.map(\.page)).count == spec.slots.count else {
                throw TemplateError.invalid("Invalid ROG display or slot metadata")
            }
        }
    }

    /// Evaluates only in memory. Nothing is transmitted.
    public static func verify(template: KeyboardTemplate) throws -> Int {
        try validate(template: template)
        let policy = make(template: template)
        let endpoint = EndpointDescriptor(role: .command, usagePage: 0xff00, usage: 1, reportId: nil, reportSize: 64)
        let denied = RogWirePolicy.blocked.map { $0.prefix + [0, 0, 0, 0] } + [
            [0x67, 0, 0, 0, 3, 1], [0x67, 0, 0, 0, 1, 4], [0x74, 0, 0, 0, 2], [0xc0, 0x81, 15, 0],
        ]
        for frame in denied {
            do {
                try policy.check(endpoint: endpoint, frame: frame)
            } catch PolicyError.forbidden {
                continue
            }
            throw DeviceError.invalidArgument("Policy self-check unexpectedly allowed a blocked report")
        }
        let allowed: [[UInt8]] = [[0x12, 0], [0x74, 0, 0, 0, 0], [0x74, 0, 0, 0, 1], [0x67, 0, 0, 0, 2, 3]]
        for frame in allowed { try policy.check(endpoint: endpoint, frame: frame) }
        return allowed.count + denied.count
    }
}
