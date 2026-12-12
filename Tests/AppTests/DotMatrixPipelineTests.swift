import CoreGraphics
import DriverASUSRog
import DriverSimulated
import Foundation
import ImageIO
import KeyboardKit
import OledStudio
import Testing
import UniformTypeIdentifiers

struct DotMatrixPipelineTests {
    private let matrix = DisplaySpec(width: 7, height: 7, maxFrames: 600, minFrameMs: 10,
                                     kind: .dotMatrix, pixelFormat: .rgb888)

    @Test func rgb565WireGoldenAndRGB888Passthrough() throws {
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128]
        let spec = DisplaySpec(width: 2, height: 2, maxFrames: 180, minFrameMs: 40)
        let animation = OledAnimation(frames: [.init(rgba: pixels, delayMs: 12), .init(rgba: pixels, delayMs: 300)])
        let wire: [UInt8] = [31, 0, 0, 248, 16, 132, 224, 7]
        let encoded = try RogDisplayEncoder.encode(animation, spec: spec)
        #expect(encoded == [2, 0, 40, 0, 44, 1] + wire + wire)
        #expect(encoded == (try OledEncoder.encode(animation, w: 2, h: 2)))
        let asset = OledAsset(name: "小屏", frames: animation.frames, width: 2, height: 2)
        #expect(try asset.encoded() == encoded)
        let rgb = try OledFrameProcessor.process(animation.frames, recipe: .init(dither: true),
                                                  width: 2, height: 2, minFrameMs: 10, format: .rgb888)
        #expect(rgb == animation)
        let toned = try DisplayQuantizer.pixels([50, 100, 200, 255], width: 1, height: 1,
                                                 recipe: .init(brightness: 0.5), format: .rgb888)
        #expect(toned == [25, 50, 100, 255])
    }

    @Test func monochromeThresholdAndErrorDiffusion() throws {
        let gray: [UInt8] = Array(repeating: [128, 128, 128, 255], count: 4).flatMap { $0 }
        let white: [UInt8] = [255, 255, 255, 255]
        let black: [UInt8] = [0, 0, 0, 255]
        let plain = try DisplayQuantizer.pixels(gray, width: 4, height: 1, format: .mono1Bit)
        #expect(plain == white + white + white + white)
        let darker = try DisplayQuantizer.pixels(gray, width: 4, height: 1, format: .mono1Bit, monoThreshold: 129)
        #expect(darker == black + black + black + black)
        let dithered = try OledFrameProcessor.pixels(gray, width: 4, height: 1, recipe: .init(dither: true), format: .mono1Bit)
        #expect(dithered == white + black + white + black)
    }

    @Test func pixelEditsPersistExactBytesAndInvalidateOnlyContent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = OledAssetRepository(directory: directory)
        let id = UUID().uuidString
        let frame = OledFrame(rgba: (0..<196).map { UInt8($0) }, delayMs: 17)
        let second = OledFrame(rgba: Array(frame.rgba.reversed()), delayMs: 25)
        let initial = try await repository.savePixelFrames(id: id, name: "测试", width: 7, height: 7, frames: [frame, second])
        let folder = directory.appendingPathComponent(id)
        let file = folder.appendingPathComponent("frames.bin")
        #expect(try Data(contentsOf: file) == Data(frame.rgba + second.rgba))
        #expect(try await repository.frames(assetID: id, spec: matrix) == [frame, second])
        let tuned = try await repository.saveRecipe(.init(contrast: 1.2), for: id)
        #expect(tuned.contentRevision == initial.contentRevision)
        #expect(tuned.recipeRevision == initial.recipeRevision + 1)
        let oldReceipt = tuned.receipt
        let saved = try await repository.savePixelFrames(id: id, name: "测试", width: 7, height: 7, frames: [second])
        #expect(saved.contentRevision == tuned.contentRevision + 1)
        #expect(saved.recipe == tuned.recipe && saved.recipeRevision == tuned.recipeRevision)
        #expect(saved.receipt != oldReceipt)
        #expect(try Data(contentsOf: file).count == 196)
        await #expect(throws: OledMediaError.self) {
            try await repository.frame(assetID: id, index: 0, revision: oldReceipt.contentRevision)
        }
        await #expect(throws: OledMediaError.self) {
            try await repository.savePixelFrames(id: id, name: "错误尺寸", width: 8, height: 7, frames: [frame])
        }
        let reopened = OledAssetRepository(directory: directory)
        #expect(try await reopened.summaries(for: .dotMatrix).last == saved)
        #expect(try await reopened.frames(assetID: id) == [second])
        let poster = try await reopened.poster(assetID: id, spec: matrix)
        #expect(poster.width == 7 && poster.height == 7)
    }

    @Test func cacheSeparatesFormatsAndContentRevisions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = OledAssetRepository(directory: directory)
        let renderer = OledRenderCoordinator(repository: repository)
        let id = UUID().uuidString
        let pixels: [UInt8] = Array(repeating: [101, 132, 173, 255], count: 49).flatMap { $0 }
        let summary = try await repository.savePixelFrames(id: id, name: "缓存", width: 7, height: 7,
                                                            frames: [.init(rgba: pixels)])
        let original = try await renderer.frame(summary, index: 0, spec: matrix)
        let bytes = try #require(original.image.dataProvider?.data) as Data
        #expect(bytes == Data(pixels))
        var target = matrix
        for format in [DisplayPixelFormat.rgb565, .mono1Bit] {
            target.pixelFormat = format
            let rendered = try await renderer.frame(summary, index: 0, spec: target)
            let data = try #require(rendered.image.dataProvider?.data) as Data
            #expect(data == Data(try DisplayQuantizer.pixels(pixels, width: 7, height: 7, format: format)))
            #expect(data != bytes)
        }
        let hit = try await renderer.frame(summary, index: 0, spec: matrix)
        #expect(hit.image === original.image)
        #expect(await renderer.renderCount == 3)
        let changed = try await repository.savePixelFrames(id: id, name: "缓存", width: 7, height: 7,
                                                            frames: [.init(rgba: pixels, delayMs: 70)])
        let rerendered = try await renderer.frame(changed, index: 0, spec: matrix)
        #expect(rerendered.delayMs == 70)
        #expect(await renderer.renderCount == 4)
    }

    @Test func legacyManifestAndNativeAnimations() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString
        let folder = directory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = #"{"id":"\#(id)","name":"v1","revision":42,"delays":[80]}"#
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        let source = Data(repeating: 123, count: 184 * 97 * 4)
        try source.write(to: folder.appendingPathComponent("frames.bin"))
        let repository = OledAssetRepository(directory: directory)
        let raster = try await repository.summaries(for: .oled)
        let legacy = try #require(raster.first { $0.id == id })
        #expect(legacy.width == 184 && legacy.height == 97 && legacy.assetKind == .rasterMedia)
        #expect(try await repository.frame(assetID: id, index: 0).rgba == Array(source))
        let animations = try await repository.summaries(for: .dotMatrix)
        #expect(animations.map(\.id) == ["dot-smile", "dot-heart", "dot-bolt", "dot-star", "dot-music", "dot-cat"])
        for animation in animations {
            let frames = try await repository.frames(assetID: animation.id, spec: matrix)
            #expect(frames.allSatisfy { $0.rgba.count == 196 })
            #expect(Set(frames.map(\.rgba)).count > 1)
            #expect(frames.reduce(0) { $0 + $1.delayMs } == animation.durationMs)
        }
    }

    @Test func importSamplesAreasOrSinglePixelsAtTargetSize() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        var source = matrix
        // Cover selects the middle 21×21 pixels. Each cell contains one white
        // stripe flanked by two black ones, even beyond the old thumbnail limit.
        source.width = 4095
        source.height = 21
        var pixels: [UInt8] = []
        for index in 0..<(source.width * source.height) {
            let value: UInt8 = index % 3 == 1 ? 255 : 0
            pixels += [value, value, value, 255]
        }
        let image = try OledAsset.previewImage(.init(rgba: pixels), spec: source)
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
        let decoder = OledMediaDecoder()
        let averaged = try await decoder.decode(url, targetSpec: matrix, pixelSampling: .areaAverage)
        let nearest = try await decoder.decode(url, targetSpec: matrix, pixelSampling: .nearest)
        #expect(averaged.assetKind == .pixelMatrix && averaged.width == 7 && averaged.height == 7)
        let smooth = try #require(averaged.frames.first)
        let sharp = try #require(nearest.frames.first)
        #expect(smooth.rgba.count == 196 && sharp.rgba.count == 196)
        #expect(stride(from: 0, to: smooth.rgba.count, by: 4).allSatisfy { smooth.rgba[$0] == 85 })
        #expect(sharp.rgba.allSatisfy { $0 == 255 })
    }

    @Test func frameDelayIsClampedAfterCombiningShortGIFFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 4, nil))
        for value: UInt8 in [0, 80, 160, 240] {
            let rgba: [UInt8] = Array(repeating: [value, 0, 0, 255], count: 49).flatMap { $0 }
            let image = try OledAsset.previewImage(.init(rgba: rgba), spec: matrix)
            let options = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.02]] as CFDictionary
            CGImageDestinationAddImage(writer, image, options)
        }
        #expect(CGImageDestinationFinalize(writer))
        var target = matrix
        target.maxFrames = 2
        target.minFrameMs = 40
        let decoder = OledMediaDecoder()
        let reduced = try await decoder.decode(url, targetSpec: target)
        #expect(reduced.frames.map(\.delayMs) == [40, 40])
        let legacy = try await decoder.decode(url, maxFrames: 2)
        #expect(legacy.frames.map(\.delayMs) == [40, 40])
        #expect(legacy.width == 184 && legacy.height == 97)
    }

    @Test func spectrumUsesDeclaredLayoutStyleAndBarCount() async throws {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var template = try #require(try registry.load().templates.first { $0.capabilities.oledSpectrum })
        template.oled?.spectrum = .init(barCount: 5, styles: [8, 9], layouts: [4], defaultStyle: 9)
        let simulator = try SimulatedDevice(template: template)
        let engine = DualSlotInteractionEngine()
        await #expect(throws: DeviceError.self) {
            try await engine.start(device: simulator, mode: .spectrum(style: 1))
        }
        try await engine.start(device: simulator, mode: .spectrum(style: 8))
        try await engine.stop()
        let state = await simulator.snapshot()
        #expect(state.spectrumLayout == 4 && state.spectrumStyle == 8)
        #expect(state.spectrumLevels == [0, 0, 0, 0, 0])
    }
}
