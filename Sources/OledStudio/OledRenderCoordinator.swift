import CoreGraphics
import CryptoKit
import Foundation
import KeyboardKit

private struct FrameKey: Hashable, Encodable, Sendable {
    let assetID: String
    let assetKind: DisplayAssetKind
    let displayKind: DisplayKind
    let pixelFormat: DisplayPixelFormat
    let revision: UInt64
    let index: Int
    let width: Int
    let height: Int
    let recipe: OledRecipe

    init(_ asset: OledAssetSummary, index: Int, spec: OledSpec) {
        assetID = asset.id
        assetKind = asset.assetKind
        displayKind = spec.kind
        pixelFormat = spec.pixelFormat
        revision = asset.contentRevision
        self.index = index
        width = spec.width
        height = spec.height
        // Exclude only playback settings so new pixel adjustments participate by default.
        var pixelRecipe = asset.recipe
        pixelRecipe.trimStart = 0
        pixelRecipe.trimEnd = .max
        pixelRecipe.fpsOverride = nil
        pixelRecipe.targetFPS = nil
        pixelRecipe.playbackSpeed = 1
        self.recipe = pixelRecipe
    }
}

/// A single derived RGBA frame per saved asset, capped independently of the source video.
/// The original poster.png is ungraded, untrimmed and may have the wrong dimensions.
private struct PosterRecord {
    let size: Int
    private let signature: Data

    init?(_ key: FrameKey) {
        let limit = 512 * 1024
        // Generated originals have no on-disk asset directory.
        guard key.revision > 1, key.height > 0, key.width > 0, key.width <= limit / 4 / key.height else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let encoded = try? encoder.encode(key) else { return nil }
        // Bump this epoch if the framing, grading or quantization algorithms change.
        signature = Data("luthier.rendered-poster.v1:".utf8) + encoded
        size = key.width * key.height * 4
    }

    private func checksum(_ pixels: Data) -> Data {
        var hash = SHA256()
        hash.update(data: signature)
        hash.update(data: pixels)
        return Data(hash.finalize())
    }

    func restore(_ bytes: Data) -> [UInt8]? {
        guard bytes.count == size + SHA256.Digest.byteCount else { return nil }
        let pixels = bytes.suffix(size)
        guard checksum(pixels) == bytes.prefix(SHA256.Digest.byteCount) else { return nil }
        return Array(pixels)
    }

    func encode(_ pixels: [UInt8]) -> Data {
        let data = Data(pixels)
        return checksum(data) + data
    }
}

public struct RenderedFrame: Sendable {
    public let image: CGImage
    public let delayMs: Int
}

private struct FrameCache {
    let budget: Int
    private var entries: [FrameKey: (frame: RenderedFrame, stamp: UInt64)] = [:]
    private var bytes = 0
    private var stamp: UInt64 = 0

    init(budget: Int) { self.budget = budget }

    mutating func lookup(_ key: FrameKey) -> RenderedFrame? {
        guard let hit = entries[key] else { return nil }
        stamp &+= 1
        entries[key]?.stamp = stamp
        return hit.frame
    }

    mutating func insert(_ frame: RenderedFrame, for key: FrameKey) {
        let cost = frame.image.bytesPerRow * frame.image.height
        guard cost <= budget, entries[key] == nil else { return }
        while bytes + cost > budget, let oldest = entries.min(by: { $0.value.stamp < $1.value.stamp }) {
            entries.removeValue(forKey: oldest.key)
            bytes -= oldest.value.frame.image.bytesPerRow * oldest.value.frame.image.height
        }
        stamp &+= 1
        entries[key] = (frame, stamp)
        bytes += cost
    }
}

public actor OledRenderCoordinator {
    private let repository: OledAssetRepository
    private var cache: FrameCache
    public private(set) var renderCount = 0

    public init(repository: OledAssetRepository, budget: Int = 48 * 1024 * 1024) {
        self.repository = repository
        cache = FrameCache(budget: budget)
    }

    public func frame(_ asset: OledAssetSummary, index: Int, spec: OledSpec) async throws -> RenderedFrame {
        try await renderedFrame(asset, index: index, spec: spec, poster: false)
    }

    fileprivate func renderedFrame(_ asset: OledAssetSummary, index: Int, spec: OledSpec,
                                   poster: Bool) async throws -> RenderedFrame {
        try Task.checkCancellation()
        let key = FrameKey(asset, index: index, spec: spec)
        if let hit = cache.lookup(key) { return hit }
        let record = poster ? PosterRecord(key) : nil
        if let record, let bytes = try? await repository.readRenderedPoster(
            asset, byteCount: record.size + SHA256.Digest.byteCount
        ) {
            try Task.checkCancellation()
            if let hit = cache.lookup(key) { return hit }
            if let pixels = record.restore(bytes), asset.frameDelays.indices.contains(index),
               let image = try? OledAsset.previewImage(.init(rgba: pixels), spec: spec) {
                let rendered = RenderedFrame(image: image, delayMs: asset.frameDelays[index])
                cache.insert(rendered, for: key)
                return rendered
            }
        }
        try Task.checkCancellation()
        let raw = try await repository.frame(assetID: asset.id, index: index, revision: asset.contentRevision,
                                             spec: spec, recipe: asset.recipe)
        try Task.checkCancellation()
        if let hit = cache.lookup(key) { return hit }
        let pixels = try OledFrameProcessor.pixels(raw.rgba, width: spec.width, height: spec.height,
                                                   recipe: asset.recipe, format: spec.pixelFormat)
        let image = try OledAsset.previewImage(.init(rgba: pixels), spec: spec)
        let rendered = RenderedFrame(image: image, delayMs: raw.delayMs)
        renderCount += 1
        cache.insert(rendered, for: key)
        if let record, !Task.isCancelled {
            // Saving an optional preview must never fail the import, edit or preview.
            try? await repository.writeRenderedPoster(record.encode(pixels), for: asset)
        }
        return rendered
    }

    public func prefetch(_ asset: OledAssetSummary, after index: Int, spec: OledSpec) async {
        let steps = asset.timeline(for: spec)
        guard steps.count > 1 else { return }
        let position = steps.lastIndex { $0.sourceIndex <= index } ?? 0
        for offset in 1...min(6, steps.count - 1) {
            if Task.isCancelled { return }
            let next = steps[(position + offset) % steps.count].sourceIndex
            _ = try? await frame(asset, index: next, spec: spec)
            await Task.yield()
        }
    }
}

public actor PosterCache {
    private let renderer: OledRenderCoordinator

    public init(repository: OledAssetRepository) {
        renderer = OledRenderCoordinator(repository: repository, budget: 8 * 1024 * 1024)
    }

    public func poster(_ asset: OledAssetSummary, spec: OledSpec) async throws -> CGImage {
        guard let first = asset.recipe.frameRange(count: asset.frameCount)?.lowerBound else {
            throw OledMediaError.invalidAsset
        }
        return try await renderer.renderedFrame(asset, index: first, spec: spec, poster: true).image
    }

    package var renderCount: Int { get async { await renderer.renderCount } }

    /// Warm the import batch incrementally off the UI actor. Existing libraries fill on demand.
    package func prewarm(_ assets: [OledAssetSummary], spec: OledSpec) async {
        let kind: DisplayAssetKind = spec.kind == .dotMatrix ? .pixelMatrix : .rasterMedia
        for asset in assets where asset.assetKind == kind {
            guard !Task.isCancelled else { return }
            _ = try? await poster(asset, spec: spec)
            await Task.yield()
        }
    }
}
