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
        try validate(rgba, w: w, h: h)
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
        try validate(rgba, w: w, h: h)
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

    fileprivate static func validate(_ rgba: [UInt8], w: Int, h: Int) throws {
        guard w > 0, h > 0, w <= Int.max / 4 / h, rgba.count == w * h * 4 else {
            throw DeviceError.invalidArgument("OLED RGBA dimensions")
        }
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
                               minFrameMs: Int = OledEncoder.minDelayMs) throws -> OledAnimation {
        guard let range = recipe.frameRange(count: frames.count) else {
            throw DeviceError.invalidArgument("OLED frame count")
        }
        let minimum = min(Int(UInt16.max), max(OledEncoder.minDelayMs, minFrameMs))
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
            return OledFrame(rgba: try pixels(frame.rgba, width: width, height: height, recipe: recipe), delayMs: delay)
        })
    }

    /// The expanded 5/6/5 components round-trip through the wire encoder without quantizing twice.
    public static func pixels(_ rgba: [UInt8], width: Int, height: Int, recipe: OledRecipe) throws -> [UInt8] {
        try OledEncoder.validate(rgba, w: width, h: height)
        let brightness = recipe.brightness.isFinite ? min(1.5, max(0.5, recipe.brightness)) : 1
        let contrast = recipe.contrast.isFinite ? min(1.6, max(0.6, recipe.contrast)) : 1
        let lut = (0..<256).map { min(255, max(0, ((Double($0) - 127.5) * contrast + 127.5) * brightness)) }
        var result = [UInt8](repeating: 255, count: rgba.count)
        if !recipe.dither {
            for i in stride(from: 0, to: rgba.count, by: 4) {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let alpha = Double(rgba[i + 3]) / 255
                let r = UInt8(lut[Int(rgba[i])] * alpha) >> 3
                let g = UInt8(lut[Int(rgba[i + 1])] * alpha) >> 2
                let b = UInt8(lut[Int(rgba[i + 2])] * alpha) >> 3
                result[i] = (r << 3) | (r >> 2)
                result[i + 1] = (g << 2) | (g >> 4)
                result[i + 2] = (b << 3) | (b >> 2)
            }
            return result
        }
        var current = [Double](repeating: 0, count: (width + 2) * 3)
        var next = [Double](repeating: 0, count: current.count)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let pixel = (y * width + x) * 4
                let alpha = Double(rgba[pixel + 3]) / 255
                for channel in 0..<3 {
                    let errorIndex = (x + 1) * 3 + channel
                    let adjusted = lut[Int(rgba[pixel + channel])] * alpha
                    let value = min(255, max(0, adjusted + current[errorIndex]))
                    let bits = channel == 1 ? 6 : 5
                    let maximum = (1 << bits) - 1
                    let bin = Int((value * Double(maximum) / 255).rounded())
                    let expanded = (bin << (8 - bits)) | (bin >> (2 * bits - 8))
                    result[pixel + channel] = UInt8(expanded)
                    let error = (value - Double(expanded)) / 16
                    current[errorIndex + 3] += 7 * error
                    next[errorIndex - 3] += 3 * error
                    next[errorIndex] += 5 * error
                    next[errorIndex + 3] += error
                }
            }
            swap(&current, &next)
            next.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
        return result
    }
}
