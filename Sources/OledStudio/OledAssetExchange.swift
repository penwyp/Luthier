import Compression
import CoreGraphics
import Foundation
import ImageIO
import KeyboardKit
import UniformTypeIdentifiers

private enum ExchangeError: LocalizedError {
    case invalidPackage, unsupportedVersion(Int), encodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidPackage: "无法读取此素材包，文件内容不完整或格式有误"
        case let .unsupportedVersion(version): "不支持版本 \(version) 的素材包"
        case .encodingFailed: "无法生成图片或动画文件"
        }
    }
}

/// A portable snapshot. Repository identifiers and upload receipts stay local.
public struct OledAssetExchange: Codable, Sendable {
    public static let packageExtension = "luthier-oled"
    fileprivate static let currentVersion = 2
    public let version: Int
    public let assets: [Asset]
    /// Package-local indexes, never library identifiers or device receipts.
    package let pairs: [Pair]?

    package struct Pair: Codable, Equatable, Sendable {
        package let name: String
        package let a: Int
        package let b: Int

        package init(name: String, a: Int, b: Int) {
            self.name = name
            self.a = a
            self.b = b
        }
    }

    fileprivate func validatePairs() throws {
        for pair in pairs ?? [] {
            guard !pair.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  assets.indices.contains(pair.a), assets.indices.contains(pair.b),
                  assets[pair.a].assetKind == .rasterMedia, assets[pair.b].assetKind == .rasterMedia else {
                throw ExchangeError.invalidPackage
            }
        }
    }

    public struct Asset: Codable, Sendable {
        public let name: String
        public let width: Int
        public let height: Int
        public let assetKind: DisplayAssetKind
        public let delays: [Int]
        public let recipe: OledRecipe
        /// One LZFSE stream of row-major source frames, base64 encoded by JSONEncoder.
        public let rgbaLZFSE: Data

        fileprivate static func byteCount(width: Int, height: Int, frames: Int) throws -> Int {
            // Bound each expansion before allocating, even for untrusted package metadata.
            let limit = 256 * 1024 * 1024
            guard (1...600).contains(frames), width > 0, height > 0,
                  width <= limit / height / frames / 4 else { throw OledMediaError.invalidAsset }
            return width * height * frames * 4
        }

        fileprivate func unpack() throws -> OledAsset {
            let size = try Self.byteCount(width: width, height: height, frames: delays.count)
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  delays.allSatisfy({ (10...Int(UInt16.max)).contains($0) }),
                  !rgbaLZFSE.isEmpty else { throw OledMediaError.invalidAsset }
            // A full destination can mean truncation. Reserve one extra byte to detect it.
            var rgba = [UInt8](repeating: 0, count: size + 1)
            let actual = try rgbaLZFSE.withUnsafeBytes { bytes in
                guard let source = bytes.bindMemory(to: UInt8.self).baseAddress else { throw OledMediaError.invalidAsset }
                return compression_decode_buffer(&rgba, size + 1, source, bytes.count, nil, COMPRESSION_LZFSE)
            }
            guard actual == size else { throw OledMediaError.invalidAsset }
            let stride = width * height * 4
            let frames = try delays.enumerated().map { index, delay in
                try Task.checkCancellation()
                return OledFrame(rgba: Array(rgba[(index * stride)..<((index + 1) * stride)]), delayMs: delay)
            }
            return OledAsset(name: name, frames: frames, recipe: recipe, width: width, height: height, assetKind: assetKind)
        }
    }
}

public extension OledAssetSummary {
    var mediaFileExtension: String {
        (recipe.frameRange(count: frameCount)?.count ?? 0) > 1 ? "gif" : "png"
    }
}

public extension OledAssetRepository {
    func exportPackage(_ assets: [OledAssetSummary], to url: URL) throws {
        try exportPackage(assets, pairs: [], to: url)
    }

    package func exportPackage(_ assets: [OledAssetSummary], pairs: [OledAssetExchange.Pair], to url: URL) throws {
        guard !assets.isEmpty else { throw OledMediaError.invalidAsset }
        let entries = try assets.map { asset -> OledAssetExchange.Asset in
            try Task.checkCancellation()
            let size = try OledAssetExchange.Asset.byteCount(width: asset.width, height: asset.height, frames: asset.frameCount)
            var rgba = Data(capacity: size)
            var delays = [Int]()
            for index in 0..<asset.frameCount {
                try Task.checkCancellation()
                let original = try frame(assetID: asset.id, index: index, revision: asset.contentRevision)
                rgba.append(contentsOf: original.rgba)
                delays.append(original.delayMs)
            }
            guard rgba.count == size else { throw OledMediaError.invalidAsset }
            let compressed = try (rgba as NSData).compressed(using: .lzfse) as Data
            return .init(name: asset.name, width: asset.width, height: asset.height, assetKind: asset.assetKind,
                         delays: delays, recipe: asset.recipe, rgbaLZFSE: compressed)
        }
        let package = OledAssetExchange(version: pairs.isEmpty ? 1 : OledAssetExchange.currentVersion,
                                        assets: entries, pairs: pairs.isEmpty ? nil : pairs)
        try package.validatePairs()
        let data = try JSONEncoder().encode(package)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    @discardableResult
    func importPackage(from url: URL) throws -> [OledAssetSummary] {
        try importPackageItems(from: url).map(\.asset)
    }

    package func importPackageItems(from url: URL) throws -> [OledImportItem] {
        try importMatrixPackage(from: url).items
    }

    package func importMatrixPackage(from url: URL) throws -> (items: [OledImportItem], pairs: [OledAssetExchange.Pair]) {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let package = try? JSONDecoder().decode(OledAssetExchange.self, from: data), !package.assets.isEmpty else {
            throw ExchangeError.invalidPackage
        }
        guard (1...OledAssetExchange.currentVersion).contains(package.version) else {
            throw ExchangeError.unsupportedVersion(package.version)
        }
        try package.validatePairs()
        var imported = [OledImportItem]()
        do {
            for entry in package.assets {
                try Task.checkCancellation()
                imported.append(try importAsset(entry.unpack()))
            }
            return (imported, package.pairs ?? [])
        } catch {
            // Unpack one asset at a time. Roll back only the fresh IDs created by this import.
            for item in imported where item.inserted { try? delete(id: item.asset.id) }
            throw error
        }
    }

    func exportMedia(_ asset: OledAssetSummary, spec: OledSpec, scale: Int = 1, to url: URL) async throws {
        let steps = asset.timeline(for: spec)
        guard (1...2).contains(scale), !steps.isEmpty else {
            throw OledMediaError.invalidAsset
        }
        let type: UTType = steps.count > 1 ? .gif : .png
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, type.identifier as CFString, steps.count, nil) else {
            throw ExchangeError.encodingFailed
        }
        if type == .gif {
            let loop = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
            CGImageDestinationSetProperties(writer, loop as CFDictionary)
        }
        let renderer = OledRenderCoordinator(repository: self, budget: 0)
        var elapsedMs = 0
        for step in steps {
            let rendered = try await renderer.frame(asset, index: step.sourceIndex, spec: spec)
            let image = try rendered.scaledImage(scale)
            var properties: CFDictionary?
            if type == .gif {
                // GIF stores centiseconds. Round cumulative boundaries to avoid per-frame drift.
                let start = (elapsedMs + 5) / 10
                elapsedMs += step.delayMs
                let delay = Double((elapsedMs + 5) / 10 - start) / 100
                let timing = [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]
                properties = [kCGImagePropertyGIFDictionary: timing] as CFDictionary
            }
            CGImageDestinationAddImage(writer, image, properties)
        }
        guard CGImageDestinationFinalize(writer) else { throw ExchangeError.encodingFailed }
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }
}

private extension RenderedFrame {
    func scaledImage(_ scale: Int) throws -> CGImage {
        if scale == 1 { return image }
        let width = image.width * scale
        let height = image.height * scale
        let expanded = try OledMediaDecoder().frame(image, crop: .stretch, delay: delayMs, width: width,
                                                    height: height, sampling: .nearest)
        return try OledAsset.previewImage(expanded, width: width, height: height)
    }
}
