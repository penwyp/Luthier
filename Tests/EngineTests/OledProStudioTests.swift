import CoreGraphics
import Foundation
import ImageIO
import KeyboardKit
import OledStudio
import Testing
import UniformTypeIdentifiers

struct OledProStudioTests {
    private func gray(_ values: [UInt8]) -> OledFrame {
        OledFrame(rgba: values.flatMap { [$0, $0, $0, 255] }, delayMs: 75)
    }

    @Test func recipeDecodesOlderFilesAndResetsSectionsIndependently() throws {
        let old = #"{"trimStart":1,"trimEnd":5,"fpsOverride":8,"brightness":0.8,"contrast":1.1,"dither":true}"#
        let decoded = try JSONDecoder().decode(OledRecipe.self, from: Data(old.utf8))
        #expect(decoded == OledRecipe(trimStart: 1, trimEnd: 5, fpsOverride: 8,
                                      brightness: 0.8, contrast: 1.1, dither: true))
        #expect(try JSONDecoder().decode(OledRecipe.self, from: Data("{}".utf8)) == OledRecipe())
        var recipe = OledRecipe(trimStart: 1, trimEnd: 5, fpsOverride: 8, brightness: 0.1, contrast: 2,
                                dither: true, saturation: 4, gamma: 0.3, temperature: 3, sharpen: 1.5,
                                cropFit: .contain, zoom: 5, panX: -2, panY: 3, rotationQuarterTurns: -1,
                                flipHorizontal: true, background: RGB(1, 2, 3))
        #expect(recipe.brightness == 0.5 && recipe.contrast == 1.8 && recipe.saturation == 2)
        #expect(recipe.gamma == 0.5 && recipe.temperature == 1 && recipe.sharpen == 1)
        #expect(recipe.zoom == 4 && recipe.panX == -1 && recipe.panY == 1 && recipe.rotationQuarterTurns == 3)
        let data = try JSONEncoder().encode(recipe)
        #expect(try JSONDecoder().decode(OledRecipe.self, from: data) == recipe)
        recipe.rotationQuarterTurns += 2
        recipe.zoom = .nan
        #expect(recipe.rotationQuarterTurns == 1 && recipe.zoom == 1)
        recipe.resetColor()
        #expect(recipe.hasDefaultColor && !recipe.hasDefaultFraming && recipe.background == RGB(1, 2, 3))
        recipe.resetFraming()
        #expect(recipe == OledRecipe(trimStart: 1, trimEnd: 5, fpsOverride: 8))
    }

    @Test func framingUsesClockwiseTurnsAndTopDownCanvasCoordinates() throws {
        let source = gray([10, 20, 30, 40, 50, 60])
        func framed(_ width: Int, _ height: Int, _ recipe: OledRecipe) throws -> OledFrame {
            try OledMediaDecoder.renderFramed(source, sourceWidth: 3, sourceHeight: 2,
                                              targetWidth: width, targetHeight: height,
                                              recipe: recipe, sampling: .nearest)
        }
        #expect(try framed(3, 2, .init()) == source)
        #expect(try framed(2, 2, .init(panX: -1)) == gray([10, 20, 40, 50]))
        #expect(try framed(2, 2, .init(panX: 1)) == gray([20, 30, 50, 60]))
        #expect(try framed(2, 3, .init(rotationQuarterTurns: 1)) == gray([40, 10, 50, 20, 60, 30]))
        #expect(try framed(2, 3, .init(rotationQuarterTurns: 1, flipHorizontal: true)) == gray([10, 40, 20, 50, 30, 60]))
        #expect(try framed(2, 2, .init(panY: -1, rotationQuarterTurns: 1)) == gray([40, 10, 50, 20]))
        #expect(try framed(2, 2, .init(panY: 1, rotationQuarterTurns: 1)) == gray([50, 20, 60, 30]))
        #expect(try framed(3, 2, .init(zoom: 2, panX: -1, panY: 1)) == gray([40, 40, 50, 40, 40, 50]))
        let border: [UInt8] = Array(repeating: [12, 23, 34, 255], count: 3).flatMap { $0 }
        let contained = try framed(3, 4, .init(cropFit: .contain, background: RGB(12, 23, 34)))
        #expect(contained.rgba == border + source.rgba + border)
        #expect(try framed(3, 4, .init(cropFit: .stretch)) == gray([10, 20, 30, 10, 20, 30, 40, 50, 60, 40, 50, 60]))
        let transparent = OledFrame(rgba: [255, 0, 0, 0])
        let filled = try OledMediaDecoder.renderFramed(transparent, sourceWidth: 1, sourceHeight: 1,
                                                       targetWidth: 1, targetHeight: 1,
                                                       recipe: .init(background: RGB(7, 8, 9)))
        #expect(filled.rgba == [7, 8, 9, 255])
    }

    @Test func gradePreservesAlphaAndQuantizesAfterSharpening() throws {
        let rgba: [UInt8] = [255, 0, 0, 128]
        #expect(try DisplayQuantizer.pixels(rgba, width: 1, height: 1, format: .rgb888) == rgba)
        let desaturated = try DisplayQuantizer.pixels(rgba, width: 1, height: 1, recipe: .init(saturation: 0), format: .rgb888)
        #expect(desaturated == [54, 54, 54, 128])
        let warm = try DisplayQuantizer.pixels(gray([64]).rgba, width: 1, height: 1,
                                               recipe: .init(gamma: 2, temperature: 1), format: .rgb888)
        #expect(warm == [156, 128, 100, 255])
        let stripe = gray([20, 100, 20])
        let sharp = try DisplayQuantizer.pixels(stripe.rgba, width: 3, height: 1, recipe: .init(sharpen: 1), format: .rgb888)
        #expect(sharp == gray([0, 255, 0]).rgba)
        let adjusted = OledRecipe(dither: true, saturation: 0.5, gamma: 1.4, temperature: -0.3, sharpen: 0.2)
        let full = try DisplayQuantizer.pixels(stripe.rgba, width: 3, height: 1, recipe: adjusted, format: .rgb888)
        let quantized = try DisplayQuantizer.pixels(stripe.rgba, width: 3, height: 1, recipe: adjusted)
        #expect(quantized == (try DisplayQuantizer.pixels(full, width: 3, height: 1, recipe: .init(dither: true))))
    }

    @Test func rasterImportKeepsUncroppedSourcesWithBoundedDimensions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = DisplaySpec(width: 12, height: 12, maxFrames: 2, minFrameMs: 40)
        let inputs: [(UTType, Int, Int, Int, Int, Int)] = [
            (.png, 6, 4, 1, 6, 4), (.png, 800, 400, 1, 512, 256),
            (.gif, 400, 200, 1, 400, 200), (.gif, 400, 800, 2, 160, 320),
        ]
        for (format, width, height, count, expectedWidth, expectedHeight) in inputs {
            let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(for: format)
            let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, format.identifier as CFString, count, nil))
            let spec = DisplaySpec(width: width, height: height, maxFrames: count, minFrameMs: 40)
            for index in 0..<count {
                let frame = gray(Array(repeating: index == 0 ? 90 : 180, count: width * height))
                CGImageDestinationAddImage(writer, try OledAsset.previewImage(frame, spec: spec), nil)
            }
            #expect(CGImageDestinationFinalize(writer))
            let asset = try await OledMediaDecoder().decode(url, targetSpec: target, crop: .contain)
            #expect(asset.width == expectedWidth && asset.height == expectedHeight)
            #expect(asset.assetKind == .rasterMedia && asset.recipe?.cropFit == .contain)
            #expect(asset.frames.count == count && asset.frames[0].rgba.count == expectedWidth * expectedHeight * 4)
            let rendered = try asset.processedAnimation(spec: target)
            #expect(rendered.frames[0].rgba.count == target.width * target.height * 4)
            #expect(rendered.frames[0].rgba[0] == 0)
        }
    }

    @Test func posterPreviewAndUploadApplyOneRecipeWithoutEditingTheSource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OledAssetRepository(directory: directory)
        let renderer = OledRenderCoordinator(repository: library)
        let posters = PosterCache(repository: library)
        let spec = DisplaySpec(width: 2, height: 2, maxFrames: 2, minFrameMs: 40, pixelFormat: .rgb888)
        let frames = [gray([0, 0, 0, 0, 0, 0]), gray([10, 20, 30, 40, 50, 60])]
        var asset = try await library.save(.init(name: "示例", frames: frames, width: 3, height: 2))
        let first = try await posters.poster(asset, spec: spec)
        asset.recipe = OledRecipe(trimStart: 1, temperature: 1, panX: 1)
        let framed = try await library.frames(assetID: asset.id, revision: asset.contentRevision,
                                              spec: spec, recipe: asset.recipe)
        #expect(framed[1] == gray([20, 30, 50, 60]))
        let upload = try OledFrameProcessor.process(framed, recipe: asset.recipe, width: 2, height: 2, format: .rgb888)
        let preview = try await renderer.frame(asset, index: 1, spec: spec)
        let cover = try await posters.poster(asset, spec: spec)
        #expect(cover !== first)
        #expect(try #require(cover.dataProvider?.data) as Data == Data(upload.frames[0].rgba))
        #expect(try #require(preview.image.dataProvider?.data) as Data == Data(upload.frames[0].rgba))
        asset.recipe.panX = -1
        let changed = try await renderer.frame(asset, index: 1, spec: spec)
        #expect(changed.image !== preview.image)
        asset.recipe.fpsOverride = 8
        let reused = try await renderer.frame(asset, index: 1, spec: spec)
        #expect(reused.image === changed.image)
        #expect(try await library.frames(assetID: asset.id) == frames)
    }
}
