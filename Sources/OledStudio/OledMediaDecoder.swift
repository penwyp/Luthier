import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import KeyboardKit

public typealias OledCropMode = OledCropFit

public enum PixelSamplingMode: String, CaseIterable, Sendable {
    case auto, areaAverage, nearest
}

public enum OledMediaError: Error, LocalizedError {
    case unsupportedFile, invalidImage, invalidVideo, invalidAsset

    public var errorDescription: String? {
        switch self {
        case .unsupportedFile: "无法读取此图片或视频格式"
        case .invalidImage: "无法解码图片帧"
        case .invalidVideo: "无法从视频中提取画面"
        case .invalidAsset: "OLED 素材尺寸或帧时长无效"
        }
    }
}

public struct OledAsset: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let frames: [OledFrame]
    public var recipe: OledRecipe?
    public let width: Int
    public let height: Int
    public let assetKind: DisplayAssetKind

    public init(id: String = UUID().uuidString, name: String, frames: [OledFrame], recipe: OledRecipe? = nil,
                width: Int = OledEncoder.width, height: Int = OledEncoder.height,
                assetKind: DisplayAssetKind = .rasterMedia) {
        self.id = id
        self.name = name
        self.frames = frames
        self.recipe = recipe
        self.width = width
        self.height = height
        self.assetKind = assetKind
    }

    public init(from decoder: any Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: data.decode(String.self, forKey: .id), name: data.decode(String.self, forKey: .name),
                      frames: data.decode([OledFrame].self, forKey: .frames),
                      recipe: data.decodeIfPresent(OledRecipe.self, forKey: .recipe),
                      width: data.decodeIfPresent(Int.self, forKey: .width) ?? OledEncoder.width,
                      height: data.decodeIfPresent(Int.self, forKey: .height) ?? OledEncoder.height,
                      assetKind: data.decodeIfPresent(DisplayAssetKind.self, forKey: .assetKind) ?? .rasterMedia)
    }

    public var animation: OledAnimation { OledAnimation(frames: frames) }

    public func processedAnimation(spec: OledSpec? = nil) throws -> OledAnimation {
        let target = spec ?? OledSpec(width: width, height: height, maxFrames: frames.count,
                                      minFrameMs: assetKind == .pixelMatrix ? 10 : OledEncoder.minDelayMs,
                                      kind: assetKind == .pixelMatrix ? .dotMatrix : .oled,
                                      pixelFormat: assetKind == .pixelMatrix ? .rgb888 : .rgb565)
        let recipe = recipe ?? OledRecipe()
        guard width > 0, height > 0, width <= Int.max / 4 / height else { throw OledMediaError.invalidAsset }
        // Older callers supplied already sized pixels and declared their dimensions only in spec.
        let implicitSize = width == OledEncoder.width && height == OledEncoder.height &&
            frames.first?.rgba.count != width * height * 4
        let framed = try frames.map {
            try OledMediaDecoder.renderFramed($0, sourceWidth: implicitSize ? target.width : width,
                                               sourceHeight: implicitSize ? target.height : height,
                                               targetWidth: target.width, targetHeight: target.height,
                                               recipe: recipe, sampling: assetKind.sampling(for: target))
        }
        return try OledFrameProcessor.process(framed, recipe: recipe, width: target.width, height: target.height,
                                              minFrameMs: target.minFrameMs, format: target.pixelFormat)
    }

    /// Compatibility export for the legacy RGB565 wire format. Device uploads use the driver's encoder.
    public func encoded() throws -> [UInt8] {
        let processed = try processedAnimation(spec: .init(width: width, height: height, maxFrames: frames.count,
                                                         minFrameMs: OledEncoder.minDelayMs))
        return try OledEncoder.encode(processed, w: width, h: height)
    }

    public func previewFrames(spec: OledSpec? = nil) throws -> [CGImage] {
        try processedAnimation(spec: spec).frames.map {
            try Self.previewImage($0, width: spec?.width ?? width, height: spec?.height ?? height)
        }
    }

    public static func previewImage(_ frame: OledFrame, spec: OledSpec? = nil) throws -> CGImage {
        try previewImage(frame, width: spec?.width ?? OledEncoder.width, height: spec?.height ?? OledEncoder.height)
    }

    static func previewImage(_ frame: OledFrame, width: Int, height: Int,
                             alpha: CGImageAlphaInfo = .noneSkipLast) throws -> CGImage {
        guard width > 0, height > 0, width <= Int.max / 4 / height, frame.rgba.count == width * height * 4,
              let provider = CGDataProvider(data: Data(frame.rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { throw OledMediaError.invalidImage }
        return image
    }
}

public struct OledMediaDecoder: Sendable {
    public init() {}

    private static let stillLimit = 512
    private static let motionLimit = 320

    private struct Target {
        var width: Int
        var height: Int
        let kind: DisplayAssetKind
        let crop: OledCropMode
        let sampling: PixelSamplingMode
        let cap: Int
        let delay: Int
        var preserveSource = false

        mutating func setSourceSize(_ image: CGImage, limit: Int) {
            guard preserveSource else { return }
            let scale = min(1, Double(limit) / Double(max(image.width, image.height)))
            width = max(1, Int((Double(image.width) * scale).rounded()))
            height = max(1, Int((Double(image.height) * scale).rounded()))
        }
    }

    public func decode(_ url: URL, crop: OledCropMode = .cover, maxFrames: Int = OledEncoder.maxFrames,
                       minFrameDelayMs: Int = OledEncoder.minDelayMs) async throws -> OledAsset {
        try await decode(url, target: Target(width: OledEncoder.width, height: OledEncoder.height, kind: .rasterMedia,
                                            crop: crop, sampling: .auto, cap: max(1, min(OledEncoder.maxFrames, maxFrames)),
                                            delay: max(OledEncoder.minDelayMs, min(Int(UInt16.max), minFrameDelayMs))))
    }

    public func decode(_ url: URL, targetSpec: DisplaySpec, crop: OledCropMode = .cover,
                       pixelSampling: PixelSamplingMode = .auto) async throws -> OledAsset {
        let matrix = targetSpec.kind == .dotMatrix
        let sampling = matrix && pixelSampling == .auto ? PixelSamplingMode.areaAverage : pixelSampling
        return try await decode(url, target: Target(width: targetSpec.width, height: targetSpec.height,
                                                   kind: matrix ? .pixelMatrix : .rasterMedia, crop: crop, sampling: sampling,
                                                   cap: max(1, min(600, targetSpec.maxFrames)),
                                                   delay: max(10, min(Int(UInt16.max), targetSpec.minFrameMs)),
                                                   preserveSource: !matrix))
    }

    private func decode(_ url: URL, target: Target) async throws -> OledAsset {
        var target = target
        let frames: [OledFrame]
        if ["mp4", "m4v", "mov", "webm"].contains(url.pathExtension.lowercased()) {
            frames = try await videoFrames(url, target: &target)
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw OledMediaError.unsupportedFile
            }
            frames = try imageFrames(source, target: &target)
        }
        return OledAsset(name: url.deletingPathExtension().lastPathComponent, frames: frames,
                         recipe: target.preserveSource ? OledRecipe(cropFit: target.crop) : nil,
                         width: target.width, height: target.height, assetKind: target.kind)
    }

    private func imageFrames(_ source: CGImageSource, target: inout Target) throws -> [OledFrame] {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw OledMediaError.invalidImage }
        let outputCount = min(count, target.cap)
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        // Omitting the size limit preserves the oriented source pixels for explicit sampling.
        let limit = count > 1 ? Self.motionLimit : Self.stillLimit
        if target.preserveSource {
            options[kCGImageSourceThumbnailMaxPixelSize] = limit
        } else if target.sampling == .auto {
            options[kCGImageSourceThumbnailMaxPixelSize] = 2048
        }
        var frames: [OledFrame] = []
        for outputIndex in 0..<outputCount {
            try Task.checkCancellation()
            let start = outputIndex * count / outputCount
            let end = (outputIndex + 1) * count / outputCount
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, start, options as CFDictionary) else {
                throw OledMediaError.invalidImage
            }
            if outputIndex == 0 { target.setSourceSize(image, limit: limit) }
            var durationMs = 0.0
            for index in start..<end {
                if index.isMultiple(of: 32) { try Task.checkCancellation() }
                durationMs += imageDelayMs(source, index)
                if durationMs >= Double(UInt16.max) { break }
            }
            // The panel's minimum applies to a displayed frame, including any skipped source frames.
            let delay = max(target.delay, Int(min(Double(UInt16.max), durationMs).rounded()))
            frames.append(try decodedFrame(image, target: target, delay: delay))
        }
        return frames
    }

    private func imageDelayMs(_ source: CGImageSource, _ index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let formats: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
        ]
        for (dictionary, unclamped, clamped) in formats {
            guard let info = properties[dictionary] as? [CFString: Any],
                  let seconds = (info[unclamped] ?? info[clamped]) as? Double,
                  seconds.isFinite, seconds > 0 else { continue }
            return seconds * 1_000
        }
        return 100
    }

    private func videoFrames(_ url: URL, target: inout Target) async throws -> [OledFrame] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
            throw OledMediaError.invalidVideo
        }
        let count = max(1, Int(min(Double(target.cap), (duration * 1000 / Double(target.delay)).rounded(.down))))
        let step = duration / Double(count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if target.preserveSource {
            generator.maximumSize = CGSize(width: Self.motionLimit, height: Self.motionLimit)
        } else if target.sampling == .auto {
            generator.maximumSize = CGSize(width: 2048, height: 2048)
        }
        let interval = CMTime(seconds: min(1, step / 2), preferredTimescale: 60_000)
        generator.requestedTimeToleranceBefore = interval
        generator.requestedTimeToleranceAfter = interval
        var frames: [OledFrame] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: Double(index) * step, preferredTimescale: 60_000)
            let image = try await generator.image(at: time).image
            if index == 0 { target.setSourceSize(image, limit: Self.motionLimit) }
            let delay = max(target.delay, Int(min(65_535, (step * 1000).rounded())))
            frames.append(try decodedFrame(image, target: target, delay: delay))
        }
        return frames
    }

    private func decodedFrame(_ image: CGImage, target: Target, delay: Int) throws -> OledFrame {
        if target.preserveSource {
            return try Self.draw(image, width: target.width, height: target.height,
                                 rect: CGRect(x: 0, y: 0, width: target.width, height: target.height),
                                 recipe: nil, sampling: .auto, delayMs: delay)
        }
        return try frame(image, crop: target.crop, delay: delay, width: target.width,
                         height: target.height, sampling: target.sampling)
    }

    func frame(_ image: CGImage, crop: OledCropMode, delay: Int, width: Int = OledEncoder.width,
               height: Int = OledEncoder.height, sampling: PixelSamplingMode = .auto) throws -> OledFrame {
        try Self.renderFramed(image, targetWidth: width, targetHeight: height,
                              recipe: .init(cropFit: crop), sampling: sampling, delayMs: delay)
    }

    /// The displayed source bounds in top-down canvas coordinates, including zoom and pan.
    public static func drawRect(sourceWidth: Int, sourceHeight: Int, targetWidth: Int, targetHeight: Int,
                                recipe: OledRecipe) -> CGRect {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else { return .zero }
        let swap = !recipe.rotationQuarterTurns.isMultiple(of: 2)
        let w = Double(swap ? sourceHeight : sourceWidth)
        let h = Double(swap ? sourceWidth : sourceHeight)
        let width = Double(targetWidth)
        let height = Double(targetHeight)
        let scale = recipe.cropFit == .cover ? max(width / w, height / h) : min(width / w, height / h)
        let drawWidth = (recipe.cropFit == .stretch ? width : w * scale) * recipe.zoom
        let drawHeight = (recipe.cropFit == .stretch ? height : h * scale) * recipe.zoom
        return CGRect(x: (width - drawWidth) * (1 + recipe.panX) / 2,
                      y: (height - drawHeight) * (1 + recipe.panY) / 2, width: drawWidth, height: drawHeight)
    }

    public static func renderFramed(_ frame: OledFrame, sourceWidth: Int, sourceHeight: Int,
                                     targetWidth: Int, targetHeight: Int, recipe: OledRecipe,
                                     sampling: PixelSamplingMode = .auto) throws -> OledFrame {
        try Task.checkCancellation()
        guard sourceWidth > 0, sourceHeight > 0, sourceWidth <= Int.max / 4 / sourceHeight,
              frame.rgba.count == sourceWidth * sourceHeight * 4 else { throw OledMediaError.invalidImage }
        if sourceWidth == targetWidth, sourceHeight == targetHeight, recipe.hasDefaultFraming { return frame }
        let image = try OledAsset.previewImage(frame, width: sourceWidth, height: sourceHeight, alpha: .last)
        return try renderFramed(image, targetWidth: targetWidth, targetHeight: targetHeight,
                                recipe: recipe, sampling: sampling, delayMs: frame.delayMs)
    }

    public static func renderFramed(_ image: CGImage, targetWidth: Int, targetHeight: Int,
                                     recipe: OledRecipe, sampling: PixelSamplingMode = .auto,
                                     delayMs: Int = OledEncoder.minDelayMs) throws -> OledFrame {
        try Task.checkCancellation()
        guard targetWidth > 0, targetHeight > 0, targetWidth <= Int.max / 4 / targetHeight else {
            throw OledMediaError.invalidImage
        }
        let target = drawRect(sourceWidth: image.width, sourceHeight: image.height,
                              targetWidth: targetWidth, targetHeight: targetHeight, recipe: recipe)
        let swap = !recipe.rotationQuarterTurns.isMultiple(of: 2)
        let width = swap ? image.height : image.width
        let height = swap ? image.width : image.height
        if sampling == .areaAverage, width != targetWidth || height != targetHeight || recipe.zoom != 1 {
            // Orient once at the native size. Integrate the exact footprint of each target cell.
            let source = try draw(image, width: width, height: height,
                                  rect: CGRect(x: 0, y: 0, width: width, height: height),
                                  recipe: recipe, sampling: .nearest, delayMs: delayMs)
            return try areaAverage(source, sourceWidth: width, sourceHeight: height, target: target,
                                   width: targetWidth, height: targetHeight, background: recipe.background)
        }
        return try draw(image, width: targetWidth, height: targetHeight, rect: target,
                        recipe: recipe, sampling: sampling, delayMs: delayMs)
    }

    private static func draw(_ image: CGImage, width: Int, height: Int, rect: CGRect, recipe: OledRecipe?,
                             sampling: PixelSamplingMode, delayMs: Int) throws -> OledFrame {
        guard width > 0, height > 0, width <= Int.max / 4 / height else { throw OledMediaError.invalidImage }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw OledMediaError.invalidImage
            }
            if let matte = recipe?.background {
                context.setFillColor(red: CGFloat(matte.red) / 255, green: CGFloat(matte.green) / 255,
                                     blue: CGFloat(matte.blue) / 255, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            context.interpolationQuality = sampling == .auto ? .high : .none
            // The bitmap is top-down, while the drawing context has its origin at bottom left.
            context.translateBy(x: rect.midX, y: CGFloat(height) - rect.midY)
            if recipe?.flipHorizontal == true { context.scaleBy(x: -1, y: 1) }
            let turns = recipe?.rotationQuarterTurns ?? 0
            context.rotate(by: -CGFloat(turns) * .pi / 2)
            let w = turns.isMultiple(of: 2) ? rect.width : rect.height
            let h = turns.isMultiple(of: 2) ? rect.height : rect.width
            context.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        }
        if recipe == nil {
            // Keep straight RGBA in the library so a later edit can change the matte.
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let alpha = Int(rgba[i + 3])
                guard alpha > 0, alpha < 255 else { continue }
                for c in 0..<3 {
                    rgba[i + c] = UInt8(clamping: (Int(rgba[i + c]) * 255 + alpha / 2) / alpha)
                }
            }
        }
        return OledFrame(rgba: rgba, delayMs: delayMs)
    }

    private static func areaAverage(_ source: OledFrame, sourceWidth: Int, sourceHeight: Int,
                                    target: CGRect, width: Int, height: Int, background: RGB) throws -> OledFrame {
        let dx = Double(sourceWidth) / target.width
        let dy = Double(sourceHeight) / target.height
        let area = dx * dy
        let matte = SIMD3(Double(background.red), Double(background.green), Double(background.blue))
        var result = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            try Task.checkCancellation()
            let top = (Double(y) - target.minY) * dy
            let bottom = top + dy
            for x in 0..<width {
                let left = (Double(x) - target.minX) * dx
                let right = left + dx
                var sum = matte * area
                let y0 = max(0, Int(floor(top)))
                let y1 = min(sourceHeight, Int(ceil(bottom)))
                let x0 = max(0, Int(floor(left)))
                let x1 = min(sourceWidth, Int(ceil(right)))
                if y0 < y1, x0 < x1 {
                    for row in y0..<y1 {
                        let overlapY = min(bottom, Double(row + 1)) - max(top, Double(row))
                        for column in x0..<x1 {
                            let overlapX = min(right, Double(column + 1)) - max(left, Double(column))
                            let i = (row * sourceWidth + column) * 4
                            let color = SIMD3(Double(source.rgba[i]), Double(source.rgba[i + 1]), Double(source.rgba[i + 2]))
                            sum += (color - matte) * (overlapX * overlapY)
                        }
                    }
                }
                let offset = (y * width + x) * 4
                for channel in 0..<3 {
                    result[offset + channel] = UInt8(clamping: Int((sum[channel] / area).rounded()))
                }
            }
        }
        return OledFrame(rgba: result, delayMs: source.delayMs)
    }
}
