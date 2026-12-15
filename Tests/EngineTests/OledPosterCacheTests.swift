import CoreGraphics
import Foundation
import KeyboardKit
import OledStudio
import Testing

struct OledPosterCacheTests {
    private let spec = DisplaySpec(width: 2, height: 1, maxFrames: 180, minFrameMs: 40, pixelFormat: .rgb888)

    private func clip(_ name: String) -> OledAsset {
        let frames = (0..<90).map { step in
            OledFrame(rgba: [UInt8(step), 30, 80, 255, 250, 70, 40, 255])
        }
        return OledAsset(name: name, frames: frames, recipe: .init(trimStart: 5, brightness: 0.8),
                         width: 2, height: 1)
    }

    @Test func prewarmOnlyRendersOneFramePerClipAndReopensWithNoRendering() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OledAssetRepository(directory: directory)
        var batch = [OledAssetSummary]()
        for i in 0..<12 { batch.append(try await library.save(clip("clip-\(i)"))) }
        let cache = PosterCache(repository: library)
        await cache.prewarm(batch, spec: spec)
        #expect(await cache.renderCount == batch.count)

        // A new library and cache discard all RAM hits. Recreating a view must not re-render either.
        let reopened = PosterCache(repository: OledAssetRepository(directory: directory))
        for asset in batch {
            let old = try await cache.poster(asset, spec: spec)
            let disk = try await reopened.poster(asset, spec: spec)
            let warm = try await reopened.poster(asset, spec: spec)
            #expect(try #require(old.dataProvider?.data) as Data == #require(disk.dataProvider?.data) as Data)
            #expect(warm === disk)
        }
        #expect(await reopened.renderCount == 0)
        #expect(await cache.renderCount == batch.count)
    }

    @Test func persistentHitRequiresSameEditedFrameAndDisplayButNotPlaybackTiming() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OledAssetRepository(directory: directory)
        var asset = try await library.save(clip("edits"))
        _ = try await PosterCache(repository: library).poster(asset, spec: spec)

        func verify(_ summary: OledAssetSummary, _ display: DisplaySpec, renders: Int) async throws {
            let cold = PosterCache(repository: library)
            let image = try await cold.poster(summary, spec: display)
            let renderer = OledRenderCoordinator(repository: library)
            let expected = try await renderer.frame(summary, index: summary.recipe.trimStart, spec: display)
            #expect(try #require(image.dataProvider?.data) as Data == #require(expected.image.dataProvider?.data) as Data)
            #expect(await cold.renderCount == renders)
        }

        asset.recipe.playbackSpeed = 2
        asset = try await library.saveRecipe(asset.recipe, for: asset.id)
        try await verify(asset, spec, renders: 0)
        asset.recipe.trimStart = 7
        try await verify(asset, spec, renders: 1)
        asset.recipe.temperature = 1
        try await verify(asset, spec, renders: 1)
        asset.recipe.flipHorizontal = true
        try await verify(asset, spec, renders: 1)
        var other = spec
        other.pixelFormat = .rgb565
        try await verify(asset, other, renders: 1)
        try await verify(asset, other, renders: 0)
        other.width = 1
        try await verify(asset, other, renders: 1)
    }

    @Test func replacedClipCannotReviveAnOlderRevisionOfItsPoster() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OledAssetRepository(directory: directory)
        let original = clip("version")
        let asset = try await library.save(original)
        let file = directory.appendingPathComponent(asset.id).appendingPathComponent(".rendered-poster")
        _ = try await PosterCache(repository: library).poster(asset, spec: spec)
        let old = try Data(contentsOf: file)
        try await library.delete(id: asset.id)
        let renewed = try await library.save(original)
        #expect(renewed.contentRevision != asset.contentRevision)
        try old.write(to: file)
        let cache = PosterCache(repository: library)
        _ = try await cache.poster(renewed, spec: spec)
        #expect(await cache.renderCount == 1)
        #expect(try Data(contentsOf: file) != old)
    }

    @Test func corruptedOrMissingSidecarFallsBackAndNeverSurvivesDeletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OledAssetRepository(directory: directory)
        let asset = try await library.save(clip("repair"))
        let file = directory.appendingPathComponent(asset.id).appendingPathComponent(".rendered-poster")
        _ = try await PosterCache(repository: library).poster(asset, spec: spec)
        let pristine = try Data(contentsOf: file)
        var corrupt = pristine
        corrupt[corrupt.count - 1] ^= 1
        for bad in [corrupt, Data(), Data(repeating: 0, count: 1_000_000)] {
            try bad.write(to: file)
            let cold = PosterCache(repository: library)
            _ = try await cold.poster(asset, spec: spec)
            #expect(await cold.renderCount == 1)
            #expect(try Data(contentsOf: file) == pristine)
        }
        try await library.delete(id: asset.id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await PosterCache(repository: library).prewarm([asset], spec: spec)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    }
}
