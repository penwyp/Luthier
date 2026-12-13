public struct OledFrame: Sendable, Equatable, Codable {
    public let rgba: [UInt8]
    public let delayMs: Int

    public init(rgba: [UInt8], delayMs: Int = 40) {
        self.rgba = rgba
        self.delayMs = delayMs
    }
}

public struct OledSlotUploadTiming: Codable, Sendable, Equatable {
    public let frameCount: Int
    public let totalDelayMs: Int
    public let averageDelayMs: Int
    // Mixed delays can straddle the measured refresh floor. Their average alone loses that information.
    private let variableDelays: [Int]?

    public init(frameCount: Int, totalDelayMs: Int, averageDelayMs: Int) {
        self.frameCount = frameCount
        self.totalDelayMs = totalDelayMs
        self.averageDelayMs = averageDelayMs
        variableDelays = nil
    }

    package init(delays: [Int]) {
        frameCount = delays.count
        totalDelayMs = delays.reduce(0, +)
        let average = (totalDelayMs + frameCount / 2) / max(1, frameCount)
        averageDelayMs = average
        variableDelays = delays.allSatisfy { $0 == average } ? nil : delays
    }

    public func playbackMs(calibration: DisplaySlotCalibration?) -> Int {
        guard let calibration else { return totalDelayMs }
        if let variableDelays { return calibration.estimatedPlaybackMs(delays: variableDelays) }
        return calibration.estimatedPlaybackMs(frameCount: frameCount, wireDelayMs: averageDelayMs)
    }
}

public struct OledUploadReceipt: Sendable, Codable, Equatable {
    public let assetID: String
    public let contentRevision: UInt64
    public let recipeRevision: UInt64
    public let recipe: OledRecipe?

    public init(assetID: String, contentRevision: UInt64, recipeRevision: UInt64, recipe: OledRecipe? = nil) {
        self.assetID = assetID
        self.contentRevision = contentRevision
        self.recipeRevision = recipeRevision
        self.recipe = recipe
    }

    public func matches(_ other: Self) -> Bool {
        guard assetID == other.assetID, contentRevision == other.contentRevision else { return false }
        // Legacy receipts did not retain the settings. Even revision zero can be a custom import.
        guard let recipe, let otherRecipe = other.recipe else { return recipeRevision == other.recipeRevision }
        return recipe == otherRecipe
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
    public static let wireMinDelayMs = 10

    public static func encode(_ animation: OledAnimation, w: Int = width, h: Int = height,
                              maxFrames: Int = maxFrames, minDelayMs: Int = minDelayMs) throws -> [UInt8] {
        let frames = animation.frames
        guard (1...Self.maxFrames).contains(maxFrames),
              (Self.wireMinDelayMs...Int(UInt16.max)).contains(minDelayMs),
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

public enum OledCropFit: String, Codable, Sendable, CaseIterable {
    case cover, contain, stretch
}

private extension Double {
    func limited(to range: ClosedRange<Double>, fallback: Double = 1) -> Double {
        isFinite ? min(range.upperBound, max(range.lowerBound, self)) : fallback
    }
}

public struct OledTimelineStep: Sendable, Equatable {
    public let sourceIndex: Int
    public let delayMs: Int

    public init(sourceIndex: Int, delayMs: Int) {
        self.sourceIndex = sourceIndex
        self.delayMs = delayMs
    }
}

public struct OledRecipe: Codable, Sendable, Hashable {
    public var trimStart: Int
    public var trimEnd: Int
    public var fpsOverride: Int?
    public var targetFPS: Int?
    public var playbackSpeed = 1.0 { didSet { playbackSpeed = playbackSpeed.limited(to: 0.25...8) } }
    public var brightness = 1.0 { didSet { brightness = brightness.limited(to: 0.5...1.5) } }
    public var contrast = 1.0 { didSet { contrast = contrast.limited(to: 0.5...1.8) } }
    public var dither = false
    public var saturation = 1.0 { didSet { saturation = saturation.limited(to: 0...2) } }
    public var gamma = 1.0 { didSet { gamma = gamma.limited(to: 0.5...2) } }
    public var temperature = 0.0 { didSet { temperature = temperature.limited(to: -1...1, fallback: 0) } }
    public var sharpen = 0.0 { didSet { sharpen = sharpen.limited(to: 0...1, fallback: 0) } }
    public var cropFit = OledCropFit.cover
    public var zoom = 1.0 { didSet { zoom = zoom.limited(to: 1...4) } }
    public var panX = 0.0 { didSet { panX = panX.limited(to: -1...1, fallback: 0) } }
    public var panY = 0.0 { didSet { panY = panY.limited(to: -1...1, fallback: 0) } }
    public var rotationQuarterTurns = 0 { didSet { rotationQuarterTurns = (rotationQuarterTurns % 4 + 4) % 4 } }
    public var flipHorizontal = false
    public var background = RGB(0, 0, 0)

    public init(trimStart: Int = 0, trimEnd: Int = .max, fpsOverride: Int? = nil,
                targetFPS: Int? = nil, playbackSpeed: Double = 1,
                brightness: Double = 1, contrast: Double = 1, dither: Bool = false,
                saturation: Double = 1, gamma: Double = 1, temperature: Double = 0, sharpen: Double = 0,
                cropFit: OledCropFit = .cover, zoom: Double = 1, panX: Double = 0, panY: Double = 0,
                rotationQuarterTurns: Int = 0, flipHorizontal: Bool = false, background: RGB = RGB(0, 0, 0)) {
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.fpsOverride = fpsOverride
        self.targetFPS = targetFPS
        self.playbackSpeed = playbackSpeed.limited(to: 0.25...8)
        // Apply the same bounds as later edits. Direct initialization skips didSet.
        setColor(brightness: brightness, contrast: contrast, dither: dither, saturation: saturation,
                 gamma: gamma, temperature: temperature, sharpen: sharpen)
        setFraming(cropFit: cropFit, zoom: zoom, panX: panX, panY: panY, rotationQuarterTurns: rotationQuarterTurns,
                   flipHorizontal: flipHorizontal, background: background)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            trimStart: values.decodeIfPresent(Int.self, forKey: .trimStart) ?? 0,
            trimEnd: values.decodeIfPresent(Int.self, forKey: .trimEnd) ?? .max,
            fpsOverride: values.decodeIfPresent(Int.self, forKey: .fpsOverride),
            targetFPS: values.decodeIfPresent(Int.self, forKey: .targetFPS),
            playbackSpeed: values.decodeIfPresent(Double.self, forKey: .playbackSpeed) ?? 1,
            brightness: values.decodeIfPresent(Double.self, forKey: .brightness) ?? 1,
            contrast: values.decodeIfPresent(Double.self, forKey: .contrast) ?? 1,
            dither: values.decodeIfPresent(Bool.self, forKey: .dither) ?? false,
            saturation: values.decodeIfPresent(Double.self, forKey: .saturation) ?? 1,
            gamma: values.decodeIfPresent(Double.self, forKey: .gamma) ?? 1,
            temperature: values.decodeIfPresent(Double.self, forKey: .temperature) ?? 0,
            sharpen: values.decodeIfPresent(Double.self, forKey: .sharpen) ?? 0,
            cropFit: values.decodeIfPresent(OledCropFit.self, forKey: .cropFit) ?? .cover,
            zoom: values.decodeIfPresent(Double.self, forKey: .zoom) ?? 1,
            panX: values.decodeIfPresent(Double.self, forKey: .panX) ?? 0,
            panY: values.decodeIfPresent(Double.self, forKey: .panY) ?? 0,
            rotationQuarterTurns: values.decodeIfPresent(Int.self, forKey: .rotationQuarterTurns) ?? 0,
            flipHorizontal: values.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false,
            background: values.decodeIfPresent(RGB.self, forKey: .background) ?? RGB(0, 0, 0))
    }

    public var hasDefaultFraming: Bool {
        cropFit == .cover && zoom == 1 && panX == 0 && panY == 0 && rotationQuarterTurns == 0 &&
            !flipHorizontal && background == RGB(0, 0, 0)
    }

    var hasDefaultGrading: Bool { saturation == 1 && gamma == 1 && temperature == 0 && sharpen == 0 }

    public var hasDefaultColor: Bool { brightness == 1 && contrast == 1 && !dither && hasDefaultGrading }

    public mutating func resetFraming() {
        setFraming(cropFit: .cover, zoom: 1, panX: 0, panY: 0, rotationQuarterTurns: 0,
                   flipHorizontal: false, background: RGB(0, 0, 0))
    }

    public mutating func resetColor() {
        setColor(brightness: 1, contrast: 1, dither: false, saturation: 1, gamma: 1, temperature: 0, sharpen: 0)
    }

    private mutating func setColor(brightness: Double, contrast: Double, dither: Bool, saturation: Double,
                                   gamma: Double, temperature: Double, sharpen: Double) {
        self.brightness = brightness
        self.contrast = contrast
        self.dither = dither
        self.saturation = saturation
        self.gamma = gamma
        self.temperature = temperature
        self.sharpen = sharpen
    }

    private mutating func setFraming(cropFit: OledCropFit, zoom: Double, panX: Double, panY: Double,
                                     rotationQuarterTurns: Int, flipHorizontal: Bool, background: RGB) {
        self.cropFit = cropFit
        self.zoom = zoom
        self.panX = panX
        self.panY = panY
        self.rotationQuarterTurns = rotationQuarterTurns
        self.flipHorizontal = flipHorizontal
        self.background = background
    }

    public func frameRange(count: Int) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let start = min(count - 1, max(0, trimStart))
        return start...min(count - 1, max(start, trimEnd))
    }

    public func playbackDelayMs(_ delayMs: Int, minimum: Int) -> Int {
        let minimum = min(Int(UInt16.max), max(OledEncoder.wireMinDelayMs, minimum))
        guard let fpsOverride, fpsOverride > 0 else { return max(minimum, delayMs) }
        return max(minimum, Int((1_000.0 / Double(fpsOverride)).rounded(.up)))
    }

    public func minimumFrameMs(for spec: DisplaySpec) -> Int {
        minimumFrameMs(for: spec, sourceMinDelayMs: nil)
    }

    public func minimumFrameMs(for spec: DisplaySpec, sourceMinDelayMs: Int? = nil) -> Int {
        if spec.kind == .dotMatrix { return spec.minFrameMs }
        if targetFPS != nil { return spec.wireMinFrameMs }
        if playbackSpeed != 1 {
            return max(spec.wireMinFrameMs, min(spec.minFrameMs, sourceMinDelayMs ?? spec.minFrameMs))
        }
        // Keep legacy overrides and standalone RGB888 exports at their original rate.
        let legacyExport = spec.slots.isEmpty && spec.pixelFormat == .rgb888
        return fpsOverride != nil || legacyExport ? spec.minFrameMs : spec.wireMinFrameMs
    }

    public func planTimeline(sourceDelays: [Int], spec: DisplaySpec) -> [OledTimelineStep] {
        guard let range = frameRange(count: sourceDelays.count) else { return [] }
        let floor = minimumFrameMs(for: spec, sourceMinDelayMs: sourceDelays[range].min())
        return planTimeline(sourceDelays: sourceDelays, maxFrames: spec.maxFrames, minFrameMs: floor)
    }

    public func planTimeline(sourceDelays: [Int], maxFrames: Int, minFrameMs: Int) -> [OledTimelineStep] {
        guard maxFrames > 0, let range = frameRange(count: sourceDelays.count) else { return [] }
        if range.count == 1 {
            return [.init(sourceIndex: range.lowerBound, delayMs: sourceDelays[range.lowerBound])]
        }
        // Keep original variable delays (or the old per-frame override) unless resampling.
        if targetFPS == nil, playbackSpeed == 1, fpsOverride != nil || range.count <= maxFrames {
            return range.map { index in
                .init(sourceIndex: index, delayMs: playbackDelayMs(sourceDelays[index], minimum: minFrameMs))
            }
        }

        let minimum = Double(min(Int(UInt16.max), max(OledEncoder.wireMinDelayMs, minFrameMs)))
        let sourceTotal = sourceDelays[range].reduce(0.0) { $0 + Double(max(1, $1)) }
        let targetTotal = max(minimum, sourceTotal / playbackSpeed)
        let desired = if let targetFPS, targetFPS > 0 {
            (targetTotal / 1_000 * Double(targetFPS)).rounded()
        } else {
            Double(range.count)
        }
        let feasible = (targetTotal / minimum).rounded(.down)
        let count = Int(min(Double(maxFrames), feasible, max(1, desired)))

        // Source and output clocks advance together. Start at the exact in-point and
        // round cumulative boundaries so fractional milliseconds never accumulate.
        var index = range.lowerBound
        var sourceEnd = Double(max(1, sourceDelays[index]))
        var previousEnd = 0.0
        return (0..<count).map { k in
            let time = Double(k) * sourceTotal / Double(count)
            while index < range.upperBound, time >= sourceEnd {
                index += 1
                sourceEnd += Double(max(1, sourceDelays[index]))
            }
            let end = (Double(k + 1) * targetTotal / Double(count)).rounded()
            let delay = Int(min(Double(UInt16.max), max(minimum, end - previousEnd)))
            previousEnd = end
            return .init(sourceIndex: index, delayMs: delay)
        }
    }
}

public enum OledFrameProcessor {
    public static func process(_ frames: [OledFrame], recipe: OledRecipe = OledRecipe(),
                               width: Int = OledEncoder.width, height: Int = OledEncoder.height,
                               minFrameMs: Int = OledEncoder.minDelayMs, maxFrames: Int = OledEncoder.maxFrames,
                               format: DisplayPixelFormat = .rgb565,
                               monoThreshold: UInt8 = 128) throws -> OledAnimation {
        let timeline = recipe.planTimeline(sourceDelays: frames.map(\.delayMs), maxFrames: maxFrames,
                                           minFrameMs: minFrameMs)
        return try process(timeline: timeline, recipe: recipe, width: width, height: height, format: format,
                           monoThreshold: monoThreshold) { frames[$0].rgba }
    }

    // File-backed sources can skip reading and framing pixels that won't be displayed.
    package static func process(timeline: [OledTimelineStep], recipe: OledRecipe, width: Int, height: Int,
                                format: DisplayPixelFormat, monoThreshold: UInt8 = 128,
                                rgbaAt: (Int) throws -> [UInt8]) throws -> OledAnimation {
        guard !timeline.isEmpty else { throw DeviceError.invalidArgument("OLED frame count") }
        var previousIndex: Int?
        var rgba = [UInt8]()
        return try OledAnimation(frames: timeline.map { step in
            try Task.checkCancellation()
            if step.sourceIndex != previousIndex {
                rgba = try pixels(rgbaAt(step.sourceIndex), width: width, height: height, recipe: recipe,
                                  format: format, monoThreshold: monoThreshold)
                previousIndex = step.sourceIndex
            }
            return OledFrame(rgba: rgba, delayMs: step.delayMs)
        })
    }

    public static func pixels(_ rgba: [UInt8], width: Int, height: Int, recipe: OledRecipe = .init(),
                              format: DisplayPixelFormat = .rgb565, monoThreshold: UInt8 = 128) throws -> [UInt8] {
        try DisplayQuantizer.pixels(rgba, width: width, height: height, recipe: recipe,
                                    format: format, monoThreshold: monoThreshold)
    }
}
