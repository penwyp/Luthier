import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
import UniformTypeIdentifiers
@testable import LuthierApp

struct OledRenderPipelineTests {
    @Test func timelineRatesClampShortClipsAndIncludeTheDisplayedRate() {
        var spec = DisplaySpec(width: 1, height: 1, maxFrames: 180, minFrameMs: 40)
        let short = OledTimelineRates(spec: spec, seconds: .leastNonzeroMagnitude, current: 100)
        #expect(short.maximum == 100 && short.selected == 100 && short.options.last == 100)
        let extended = OledTimelineRates(spec: spec, seconds: 4.8, current: 60)
        #expect(extended.maximum == 37 && extended.selected == 37 && extended.options.last == 37)
        let custom = OledTimelineRates(spec: spec, seconds: 4.8, current: 17)
        #expect(custom.selected == 17 && custom.options.contains(17))
        spec.maxFrames = .max
        #expect(OledTimelineRates(spec: spec, seconds: 0, current: nil).maximum == 100)
    }

    @Test func draggingDownRevealsTheTopOfAnOverflowingImageAndMovesALetterboxDown() throws {
        let spec = DisplaySpec(width: 2, height: 2, maxFrames: 1, minFrameMs: 40)
        let source = OledAssetSummary(id: "test", name: "Top", frameCount: 1, durationMs: 100,
                                      contentRevision: 1, width: 2, height: 4)
        let frame = OledFrame(rgba: [UInt8(10), 20, 30, 40].flatMap { [$0, 0, 0, 255, $0, 0, 0, 255] })
        let viewport = CGSize(width: 200, height: 200)
        let down = CGSize(width: 0, height: 100)
        let move = OledRecipe().panned(by: down, in: viewport, asset: source, spec: spec)
        #expect(move.panY == -1 && move.panX == 0)
        let upper = try OledMediaDecoder.renderFramed(frame, sourceWidth: 2, sourceHeight: 4,
                                                       targetWidth: 2, targetHeight: 2, recipe: move)
        #expect(upper.rgba == Array(frame.rgba.prefix(16)))
        let contain = OledRecipe(cropFit: .contain, rotationQuarterTurns: 1)
        let lower = contain.panned(by: down, in: viewport, asset: source, spec: spec)
        #expect(lower.panY == 1 && lower.panX == 0)
    }

    @MainActor @Test func continuousGradingDoesNotRestartThePlaybackClock() async throws {
        let unused = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let renderer = OledRenderCoordinator(repository: .init(directory: unused))
        let asset = try #require(OledAssetRepository.builtIns.last)
        let spec = DisplaySpec(width: 24, height: 12, maxFrames: 20, minFrameMs: 40)
        let player = OledPreviewPlayer()
        var recipe = asset.recipe
        let task = Task { await player.play(asset: asset, spec: spec, renderer: renderer) { recipe } }
        defer { task.cancel() }
        let limit = ContinuousClock.now + .seconds(3)
        while player.index == 0, ContinuousClock.now < limit {
            recipe.zoom += 0.01
            recipe.saturation += 0.01
            player.invalidateFrame()
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(player.index > 0 && player.image != nil && player.error == nil)
        task.cancel()
        await task.value
    }

    @MainActor @Test func packageEditsAndImmediateSlotSyncUseTheRenderedRecipe() async throws {
        #expect(UTType.oledPackage.preferredFilenameExtension == OledAssetExchange.packageExtension)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = OledAssetRepository(directory: root)
        let defaults = try #require(UserDefaults(suiteName: "OledSync.\(UUID())"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: library)
        let device = try SimulatedDevice(template: studio.registry.demo().template, uploadStepDelay: .zero)
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.demo = true
        studio.choices = [choice]
        studio.selection = choice.id
        let spec = try #require(device.template.oled)
        let slot = try #require(spec.slots.first?.id)
        let frame = OledFrame(rgba: [255, 0, 0, 255, 0, 0, 255, 255], delayMs: 100)
        let source = try await library.save(.init(name: "双色", frames: [frame], width: 2, height: 1))
        let package = root.appendingPathComponent("test.luthier-oled")
        try await library.exportPackage([source], to: package)
        studio.assets = [source]
        studio.importMedia([package], crop: .cover, assigning: slot)
        await studio.importMediaTask?.value
        let id = try #require(studio.assignedAsset(slot)?.id)
        #expect(id == source.id && studio.assets == [source])
        studio.editRecipe(.init(zoom: 1.5), for: id)
        let latest = OledRecipe(temperature: 0.5, zoom: 2, panX: 1, flipHorizontal: true)
        studio.editRecipe(latest, for: id)
        let edited = try #require(studio.assignedAsset(slot))
        studio.syncOledSlots([(slot, edited)])
        await studio.uploadTask?.value
        studio.statusTask?.cancel()
        let animation = try #require(await device.snapshot().oledSlots[slot])
        let rendered = try await studio.renderer.frame(edited, index: 0, spec: spec)
        #expect(try #require(rendered.image.dataProvider?.data) as Data == Data(animation.frames[0].rgba))
        #expect(studio.isOledSynced(slot) && studio.selectedOledAsset?.recipe == latest)
        #expect(try await library.frame(assetID: id, index: 0) == frame)
    }

    @MainActor @Test func previewExportAndSlotUseTheSameResampledTimeline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "OledTimeline.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let library = OledAssetRepository(directory: root)
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: library)
        let template = try #require(try TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.id == "asus.rog.azoth-extreme-se.ansi"
        })
        let device = try SimulatedDevice(template: template, uploadStepDelay: .zero)
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.demo = true
        studio.choices = [choice]
        studio.selection = choice.id
        let spec = try #require(template.oled)
        let slot = try #require(spec.slots.last?.id)
        let frames = (0..<10).map { OledFrame(rgba: [UInt8($0 * 25), 0, 0, 255], delayMs: 40) }
        let asset = try await library.save(.init(name: "补偿", frames: frames, recipe: .init(targetFPS: 30, playbackSpeed: 1.5),
                                                 width: 1, height: 1))
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: slot)
        studio.syncOledSlots([(slot, asset)])
        await studio.uploadTask?.value
        studio.statusTask?.cancel()
        let uploaded = try #require(await device.snapshot().oledSlots[slot])
        let steps = asset.timeline(for: spec)
        #expect(steps.map(\.sourceIndex) == [0, 1, 2, 3, 5, 6, 7, 8])
        #expect(uploaded.frames.map(\.delayMs) == steps.map(\.delayMs))
        #expect(uploaded.frames.reduce(0) { $0 + $1.delayMs } == 267)
        for (step, frame) in zip(steps, uploaded.frames) {
            let preview = try await studio.renderer.frame(asset, index: step.sourceIndex, spec: spec)
            #expect(try #require(preview.image.dataProvider?.data) as Data == Data(frame.rgba))
        }
        let url = root.appendingPathComponent("clip.gif")
        try await library.exportMedia(asset, spec: spec, to: url)
        let decoded = try await OledMediaDecoder().decode(url, targetSpec: spec)
        #expect(decoded.frames.count == steps.count)
        #expect(decoded.frames.reduce(0) { $0 + $1.delayMs } == 270) // GIF rounds to 10 ms.
        #expect(try await library.frames(assetID: asset.id) == frames)
        #expect(studio.uploadedTiming(slot)?.frameCount == 8)
        #expect(studio.uploadedCycleMs(slot) == 267)
        let calibration = try #require(DisplaySlotCalibration(referenceFrames: 100, referenceDelayMs: 40, measuredDurationMs: 16000))
        try await studio.setSlotCalibration(calibration, for: slot)
        #expect(studio.uploadedCycleMs(slot) == 1280)
        let corrected = asset.recipe.compensated(for: spec, calibration: calibration)
        #expect(corrected.playbackSpeed == 4 && corrected.targetFPS == 25 && corrected.fpsOverride == nil)
        #expect(corrected.compensated(for: spec, calibration: calibration) == corrected)
        studio.assets[0].recipe = corrected
        studio.previewOledAsset(asset.id)
        #expect(studio.calibratedSlot(for: asset) == slot)
        #expect(studio.uploadedCycleMs(slot) == 1280)
        let other = try #require(spec.slots.first?.id)
        studio.assignAsset(asset.id, to: other)
        #expect(studio.calibratedSlot(for: asset) == nil)
        studio.previewOledSlot(slot)
        #expect(studio.calibratedSlot(for: asset) == slot)
        let restored = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: library)
        restored.demo = true
        restored.choices = [choice]
        restored.selection = choice.id
        #expect(restored.slotCalibrations == [slot: calibration])
        try await restored.setSlotCalibration(nil, for: slot)
        #expect(restored.slotCalibrations.isEmpty)
    }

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
        asset.recipe.targetFPS = 15
        asset.recipe.playbackSpeed = 4
        let accelerated = try await cache.frame(asset, index: 0, spec: spec)
        #expect(first.image === accelerated.image)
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
