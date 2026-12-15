import Foundation
import ImageIO
import KeyboardKit
import OledStudio
import Testing
import UniformTypeIdentifiers

struct OledAssetExchangeTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let spec = OledSpec(width: 2, height: 1, maxFrames: 3, minFrameMs: 40, pixelFormat: .rgb888)
    private let frames = [
        OledFrame(rgba: [0, 0, 0, 0, 0, 0, 0, 255], delayMs: 50),
        OledFrame(rgba: [200, 0, 0, 255, 0, 160, 0, 255], delayMs: 20),
        OledFrame(rgba: [0, 0, 240, 255, 0, 0, 0, 255], delayMs: 170)
    ]

    @Test func cancelledCoverReadDoesNotLoadAnAsset() async throws {
        let repository = OledAssetRepository(directory: root)
        let screen = spec
        let retired = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await repository.frame(assetID: "unavailable", index: 0, revision: 2, spec: screen)
        }
        await #expect(throws: CancellationError.self) { try await retired.value }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func packageReusesMatchingUserAssetsAndPreservesUntrimmedSources() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OledAssetRepository(directory: root)
        let recipe = OledRecipe(trimStart: 1, trimEnd: 2, fpsOverride: 10, brightness: 0.8, contrast: 1.4, dither: true,
                                saturation: 1.3, gamma: 0.9, temperature: 0.2, sharpen: 0.4, cropFit: .contain,
                                zoom: 1.3, panX: 0.2, panY: -0.1, rotationQuarterTurns: 3, flipHorizontal: true,
                                background: RGB(30, 40, 50))
        let matrix = try await repository.savePixelFrames(id: UUID().uuidString, name: "像素动画", width: 2, height: 1,
                                                          frames: frames, recipe: recipe)
        let raster = try #require(OledAssetRepository.builtIns.first)
        let url = root.appendingPathComponent("library").appendingPathExtension(OledAssetExchange.packageExtension)
        try await repository.exportPackage([matrix, raster], to: url)
        let package = try JSONDecoder().decode(OledAssetExchange.self, from: Data(contentsOf: url))
        #expect(package.version == 1)
        let compressed = try #require(package.assets.first).rgbaLZFSE
        let source = try (compressed as NSData).decompressed(using: .lzfse) as Data
        #expect(source == Data(frames.flatMap(\.rgba)))

        let imported = try await repository.importPackage(from: url)
        try #require(imported.count == 2)
        #expect(imported.map(\.name) == [matrix.name, raster.name])
        #expect(imported.map(\.assetKind) == [.pixelMatrix, .rasterMedia])
        #expect(imported[0].width == 2 && imported[0].height == 1)
        #expect(imported[0].recipe == recipe)
        #expect(imported[0].id == matrix.id && imported[1].id != raster.id)
        #expect(imported.allSatisfy { UUID(uuidString: $0.id) != nil })
        let restored = OledAssetRepository(directory: root)
        #expect(try await restored.frames(assetID: imported[0].id) == frames)
        let original = try await repository.frames(assetID: raster.id)
        #expect(try await restored.frames(assetID: imported[1].id) == original)
        try await repository.exportPackage([matrix], to: url)
        let single = try await repository.importPackage(from: url)
        #expect(single == [matrix])
    }

    @Test func portablePairsPreserveOrderAndRemapDeduplicatedAssetIDs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = OledAssetRepository(directory: root.appendingPathComponent("source"))
        let destination = OledAssetRepository(directory: root.appendingPathComponent("destination"))
        let a = OledAsset(name: "Series-A", frames: frames, width: 2, height: 1)
        let b = OledAsset(name: "Series-B", frames: frames, recipe: .init(brightness: 0.8), width: 2, height: 1)
        let left = try await source.save(a)
        let right = try await source.save(b)
        let known = try await destination.importAsset(.init(name: "Existing", frames: frames, width: 2, height: 1))
        let url = root.appendingPathComponent("pair.luthier-oled")
        try await source.exportPackage([left, right], pairs: [.init(name: "Series", a: 0, b: 1)], to: url)
        let manifest = try JSONDecoder().decode(OledAssetExchange.self, from: Data(contentsOf: url))
        #expect(manifest.version == 2)
        let imported = try await destination.importMatrixPackage(from: url)
        let pair = try #require(imported.pairs.first)
        #expect(pair.name == "Series")
        #expect(imported.items[pair.a].asset.id == known.asset.id)
        #expect(imported.items[pair.b].asset.recipe == right.recipe)
        #expect(imported.items[pair.b].asset.id != right.id)
        let repeated = try await destination.importMatrixPackage(from: url)
        #expect(repeated.items.allSatisfy { !$0.inserted })
        let before = try await destination.summaries()
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["pairs"] = [["name": "Broken", "a": 0, "b": 42]]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        await #expect(throws: (any Error).self) { try await destination.importMatrixPackage(from: url) }
        #expect(try await destination.summaries() == before)
    }

    @Test func reimportRespectsTimingAndTheCurrentSavedRecipe() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = OledAssetRepository(directory: root)
        let first = try await library.importAsset(.init(name: "原图", frames: frames, width: 2, height: 1))
        let recipe = OledRecipe(brightness: 0.8)
        try await library.saveRecipe(recipe, for: first.asset.id)
        let original = OledAsset(name: "改名", frames: frames, width: 2, height: 1)
        let next = try await library.importAsset(original)
        #expect(next.inserted && next.asset.id != first.asset.id)
        let restored = OledAssetRepository(directory: root)
        let match = try await restored.importAsset(.init(name: "调色", frames: frames, recipe: recipe, width: 2, height: 1))
        #expect(!match.inserted && match.asset.id == first.asset.id)
        var changed = frames
        changed[1] = .init(rgba: frames[1].rgba, delayMs: 21)
        let timed = try await restored.importAsset(.init(name: "改名", frames: changed, width: 2, height: 1))
        #expect(timed.inserted)
    }

    @Test func malformedPackageDoesNotLeavePartialImports() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OledAssetRepository(directory: root)
        let asset = try await repository.save(.init(name: "Source", frames: frames, width: 2, height: 1))
        let url = root.appendingPathComponent("bad.luthier-oled")
        let before = try await repository.summaries()
        try await repository.exportPackage([asset], to: url)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entry = try #require((json["assets"] as? [[String: Any]])?.first)
        for width in [1, 3, Int.max] {
            var bad = entry
            bad["width"] = width
            var fresh = entry
            fresh["delays"] = [50, 21, 170]
            let malformed: [String: Any] = ["version": 1, "assets": [entry, fresh, fresh, bad]]
            try JSONSerialization.data(withJSONObject: malformed).write(to: url)
            await #expect(throws: OledMediaError.self) { try await repository.importPackage(from: url) }
            #expect(try await repository.summaries() == before)
        }
    }

    @Test func trimmedStillExportsGradedNearestNeighborPNG() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OledAssetRepository(directory: root)
        let recipe = OledRecipe(trimStart: 1, trimEnd: 1, brightness: 0.5, flipHorizontal: true)
        let asset = try await repository.save(.init(name: "Still", frames: frames, recipe: recipe, width: 2, height: 1))
        #expect(asset.mediaFileExtension == "png")
        let url = root.appendingPathComponent("still.png")
        try await repository.exportMedia(asset, spec: spec, scale: 2, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 4 && image.height == 2)
        let decoded = try await OledMediaDecoder().decode(url, targetSpec: .init(width: 4, height: 2, maxFrames: 1,
                                                                                 minFrameMs: 40, pixelFormat: .rgb888))
        let row: [UInt8] = [0, 80, 0, 255, 0, 80, 0, 255, 100, 0, 0, 255, 100, 0, 0, 255]
        #expect(decoded.frames.first?.rgba == row + row)
    }

    @Test func animatedGIFUsesTrimPlaybackTimingAndInfiniteLoop() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OledAssetRepository(directory: root)
        let recipe = OledRecipe(trimStart: 1, trimEnd: 2)
        var asset = try await repository.save(.init(name: "Clip", frames: frames, recipe: recipe, width: 2, height: 1))
        #expect(asset.mediaFileExtension == "gif")
        let url = root.appendingPathComponent("clip.gif")
        try await repository.exportMedia(asset, spec: spec, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.gif.identifier)
        #expect(CGImageSourceGetCount(source) == 2)
        let metadata = try #require(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
        let gif = try #require(metadata[kCGImagePropertyGIFDictionary] as? [CFString: Any])
        #expect(gif[kCGImagePropertyGIFLoopCount] as? Int == 0)
        var readback = spec
        readback.minFrameMs = 10
        let animation = try await OledMediaDecoder().decode(url, targetSpec: readback)
        #expect(animation.frames.map(\.delayMs) == [40, 170])
        asset.recipe.fpsOverride = 10
        try await repository.exportMedia(asset, spec: spec, to: url)
        let retimed = try await OledMediaDecoder().decode(url, targetSpec: spec)
        #expect(retimed.frames.map(\.delayMs) == [100, 100])
    }
}
