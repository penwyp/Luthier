import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct OledFolderImportTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    private func makeStudio() throws -> StudioModel {
        let defaults = try #require(UserDefaults(suiteName: "OledImport.\(UUID())"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: root.appendingPathComponent("library")))
        let device = try SimulatedDevice(template: studio.registry.demo().template)
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.demo = true
        studio.choices = [choice]
        studio.selection = choice.id
        return studio
    }

    private func waitForBatch(_ studio: StudioModel) async throws -> OledFolderImport {
        let deadline = ContinuousClock.now + .seconds(5)
        while studio.folderImport.batch == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(studio.folderImport.batch)
    }

    @Test func recursiveSelectionImportsOnlyCheckedTypesAndKeepsTheFirstSlot() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = try makeStudio()
        let spec = try #require(studio.template?.oled)
        let slot = try #require(spec.slots.first?.id)
        let folder = root.appendingPathComponent("素材", isDirectory: true)
        let nested = folder.appendingPathComponent("子目录", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let first = nested.appendingPathComponent("图10.PNG")
        let original = try #require(OledAssetRepository.builtIns.first)
        try await studio.library.exportMedia(original, spec: spec, to: first)
        try FileManager.default.copyItem(at: first, to: nested.appendingPathComponent("图2.png"))
        for path in ["忽略.txt", ".隐藏.png", "坏图.png", "视频.MP4", "备份.luthier-oled"] {
            try Data().write(to: folder.appendingPathComponent(path))
        }
        try FileManager.default.createSymbolicLink(at: nested.appendingPathComponent("链接.png"), withDestinationURL: first)
        studio.importMedia([first, folder, nested], crop: .contain, assigning: slot)
        defer { studio.importMediaTask?.cancel() }
        let batch = try await waitForBatch(studio)
        #expect(batch.files.count == 5 && batch.files.first?.url == first)
        #expect(batch.files(matching: ["mp4"]).map(\.path) == ["素材/视频.MP4"])
        #expect(batch.files(matching: []).isEmpty)
        #expect(studio.assets.isEmpty && studio.errorMessage == nil)
        studio.folderImport.confirm(batch.files(matching: ["png"]).map(\.url))
        studio.folderImport.dismissed()
        await studio.importMediaTask?.value
        #expect(studio.assets.map(\.name) == ["图10"])
        #expect(studio.assignedAsset(slot)?.name == "图10" && studio.oledPreviewSlot == slot)
        #expect(studio.errorMessage?.contains("1 个文件失败") == true && studio.errorMessage?.contains("坏图.png") == true)
        #expect(studio.importProgress == nil && studio.videoImport.batch == nil)
        let asset = try #require(studio.assets.first)
        studio.importMedia([first], crop: .contain, assigning: slot)
        await studio.importMediaTask?.value
        #expect(studio.assets == [asset])
        #expect(studio.message?.contains("复用 1 个") == true)
        #expect(studio.assignedAsset(slot)?.id == asset.id)
        let date = try #require(asset.importedAt)
        let library = studio.library
        let frames = try await library.frames(assetID: asset.id)
        try await library.save(.init(id: asset.id, name: "修改", frames: frames, width: asset.width, height: asset.height))
        let reloaded = try await OledAssetRepository(directory: library.directory).summaries()
        #expect(reloaded.first { $0.id == asset.id }?.importedAt == date)

        let directory = await library.directory.appendingPathComponent(asset.id)
        let manifest = directory.appendingPathComponent("manifest.json")
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        legacy.removeValue(forKey: "importedAt")
        try JSONSerialization.data(withJSONObject: legacy).write(to: manifest)
        let created = try #require(directory.resourceValues(forKeys: [.creationDateKey]).creationDate)
        let restored = try await library.summaries()
        #expect(restored.first { $0.id == asset.id }?.importedAt == created)
        #expect(restored.first { $0.id == original.id }?.importedAt == nil)
        let saved = try await library.save(.init(id: asset.id, name: "再修改", frames: frames, width: asset.width, height: asset.height))
        #expect(saved.importedAt == created)
    }

    @Test func cleanupRetainsEditsAndMigratesEveryReference() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = try makeStudio()
        let slot = try #require(studio.template?.oled?.slots.first?.id)
        let frame = OledFrame(rgba: [255, 0, 0, 255], delayMs: 80)
        let library = studio.library
        let first = try await library.save(.init(name: "原件", frames: [frame], width: 1, height: 1))
        let second = try await library.save(.init(name: "另存", frames: [frame], width: 1, height: 1))
        let edited = try await library.save(.init(name: "调色", frames: [frame], recipe: .init(brightness: 0.8),
                                                  width: 1, height: 1))
        studio.assets = [second, edited, first]
        let pairs = try await library.duplicates(in: studio.displayAssets)
        try #require(pairs.count == 1)
        let pair = try #require(pairs.first)
        let keep = pair.original.id, remove = pair.copy.id
        #expect(keep == first.id || first.importedAt == second.importedAt)
        studio.assignAsset(remove, to: slot)
        studio.previewOledSlot(slot)
        studio.oledAssignments["other"] = ["A": remove]
        studio.oledPlaylists["other"] = .init(assetIDs: [remove, edited.id, keep, remove])
        await studio.cleanDuplicates(pairs)
        #expect(studio.assignedAsset(slot)?.id == keep && studio.selectedOledAssetID == keep)
        #expect(studio.oledPreviewSlot == slot && studio.oledAssignments["other"]?["A"] == keep)
        #expect(studio.oledPlaylists["other"]?.assetIDs == [keep, edited.id, keep, keep])
        #expect(try await library.duplicates(in: studio.displayAssets).isEmpty)
        let reloaded = try await OledAssetRepository(directory: library.directory).summaries()
        #expect(reloaded.contains(edited) && reloaded.contains(pair.original) && !reloaded.contains(pair.copy))
    }

    @Test func switchingDeviceCancelsPendingEmptyFolder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = try makeStudio()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        studio.importMedia([root], crop: .cover)
        let task = try #require(studio.importMediaTask)
        defer { task.cancel() }
        let batch = try await waitForBatch(studio)
        #expect(batch.files.isEmpty)
        studio.selectDevice(nil)
        await studio.operationTask?.value
        try #require(task.isCancelled)
        await task.value
        #expect(studio.folderImport.batch == nil && studio.importMediaTask == nil)
        #expect(studio.assets.isEmpty && studio.errorMessage == nil)
    }

    @Test func gridOrderIsNaturalAndKeepsUndatedAssetsLastForBothTimeOrders() {
        func item(_ name: String, _ date: Date?) -> OledAssetSummary {
            .init(id: name, name: name, frameCount: 1, durationMs: 100, contentRevision: 2, importedAt: date)
        }
        let items = [item("图10", .distantPast), item("图1", nil), item("图2", .distantFuture)]
        #expect(OledAssetSort.newest.sorted(items).map(\.name) == ["图2", "图10", "图1"])
        #expect(OledAssetSort.oldest.sorted(items).map(\.name) == ["图10", "图2", "图1"])
        #expect(OledAssetSort.nameAscending.sorted(items).map(\.name) == ["图1", "图2", "图10"])
        #expect(OledAssetSort.nameDescending.sorted(items).map(\.name) == ["图10", "图2", "图1"])
    }
}
