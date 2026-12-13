import CoreGraphics
import KeyboardKit

private struct FrameKey: Hashable {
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
        try Task.checkCancellation()
        let key = FrameKey(asset, index: index, spec: spec)
        if let hit = cache.lookup(key) { return hit }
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
        return try await renderer.frame(asset, index: first, spec: spec).image
    }
}
