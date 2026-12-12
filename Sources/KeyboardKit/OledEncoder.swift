public struct OledFrame: Sendable, Equatable, Codable {
    public let rgba: [UInt8]
    public let delayMs: Int

    public init(rgba: [UInt8], delayMs: Int = 40) {
        self.rgba = rgba
        self.delayMs = delayMs
    }
}

public struct OledUploadReceipt: Sendable, Codable, Equatable {
    public let assetID: String
    public let contentRevision: UInt64
    public let recipeRevision: UInt64

    public init(assetID: String, contentRevision: UInt64, recipeRevision: UInt64) {
        self.assetID = assetID
        self.contentRevision = contentRevision
        self.recipeRevision = recipeRevision
    }
}

public struct OledAnimation: Sendable, Equatable {
    public let frames: [OledFrame]

    public let receipt: OledUploadReceipt?

    public init(frames: [OledFrame], receipt: OledUploadReceipt? = nil) {
        self.receipt = receipt
        self.frames = frames
    }
}

/// Legacy RGB565 utility. Its column order and timing defaults apply only to that wire format.
public enum OledEncoder {
    public static let width = 184
    public static let height = 97
    public static let maxFrames = 180
    public static let minDelayMs = 40

    public static func encode(_ animation: OledAnimation, w: Int = width, h: Int = height,
                              maxFrames: Int = maxFrames, minDelayMs: Int = minDelayMs) throws -> [UInt8] {
        let frames = animation.frames
        guard (1...Self.maxFrames).contains(maxFrames),
              (Self.minDelayMs...Int(UInt16.max)).contains(minDelayMs),
              (1...maxFrames).contains(frames.count) else {
            throw DeviceError.invalidArgument("OLED frame count or timing")
        }

        var blob: [UInt8] = []
        appendLE(UInt16(frames.count), to: &blob)
        for frame in frames {
            if frames.count == 1 {
                appendLE(1_000, to: &blob)
            } else {
                guard (0...Int(UInt16.max)).contains(frame.delayMs) else {
                    throw DeviceError.invalidArgument("OLED frame delay")
                }
                appendLE(UInt16(max(frame.delayMs, minDelayMs)), to: &blob)
            }
        }
        for frame in frames {
            blob += try encodeFrame(rgba: frame.rgba, w: w, h: h)
        }
        return blob
    }

    public static func encodeFrame(rgba: [UInt8], w: Int, h: Int) throws -> [UInt8] {
        try DisplayQuantizer.validate(rgba, width: w, height: h)
        var output: [UInt8] = []
        output.reserveCapacity(rgba.count / 2)
        for x in 0..<w {
            for y in stride(from: h - 1, through: 0, by: -1) {
                appendLE(pixel(rgba, at: (y * w + x) * 4), to: &output)
            }
        }
        return output
    }

    /// Returns row-major opaque RGBA, with each component expanded from RGB565.
    public static func quantizePreview(rgba: [UInt8], w: Int, h: Int) throws -> [UInt8] {
        try DisplayQuantizer.validate(rgba, width: w, height: h)
        var output: [UInt8] = []
        output.reserveCapacity(rgba.count)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let value = pixel(rgba, at: i)
            let r = UInt8(value >> 11)
            let g = UInt8((value >> 5) & 63)
            let b = UInt8(value & 31)
            output += [(r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2), 255]
        }
        return output
    }

    private static func pixel(_ rgba: [UInt8], at i: Int) -> UInt16 {
        let alpha = UInt16(rgba[i + 3])
        let r = UInt16(rgba[i]) * alpha / 255
        let g = UInt16(rgba[i + 1]) * alpha / 255
        let b = UInt16(rgba[i + 2]) * alpha / 255
        return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
    }

    private static func appendLE(_ value: UInt16, to output: inout [UInt8]) {
        output.append(UInt8(truncatingIfNeeded: value))
        output.append(UInt8(value >> 8))
    }
}

public struct OledRecipe: Codable, Sendable, Hashable {
    public var trimStart: Int
    public var trimEnd: Int
    public var fpsOverride: Int?
    public var brightness: Double
    public var contrast: Double
    public var dither: Bool

    public init(trimStart: Int = 0, trimEnd: Int = .max, fpsOverride: Int? = nil,
                brightness: Double = 1, contrast: Double = 1, dither: Bool = false) {
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.fpsOverride = fpsOverride
        self.brightness = brightness
        self.contrast = contrast
        self.dither = dither
    }

    public func frameRange(count: Int) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let start = min(count - 1, max(0, trimStart))
        return start...min(count - 1, max(start, trimEnd))
    }
}

public enum OledFrameProcessor {
    public static func process(_ frames: [OledFrame], recipe: OledRecipe = OledRecipe(),
                               width: Int = OledEncoder.width, height: Int = OledEncoder.height,
                               minFrameMs: Int = OledEncoder.minDelayMs, format: DisplayPixelFormat = .rgb565,
                               monoThreshold: UInt8 = 128) throws -> OledAnimation {
        guard let range = recipe.frameRange(count: frames.count) else {
            throw DeviceError.invalidArgument("OLED frame count")
        }
        let minimum = min(Int(UInt16.max), max(10, minFrameMs))
        return try OledAnimation(frames: range.map { index in
            try Task.checkCancellation()
            let frame = frames[index]
            let delay: Int
            if range.count == 1 {
                delay = frame.delayMs
            } else if let fps = recipe.fpsOverride, fps > 0 {
                delay = max(minimum, Int((1_000.0 / Double(fps)).rounded(.up)))
            } else {
                delay = max(minimum, frame.delayMs)
            }
            let rgba = try pixels(frame.rgba, width: width, height: height, recipe: recipe,
                                  format: format, monoThreshold: monoThreshold)
            return OledFrame(rgba: rgba, delayMs: delay)
        })
    }

    public static func pixels(_ rgba: [UInt8], width: Int, height: Int, recipe: OledRecipe = .init(),
                              format: DisplayPixelFormat = .rgb565, monoThreshold: UInt8 = 128) throws -> [UInt8] {
        try DisplayQuantizer.pixels(rgba, width: width, height: height, recipe: recipe,
                                    format: format, monoThreshold: monoThreshold)
    }
}
