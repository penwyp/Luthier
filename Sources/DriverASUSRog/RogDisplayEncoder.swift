import KeyboardKit

/// ROG uploads use little-endian RGB565 columns, with the bottom pixel sent first.
public enum RogDisplayEncoder {
    public static func encode(_ animation: OledAnimation, spec: DisplaySpec) throws -> [UInt8] {
        guard spec.pixelFormat == .rgb565 else { throw DeviceError.invalidArgument("ROG display pixel format") }
        return try OledEncoder.encode(animation, w: spec.width, h: spec.height,
                                      maxFrames: spec.maxFrames, minDelayMs: spec.minFrameMs)
    }
}
