import KeyboardKit

/// ROG uploads use little-endian RGB565 columns, with the bottom pixel sent first.
public enum RogDisplayEncoder {
    public static func encode(_ animation: OledAnimation, spec: DisplaySpec) throws -> [UInt8] {
        guard spec.pixelFormat == .rgb565 else { throw DeviceError.invalidArgument("ROG display pixel format") }
        // Legacy slotless RGB565 exports can mix short source delays with regular frames.
        // Real slot uploads and explicitly high-rate sequences keep the wire timing.
        let legacyTiming = spec.slots.isEmpty && animation.frames.contains { $0.delayMs >= spec.minFrameMs }
        return try OledEncoder.encode(animation, w: spec.width, h: spec.height,
                                      maxFrames: spec.maxFrames,
                                      minDelayMs: legacyTiming ? spec.minFrameMs : spec.wireMinFrameMs)
    }
}
