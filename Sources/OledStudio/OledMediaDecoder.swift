import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import KeyboardKit

public enum OledCropMode: String, CaseIterable, Sendable {
    case cover, contain, stretch
}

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
        try OledFrameProcessor.process(frames, recipe: recipe ?? OledRecipe(),
                                       width: spec?.width ?? width, height: spec?.height ?? height,
                                       minFrameMs: spec?.minFrameMs ?? (assetKind == .pixelMatrix ? 10 : OledEncoder.minDelayMs),
                                       format: spec?.pixelFormat ?? (assetKind == .pixelMatrix ? .rgb888 : .rgb565))
    }

    /// Compatibility export for the legacy RGB565 wire format. Device uploads use the driver's encoder.
    public func encoded() throws -> [UInt8] {
        let processed = try OledFrameProcessor.process(frames, recipe: recipe ?? .init(),
                                                       width: width, height: height, format: .rgb565)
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

    static func previewImage(_ frame: OledFrame, width: Int, height: Int) throws -> CGImage {
        guard width > 0, height > 0, width <= Int.max / 4 / height, frame.rgba.count == width * height * 4,
              let provider = CGDataProvider(data: Data(frame.rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { throw OledMediaError.invalidImage }
        return image
    }
}

public struct OledMediaDecoder: Sendable {
    public init() {}

    private struct Target {
        let width: Int
        let height: Int
        let kind: DisplayAssetKind
        let crop: OledCropMode
        let sampling: PixelSamplingMode
        let cap: Int
        let delay: Int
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
                                                   delay: max(10, min(Int(UInt16.max), targetSpec.minFrameMs))))
    }

    private func decode(_ url: URL, target: Target) async throws -> OledAsset {
        let frames: [OledFrame]
        if ["mp4", "m4v", "mov", "webm"].contains(url.pathExtension.lowercased()) {
            frames = try await videoFrames(url, target: target)
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw OledMediaError.unsupportedFile
            }
            frames = try imageFrames(source, target: target)
        }
        return OledAsset(name: url.deletingPathExtension().lastPathComponent, frames: frames,
                         width: target.width, height: target.height, assetKind: target.kind)
    }

    private func imageFrames(_ source: CGImageSource, target: Target) throws -> [OledFrame] {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw OledMediaError.invalidImage }
        let outputCount = min(count, target.cap)
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        // Omitting the size limit preserves the oriented source pixels for explicit sampling.
        if target.sampling == .auto { options[kCGImageSourceThumbnailMaxPixelSize] = 2048 }
        var frames: [OledFrame] = []
        for outputIndex in 0..<outputCount {
            try Task.checkCancellation()
            let start = outputIndex * count / outputCount
            let end = (outputIndex + 1) * count / outputCount
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, start, options as CFDictionary) else {
                throw OledMediaError.invalidImage
            }
            var durationMs = 0.0
            for index in start..<end {
                if index.isMultiple(of: 32) { try Task.checkCancellation() }
                durationMs += imageDelayMs(source, index)
                if durationMs >= Double(UInt16.max) { break }
            }
            // The panel's minimum applies to a displayed frame, including any skipped source frames.
            let delay = max(target.delay, Int(min(Double(UInt16.max), durationMs).rounded()))
            frames.append(try frame(image, crop: target.crop, delay: delay, width: target.width,
                                    height: target.height, sampling: target.sampling))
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

    private func videoFrames(_ url: URL, target: Target) async throws -> [OledFrame] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
            throw OledMediaError.invalidVideo
        }
        let count = max(1, Int(min(Double(target.cap), (duration * 1000 / Double(target.delay)).rounded(.down))))
        let step = duration / Double(count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if target.sampling == .auto { generator.maximumSize = CGSize(width: 2048, height: 2048) }
        let interval = CMTime(seconds: min(1, step / 2), preferredTimescale: 60_000)
        generator.requestedTimeToleranceBefore = interval
        generator.requestedTimeToleranceAfter = interval
        var frames: [OledFrame] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: Double(index) * step, preferredTimescale: 60_000)
            let image = try await generator.image(at: time).image
            let delay = max(target.delay, Int(min(65_535, (step * 1000).rounded())))
            frames.append(try frame(image, crop: target.crop, delay: delay, width: target.width,
                                    height: target.height, sampling: target.sampling))
        }
        return frames
    }

    func frame(_ image: CGImage, crop: OledCropMode, delay: Int, width: Int = OledEncoder.width,
               height: Int = OledEncoder.height, sampling: PixelSamplingMode = .auto) throws -> OledFrame {
        guard width > 0, height > 0, width <= Int.max / 4 / height else { throw OledMediaError.invalidImage }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let xScale = bounds.width / CGFloat(image.width)
        let yScale = bounds.height / CGFloat(image.height)
        let scale = crop == .cover ? max(xScale, yScale) : min(xScale, yScale)
        let size = crop == .stretch ? bounds.size : CGSize(width: CGFloat(image.width) * scale,
                                                            height: CGFloat(image.height) * scale)
        let target = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                            width: size.width, height: size.height)
        if sampling == .areaAverage, image.width != width || image.height != height {
            // Decode the source once, then integrate each cell's exact footprint including fractional edges.
            let source = try frame(image, crop: .stretch, delay: delay,
                                   width: image.width, height: image.height, sampling: .nearest)
            return try areaAverage(source, sourceWidth: image.width, sourceHeight: image.height,
                                   target: target, width: width, height: height)
        }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw OledMediaError.invalidImage
            }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(bounds)
            context.interpolationQuality = sampling == .auto ? .high : .none
            context.draw(image, in: target)
        }
        return OledFrame(rgba: rgba, delayMs: delay)
    }

    private func areaAverage(_ source: OledFrame, sourceWidth: Int, sourceHeight: Int,
                             target: CGRect, width: Int, height: Int) throws -> OledFrame {
        let dx = Double(sourceWidth) / target.width
        let dy = Double(sourceHeight) / target.height
        let area = dx * dy
        var result = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            try Task.checkCancellation()
            let top = (Double(y) - target.minY) * dy
            let bottom = top + dy
            for x in 0..<width {
                let left = (Double(x) - target.minX) * dx
                let right = left + dx
                var sum = SIMD3<Double>.zero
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
                            sum += color * (overlapX * overlapY)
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
