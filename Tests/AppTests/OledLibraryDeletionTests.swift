import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct OledLibraryDeletionTests {
    @Test func deletesOnlySuccessfulLocalTargetsAndKeepsHardwareAndRepairableGroups() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "LibraryDeletion.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let template = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.id == "asus.rog.azoth-extreme-se.ansi"
        })
        let device = try SimulatedDevice(template: template, uploadStepDelay: .zero)
        let library = OledAssetRepository(directory: root)
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: library)
        studio.demo = true
        studio.choices = [.init(id: UUID(), device: device)]
        studio.selection = studio.choices.first?.id
        defer { studio.statusTask?.cancel(); studio.stopMatrixRotation() }
        let invalid = OledAssetSummary(id: "not-a-uuid", name: "invalid", frameCount: 1, durationMs: 100, contentRevision: 1)
        studio.assets = OledAssetRepository.builtIns + [invalid]
        let a = studio.assets[0], b = studio.assets[1], keep = studio.assets[2]
        let pair = OledAssetPair(name: "Keep for repair", a: a.id, b: b.id)
        studio.oledAssetPairs = [pair]
        studio.applyMatrixPair(pair, scope: .pair)
        await studio.matrixRotationTask?.value
        let before = await device.snapshot()
        #expect(before.oledSlots["A"]?.receipt == a.receipt)
        studio.slotAssignments["B"] = invalid.id
        studio.oledPlaylist.assetIDs = [a.id, keep.id, b.id, invalid.id, keep.id, a.id]

        studio.uploadTask = Task {}
        studio.deleteAssets([a.id])
        #expect(studio.deletingAssetsTask == nil)
        studio.uploadTask = nil
        studio.deleteAssets([a.id, b.id, invalid.id, "unknown"])
        #expect(!studio.canDeleteAssets)
        await studio.deletingAssetsTask?.value
        #expect(studio.canDeleteAssets)
        #expect(!studio.assets.contains(a) && !studio.assets.contains(b))
        #expect(studio.assets.contains(invalid))
        #expect(studio.slotAssignments == ["B": invalid.id])
        #expect(studio.oledPlaylist.assetIDs == [keep.id, invalid.id, keep.id])
        #expect(studio.oledAssetPairs == [pair])
        #expect(studio.errorMessage?.contains("invalid") == true)
        let after = await device.snapshot()
        #expect(before.oledSlots == after.oledSlots)
        #expect(before.flashSaves == after.flashSaves)
        let restored = try await library.summaries()
        #expect(!restored.contains { $0.id == a.id || $0.id == b.id })
        #expect(restored.contains { $0.id == keep.id })
    }
}
