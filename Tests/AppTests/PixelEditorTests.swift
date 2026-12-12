import DriverSimulated
import Foundation
import ImageIO
import KeyboardKit
import OledStudio
import Testing
import UniformTypeIdentifiers
@testable import LuthierApp

@MainActor
struct PixelEditorTests {
    private func withBoard(_ test: (StudioModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let template = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.oled?.kind == .dotMatrix
        })
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: root))
        let choice = StudioModel.DeviceChoice(id: UUID(), device: try SimulatedDevice(template: template))
        studio.demo = true
        studio.choices = [choice]
        studio.selection = choice.id
        studio.assets = OledAssetRepository.dotMatrixBuiltIns
        defer { for task in studio.pixelSaveTasks.values { task.cancel() } }
        try await test(studio)
    }

    @Test func recipeSaveReleasesSupersededAndCancelledTasks() async throws {
        try await withBoard { studio in
            let id = try #require(studio.assets.first?.id)
            studio.editRecipe(.init(brightness: 0.8), for: id)
            let superseded = try #require(studio.recipeSaveTasks[id])
            // A newer summary can arrive while the repository is saving.
            studio.assets[0].recipeRevision += 1
            let newer = studio.assets[0]
            await superseded.value
            #expect(studio.assets[0] == newer)
            #expect(studio.recipeSaveTasks[id] == nil && studio.recipeSaveTokens[id] == nil)

            studio.editRecipe(.init(contrast: 1.2), for: id)
            let cancelled = try #require(studio.recipeSaveTasks[id])
            cancelled.cancel()
            await cancelled.value
            #expect(studio.recipeSaveTasks[id] == nil && studio.recipeSaveTokens[id] == nil)
        }
    }

    @Test func pixelSaveKeepsLatestRecipeAndAllowsSync() async throws {
        try await withBoard { studio in
            let slot = try #require(studio.template?.oled?.slots.first?.id)
            studio.createPixelAsset()
            let id = try #require(studio.pixelEditor?.id)
            let initial = OledRecipe(brightness: 0.7)
            studio.editRecipe(initial, for: id)
            await studio.pixelSaveTasks[id]?.value
            #expect(studio.assets.first?.recipe == initial)
            #expect(studio.errorMessage == nil)

            studio.paintPixel(x: 1, y: 1, color: RGB(200, 20, 80))
            studio.editRecipe(.init(contrast: 0.9), for: id)
            let latest = OledRecipe(contrast: 1.2)
            studio.editRecipe(latest, for: id)
            await studio.pixelSaveTasks[id]?.value
            await studio.recipeSaveTasks[id]?.value
            let saved = try #require(try await studio.library.summaries().first { $0.id == id })
            #expect(saved.recipe == latest)
            #expect(studio.assets.first == saved)
            #expect(try await studio.library.frames(assetID: id) == studio.pixelEditor?.frames)
            #expect(studio.recipeSaveTasks[id] == nil && studio.recipeSaveTokens[id] == nil)
            #expect(studio.unsavedPixels[id] == nil)
            studio.assignAsset(id, to: slot)
            studio.syncOledSlots([(slot, saved)])
            await studio.uploadTask?.value
            #expect(studio.isOledSynced(slot))
        }
    }

    @Test func bucketConnectsOnlyFourNeighborsWithoutRowWrapping() async throws {
        try await withBoard { studio in
            studio.createPixelAsset()
            let red = RGB(231, 34, 56)
            // The plus touches the right edge. The isolated cells touch it
            // diagonally or follow its rightmost pixel in linear memory.
            let connected = [(5, 1), (4, 1), (6, 1), (5, 0), (5, 2)]
            let isolated = [(0, 2), (3, 2)]
            for (x, y) in connected + isolated { studio.paintPixel(x: x, y: y, color: red) }
            let before = try #require(studio.pixelEditor?.frame)
            var expected = before.rgba
            for (x, y) in connected {
                let offset = (7 * y + x) * 4
                expected.replaceSubrange(offset..<(offset + 4), with: [18, 29, 40, 255])
            }
            studio.pixelTool = .fill
            studio.pixelColor = RGB(18, 29, 40)
            studio.applyPixelTool(x: 5, y: 1)
            #expect(studio.pixelEditor?.frame.rgba == expected)
            studio.applyPixelTool(x: 5, y: 1)
            studio.applyPixelTool(x: -1, y: 1)
            studio.undoPixelEdit()
            #expect(studio.pixelEditor?.frame == before)
            studio.redoPixelEdit()
            #expect(studio.oledPreview.matrixFrame?.rgba == expected)
        }
    }

    @Test func pickerDoesNotForkPresetAndDragUndoesAsOneStroke() async throws {
        try await withBoard { studio in
            let preset = try #require(studio.displayAssets.first)
            studio.previewOledAsset(preset.id)
            await studio.pixelLoadTask?.value
            let original = try #require(studio.pixelEditor?.frame)
            studio.oledPreview.playing = true
            studio.pixelTool = .picker
            studio.applyPixelTool(x: 2, y: 0)
            #expect(studio.pixelColor == RGB(original.rgba[8], original.rgba[9], original.rgba[10]))
            #expect(studio.pixelTool == .brush && !studio.oledPreview.playing)
            #expect(studio.pixelEditor?.id == preset.id && studio.pixelEditor?.canUndo == false)
            #expect(studio.pixelSaveTasks.isEmpty)

            let stroke = UUID()
            for x in 0..<7 { studio.applyPixelTool(x: x, y: 0, stroke: stroke) }
            let copy = try #require(studio.pixelEditor)
            #expect(copy.id != preset.id && copy.frame != original)
            studio.undoPixelEdit()
            #expect(studio.pixelEditor?.id == copy.id)
            #expect(studio.pixelEditor?.frame == original && studio.pixelEditor?.canUndo == false)
            studio.redoPixelEdit()
            #expect(studio.pixelEditor?.frame == copy.frame)
            studio.undoPixelEdit()
            studio.clearPixelFrame()
            #expect(studio.pixelEditor?.canRedo == false)
            studio.undoPixelEdit()
            #expect(studio.pixelEditor?.frame == original)
        }
    }

    @Test func mirrorAndReorderKeepPixelsTimingAndSelectionTogether() async throws {
        try await withBoard { studio in
            studio.createPixelAsset()
            let first = try #require(studio.pixelEditor?.frame)
            studio.addPixelFrame()
            studio.setPixelDuration(300)
            studio.paintPixel(x: 1, y: 2, color: RGB(10, 20, 30))
            let left = try #require(studio.pixelEditor?.frame)
            studio.mirrorPixelFrame()
            let right = try #require(studio.pixelEditor?.frame)
            var expected = first.rgba
            let offset = (2 * 7 + 5) * 4
            expected.replaceSubrange(offset..<(offset + 4), with: [10, 20, 30, 255])
            #expect(right == OledFrame(rgba: expected, delayMs: 300))
            studio.undoPixelEdit()
            #expect(studio.pixelEditor?.frame == left)
            studio.redoPixelEdit()
            studio.duplicatePixelFrame()
            studio.setPixelDuration(500)
            let last = try #require(studio.pixelEditor?.frame)
            studio.selectPixelFrame(1)
            studio.oledPreview.playing = true
            studio.movePixelFrame(to: 0)
            #expect(studio.pixelEditor?.frames == [right, first, last])
            #expect(!studio.oledPreview.playing && studio.pixelEditor?.index == 0)
            studio.movePixelFrame(to: -1)
            studio.selectPixelFrame(2)
            studio.undoPixelEdit()
            #expect(studio.pixelEditor?.index == 1 && studio.pixelEditor?.frames == [first, right, last])
            studio.redoPixelEdit()
            #expect(studio.pixelEditor?.index == 0 && studio.oledPreview.matrixFrame == right)
            studio.movePixelFrame(to: 1)
            studio.deletePixelFrame()
            studio.undoPixelEdit()
            #expect(studio.oledPreview.matrixFrame == right)
            let id = try #require(studio.pixelEditor?.id)
            await studio.pixelSaveTasks[id]?.value
            #expect(try await studio.library.frames(assetID: id) == [first, right, last])
        }
    }

    @Test func importedGIFOpensAsEditableMatrixAndStartsFreshHistory() async throws {
        try await withBoard { studio in
            studio.createPixelAsset()
            studio.duplicatePixelFrame()
            let blankID = try #require(studio.pixelEditor?.id)
            await studio.pixelSaveTasks[blankID]?.value
            let url = await studio.library.directory.appendingPathComponent("sample.gif")
            let source = DisplaySpec(width: 2, height: 2, maxFrames: 2, minFrameMs: 100)
            let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
            for value: UInt8 in [255, 80] {
                let rgba: [UInt8] = Array(repeating: [value, 0, 0, 255], count: 4).flatMap { $0 }
                let image = try OledAsset.previewImage(.init(rgba: rgba), spec: source)
                CGImageDestinationAddImage(writer, image, nil)
            }
            try #require(CGImageDestinationFinalize(writer))
            studio.importMedia(url, crop: .cover)
            await studio.importMediaTask?.value
            await studio.pixelLoadTask?.value
            let imported = try #require(studio.pixelEditor)
            #expect(imported.id != blankID && !imported.canUndo)
            #expect(imported.frames.count == 2 && imported.width == 7 && imported.height == 7)
            #expect(imported.frame.rgba.count == 7 * 7 * 4)
            studio.pixelTool = .eraser
            studio.applyPixelTool(x: 0, y: 0)
            #expect(studio.pixelEditor?.frame != imported.frame)
            studio.undoPixelEdit()
            #expect(studio.pixelEditor?.frames == imported.frames)
        }
    }
}
