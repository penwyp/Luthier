import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

struct OledRenderPipelineTests {
    private func spec() throws -> OledSpec {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return try #require(registry.load().templates.compactMap(\.oled).first)
    }

    @Test func legacyMigrationAndRecipeOnlyPersistence() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let spec = try spec()
        let bytes = Data(repeating: 128, count: spec.width * spec.height * 4)
        let id = UUID().uuidString
        let legacy: [String: Any] = [
            "id": id, "name": "Legacy",
            "frames": [["rgba": bytes.base64EncodedString(), "delayMs": 100],
                       ["rgba": bytes.base64EncodedString(), "delayMs": 120]]
        ]
        try JSONSerialization.data(withJSONObject: legacy).write(to: root.appendingPathComponent(id + ".json"))
        let repository = OledAssetRepository(directory: root)
        let snapshot = try await repository.load()
        #expect(snapshot.issues.isEmpty)
        let summary = try #require(snapshot.assets.first { $0.id == id })
        #expect(summary.frameCount == 2 && summary.durationMs == 220)
        #expect(try await repository.frame(assetID: id, index: 1).delayMs == 120)
        let folder = root.appendingPathComponent(id)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(files) == ["manifest.json", "frames.bin", "recipe.json", "poster.png"])
        let bin = folder.appendingPathComponent("frames.bin")
        let old = Date(timeIntervalSince1970: 12345)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: bin.path)
        let before = try FileManager.default.attributesOfItem(atPath: bin.path)
        let original = try Data(contentsOf: bin)
        let recipe = OledRecipe(trimStart: 1, brightness: 1.2)
        let saved = try await repository.saveRecipe(recipe, for: id)
        #expect(saved.contentRevision == summary.contentRevision)
        #expect(saved.recipeRevision == summary.recipeRevision + 1)
        let after = try FileManager.default.attributesOfItem(atPath: bin.path)
        let previousDate = try #require(before[.modificationDate] as? Date)
        let savedDate = try #require(after[.modificationDate] as? Date)
        #expect(previousDate == savedDate)
        #expect((before[.systemFileNumber] as? NSNumber) == (after[.systemFileNumber] as? NSNumber))
        #expect(try Data(contentsOf: bin) == original)
        #expect(try Data(contentsOf: folder.appendingPathComponent("recipe.json")).count < 512)
        let reopened = OledAssetRepository(directory: root)
        #expect(try await reopened.summaries().last == saved)
        #expect(try await reopened.poster(assetID: id, spec: spec).width == spec.width)
        await #expect(throws: OledMediaError.self) { try await reopened.frame(assetID: id, index: 2) }
    }

    @Test func renamePreservesPixelsAndUploadReceipt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OledAssetRepository(directory: root)
        let original = try #require(OledAssetRepository.builtIns.first)
        let saved = try await repository.saveRecipe(.init(contrast: 1.1), for: original.id)
        let frame = try await repository.frame(assetID: original.id, index: 0)
        try await repository.rename(original.id, to: "  新名称  ")
        let reopened = OledAssetRepository(directory: root)
        let summaries = try await reopened.summaries()
        let renamed = try #require(summaries.first { $0.id == original.id })
        #expect(renamed.name == "新名称")
        #expect(renamed.receipt == saved.receipt)
        #expect(renamed.recipe == saved.recipe)
        #expect(try await reopened.frame(assetID: original.id, index: 0).rgba == frame.rgba)
        await #expect(throws: OledMediaError.self) { try await repository.rename(original.id, to: " ") }
    }

    @Test func firstFramePrefetchAndTimingReuse() async throws {
        let spec = try spec()
        let repository = OledAssetRepository(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let cache = OledRenderCoordinator(repository: repository)
        var asset = try #require(OledAssetRepository.builtIns.first { $0.frameCount > 7 })
        let first = try await cache.frame(asset, index: 0, spec: spec)
        #expect(await cache.renderCount == 1)
        await cache.prefetch(asset, after: 0, spec: spec)
        #expect(await cache.renderCount == 7)
        asset.recipe.fpsOverride = 12
        asset.recipe.trimEnd = 5
        asset.recipeRevision += 1
        let same = try await cache.frame(asset, index: 0, spec: spec)
        #expect(first.image === same.image)
        asset.recipe.trimStart = 2
        _ = try await cache.frame(asset, index: 2, spec: spec)
        #expect(await cache.renderCount == 7)
        asset.recipe.brightness = 0.8
        _ = try await cache.frame(asset, index: 2, spec: spec)
        #expect(await cache.renderCount == 8)
        var smaller = spec
        smaller.width /= 2
        smaller.height /= 2
        let resized = try await cache.frame(asset, index: 2, spec: smaller)
        #expect(resized.image.width == smaller.width && resized.image.height == smaller.height)
        #expect(await cache.renderCount == 9)
        let small = OledRenderCoordinator(repository: repository, budget: spec.width * spec.height * 4 * 2)
        for index in [2,3,2,4,2,3] { _ = try await small.frame(asset, index: index, spec: spec) }
        #expect(await small.renderCount == 4)
    }

    @MainActor @Test func adjustmentKeepsPlayheadAndRendersOnlyCurrentFrame() async throws {
        let spec = try spec()
        let repository = OledAssetRepository(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let renderer = OledRenderCoordinator(repository: repository)
        let player = OledPreviewPlayer()
        let asset = try #require(OledAssetRepository.builtIns.first { $0.frameCount > 7 })
        player.adjust(.init(brightness: 1.05))
        await player.play(asset: asset, spec: spec, renderer: renderer)
        #expect(player.image != nil)
        player.seek(to: 5)
        player.adjust(.init(contrast: 0.7))
        await player.play(asset: asset, spec: spec, renderer: renderer)
        #expect(player.index == 5)
        #expect(await renderer.renderCount == 2)
    }

    @Test func lutAndDiffusionPreserveWirePixels() throws {
        let rgba: [UInt8] = (0..<256).flatMap { i -> [UInt8] in [UInt8(i), 192, 255, UInt8(i)] }
        let plain = try OledFrameProcessor.pixels(rgba, width: 16, height: 16, recipe: .init())
        #expect(plain == (try OledEncoder.quantizePreview(rgba: rgba, w: 16, h: 16)))
        for dither in [true, false] {
            let recipe = OledRecipe(brightness: 0.8, contrast: 1.2, dither: dither)
            let pixels = try OledFrameProcessor.pixels(rgba, width: 16, height: 16, recipe: recipe)
            let roundTrip = try OledEncoder.quantizePreview(rgba: pixels, w: 16, h: 16)
            #expect(roundTrip == pixels)
            #expect(pixels != plain)
        }
    }
}
