import KeyboardKit

/// Row-major RGB888. The animation container is local to the codec and fixtures:
/// UInt16 LE frame count, one UInt16 LE delay per frame, then packed pixels.
/// The display has no alpha channel. Decoding restores opaque RGBA.
public enum VgnDotMatrixEncoder {
    public static let v98ProV4 = DisplaySpec(width: 7, height: 7, maxFrames: 60, minFrameMs: 50,
                                            kind: .dotMatrix, pixelFormat: .rgb888)

    public static func encodeFrame(rgba: [UInt8], width: Int = 7, height: Int = 7) throws -> [UInt8] {
        let count = try pixelCount(width, height)
        guard rgba.count == count * 4 else { throw DeviceError.invalidArgument("点阵 RGBA 数据长度不匹配") }
        var rgb: [UInt8] = []
        rgb.reserveCapacity(count * 3)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgb.append(contentsOf: rgba[i...i + 2])
        }
        return rgb
    }

    public static func decodeFrame(_ rgb: [UInt8], width: Int = 7, height: Int = 7) throws -> [UInt8] {
        let count = try pixelCount(width, height)
        guard rgb.count == count * 3 else { throw DeviceError.invalidArgument("点阵 RGB888 数据长度不匹配") }
        var rgba: [UInt8] = []
        rgba.reserveCapacity(count * 4)
        for i in stride(from: 0, to: rgb.count, by: 3) {
            rgba.append(contentsOf: rgb[i...i + 2])
            rgba.append(255)
        }
        return rgba
    }

    public static func encode(_ animation: OledAnimation, spec: DisplaySpec = v98ProV4) throws -> [UInt8] {
        let count = animation.frames.count
        _ = try validate(spec, count: count)
        var bytes = littleEndian(count)
        for frame in animation.frames {
            try validateDelay(frame.delayMs, spec: spec)
            bytes += littleEndian(frame.delayMs)
        }
        for frame in animation.frames {
            try Task.checkCancellation()
            bytes += try encodeFrame(rgba: frame.rgba, width: spec.width, height: spec.height)
        }
        return bytes
    }

    public static func decode(_ bytes: [UInt8], spec: DisplaySpec = v98ProV4) throws -> OledAnimation {
        guard bytes.count >= 2 else { throw DeviceError.invalidArgument("点阵动画缺少帧数") }
        let count = readUInt16(bytes, at: 0)
        let size = try validate(spec, count: count)
        let start = 2 + count * 2
        guard bytes.count == start + count * size else { throw DeviceError.invalidArgument("点阵动画数据长度不匹配") }
        return try OledAnimation(frames: (0..<count).map { index in
            let delay = readUInt16(bytes, at: 2 + index * 2)
            try validateDelay(delay, spec: spec)
            let offset = start + index * size
            let rgba = try decodeFrame(Array(bytes[offset..<offset + size]), width: spec.width, height: spec.height)
            return OledFrame(rgba: rgba, delayMs: delay)
        })
    }

    private static func pixelCount(_ width: Int, _ height: Int) throws -> Int {
        guard width > 0, height > 0, width <= Int.max / 4 / height else {
            throw DeviceError.invalidArgument("点阵尺寸无效")
        }
        return width * height
    }

    private static func validate(_ spec: DisplaySpec, count: Int) throws -> Int {
        let pixels = try pixelCount(spec.width, spec.height)
        guard spec.kind == .dotMatrix, spec.pixelFormat == .rgb888, (1...600).contains(spec.maxFrames),
              (10...65_535).contains(spec.minFrameMs), (1...spec.maxFrames).contains(count),
              pixels <= (Int.max - 2 - count * 2) / 3 / count else {
            throw DeviceError.invalidArgument("点阵规格或帧数超出范围")
        }
        return pixels * 3
    }

    private static func validateDelay(_ delay: Int, spec: DisplaySpec) throws {
        guard (spec.minFrameMs...65_535).contains(delay) else { throw DeviceError.invalidArgument("点阵帧时长超出范围") }
    }
}

func littleEndian(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
}

func readUInt16(_ bytes: [UInt8], at offset: Int) -> Int {
    Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
}
