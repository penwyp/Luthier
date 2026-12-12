import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import KeyboardKit

public enum OledCropMode: String, CaseIterable, Sendable {
    case cover, contain, stretch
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

    public init(id: String = UUID().uuidString, name: String, frames: [OledFrame], recipe: OledRecipe? = nil) {
        self.id = id
        self.name = name
        self.frames = frames
        self.recipe = recipe
    }

    public var animation: OledAnimation { OledAnimation(frames: frames) }

    public func processedAnimation(spec: OledSpec? = nil) throws -> OledAnimation {
        try OledFrameProcessor.process(frames, recipe: recipe ?? OledRecipe(),
                                       width: spec?.width ?? OledEncoder.width,
                                       height: spec?.height ?? OledEncoder.height,
                                       minFrameMs: spec?.minFrameMs ?? OledEncoder.minDelayMs)
    }

    public func encoded() throws -> [UInt8] { try OledEncoder.encode(processedAnimation()) }

    public func previewFrames(spec: OledSpec? = nil) throws -> [CGImage] {
        try processedAnimation(spec: spec).frames.map { try Self.previewImage($0, spec: spec) }
    }

    public static func previewImage(_ frame: OledFrame, spec: OledSpec? = nil) throws -> CGImage {
        let width = spec?.width ?? OledEncoder.width
        let height = spec?.height ?? OledEncoder.height
        guard let provider = CGDataProvider(data: Data(frame.rgba) as CFData),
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

    public func decode(_ url: URL, crop: OledCropMode = .cover, maxFrames: Int = OledEncoder.maxFrames,
                       minFrameDelayMs: Int = OledEncoder.minDelayMs) async throws -> OledAsset {
        let cap = max(1, min(OledEncoder.maxFrames, maxFrames))
        let delay = max(OledEncoder.minDelayMs, min(Int(UInt16.max), minFrameDelayMs))
        let frames: [OledFrame]
        if ["mp4", "m4v", "mov", "webm"].contains(url.pathExtension.lowercased()) {
            frames = try await videoFrames(url, crop: crop, cap: cap, delay: delay)
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw OledMediaError.unsupportedFile
            }
            frames = try imageFrames(source, crop: crop, cap: cap, delay: delay)
        }
        return OledAsset(name: url.deletingPathExtension().lastPathComponent, frames: frames)
    }

    private func imageFrames(_ source: CGImageSource, crop: OledCropMode, cap: Int, delay: Int) throws -> [OledFrame] {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw OledMediaError.invalidImage }
        let outputCount = min(count, cap)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ] as CFDictionary
        var frames: [OledFrame] = []
        for outputIndex in 0..<outputCount {
            try Task.checkCancellation()
            let start = outputIndex * count / outputCount
            let end = (outputIndex + 1) * count / outputCount
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, start, options) else {
                throw OledMediaError.invalidImage
            }
            var duration = 0
            for index in start..<end {
                if index.isMultiple(of: 32) { try Task.checkCancellation() }
                duration = min(Int(UInt16.max), duration + imageDelay(source, index, minimum: delay))
                if duration == Int(UInt16.max) { break }
            }
            frames.append(try frame(image, crop: crop, delay: duration))
        }
        return frames
    }

    private func imageDelay(_ source: CGImageSource, _ index: Int, minimum: Int) -> Int {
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
            return min(Int(UInt16.max), max(minimum, Int(min(65.535, seconds) * 1000 + 0.5)))
        }
        return max(minimum, 100)
    }

    private func videoFrames(_ url: URL, crop: OledCropMode, cap: Int, delay: Int) async throws -> [OledFrame] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
            throw OledMediaError.invalidVideo
        }
        let count = max(1, Int(min(Double(cap), (duration * 1000 / Double(delay)).rounded(.down))))
        let step = duration / Double(count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2048, height: 2048)
        let interval = CMTime(seconds: min(1, step / 2), preferredTimescale: 60_000)
        generator.requestedTimeToleranceBefore = interval
        generator.requestedTimeToleranceAfter = interval
        var frames: [OledFrame] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let time = CMTime(seconds: Double(index) * step, preferredTimescale: 60_000)
            let image = try await generator.image(at: time).image
            frames.append(try frame(image, crop: crop, delay: max(delay, Int(min(65_535, (step * 1000).rounded())))))
        }
        return frames
    }

    func frame(_ image: CGImage, crop: OledCropMode, delay: Int, width: Int = OledEncoder.width,
               height: Int = OledEncoder.height) throws -> OledFrame {
        guard width > 0, height > 0, width <= Int.max / 4 / height else { throw OledMediaError.invalidImage }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let xScale = bounds.width / CGFloat(image.width)
        let yScale = bounds.height / CGFloat(image.height)
        let scale = crop == .cover ? max(xScale, yScale) : min(xScale, yScale)
        let size = crop == .stretch ? bounds.size : CGSize(width: CGFloat(image.width) * scale,
                                                            height: CGFloat(image.height) * scale)
        let target = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                            width: size.width, height: size.height)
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
            context.interpolationQuality = .high
            context.draw(image, in: target)
        }
        return OledFrame(rgba: rgba, delayMs: delay)
    }
}
