import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct OledPlaylistTests {
    private func withDevice(_ id: String, _ test: (StudioModel, SimulatedDevice, DisplaySpec) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Playlist.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let template = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first { $0.id == id })
        let spec = try #require(template.oled)
        let device = try SimulatedDevice(template: template, uploadStepDelay: .zero)
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: .init(directory: root))
        studio.demo = true
        studio.choices = [.init(id: UUID(), device: device)]
        studio.selection = studio.choices.first?.id
        studio.assets = OledAssetRepository.builtIns + OledAssetRepository.dotMatrixBuiltIns
        defer { studio.statusTask?.cancel() }
        try await test(studio, device, spec)
    }

    @Test func monoSlotPlaysStillAnimationAndOrderedFramesWithoutMakingCopies() async throws {
        try await withDevice("sim.qmk-8layer-mono") { studio, device, spec in
            let slot = try #require(spec.slots.first?.id)
            let still = studio.assets[0]
            let movie = studio.assets[2]
            studio.oledPlaylist.assetIDs = [still.id]
            #expect(studio.oledPlaylist.stillSeconds == 3 && studio.oledPlaylist.slot == slot)
            #expect(studio.uploadTask == nil && studio.oledMode == nil)
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            let single = try #require(await device.snapshot().oledSlots[slot])
            #expect(single.frames.count == 1 && single.receipt == still.receipt)
            #expect(studio.isOledSynced(slot) && studio.activeOledSlot == slot)

            let recipe = OledRecipe(trimStart: 2, trimEnd: 7, playbackSpeed: 1.5, brightness: 0.7, zoom: 1.3)
            studio.editRecipe(recipe, for: movie.id)
            studio.oledPlaylist.assetIDs = [movie.id]
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            let edited = studio.assets[2]
            let animation = try #require(await device.snapshot().oledSlots[slot])
            #expect(animation.receipt == edited.receipt)
            #expect(animation.frames.map(\.delayMs) == edited.timeline(for: spec).map(\.delayMs))
            #expect(animation.frames.count == 6)
            let first = try await studio.renderer.frame(edited, index: 2, spec: spec)
            #expect(try #require(first.image.dataProvider?.data) as Data == Data(animation.frames[0].rgba))

            studio.oledPlaylist.assetIDs = [still.id, movie.id, still.id]
            studio.oledPlaylist.stillSeconds = 61
            #expect(studio.oledPlaylist.stillSeconds == 60)
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            let combined = try #require(await device.snapshot().oledSlots[slot])
            let held = OledFrame(rgba: single.frames[0].rgba, delayMs: 60_000)
            #expect(combined.frames == [held] + animation.frames + [held])
            #expect(studio.isOledSynced(slot) && studio.actionableOledSlots.isEmpty)
            #expect(try await studio.library.summaries().count == studio.assets.count)
            studio.oledPlaylist.assetIDs = Array(repeating: movie.id, count: spec.maxFrames / 6) + [still.id]
            let over = studio.playbackPlan(for: spec)
            #expect(over.excess == 1 && over.receipt == nil)
            let job = studio.syncJob
            studio.syncOledPlaylist()
            #expect(studio.uploadTask == nil && studio.syncJob == job)
            #expect(await device.snapshot().oledSlots[slot] == combined)
            await #expect(throws: OledMediaError.self) { try await studio.library.animationForUpload(over) }
        }
    }

    @Test func playlistReplacesOnlyTargetAndSupersedesDualSlotEvenOnReceiptHit() async throws {
        try await withDevice("asus.rog.azoth-extreme.ansi") { studio, device, spec in
            let a = studio.assets[0], b = studio.assets[1]
            studio.assignAsset(a.id, to: "A")
            studio.assignAsset(b.id, to: "B")
            studio.rotation = .init(selected: true, random: true, seconds: 30)
            studio.syncOledSlots([("A", a), ("B", b)])
            await studio.uploadTask?.value
            let original = await device.snapshot()
            let job = studio.syncJob
            studio.oledPlaylist = .init(assetIDs: [b.id], stillSeconds: 4, slot: "B")
            #expect(studio.isRotating && studio.syncJob == job)
            studio.syncOledPlaylist()
            await studio.operationTask?.value
            #expect(studio.uploadTask == nil && studio.syncJob == job)
            #expect(!studio.isRotating && !studio.dualSlotEnabled && studio.rotation.random)
            #expect(await device.snapshot().selectedSlot == "B")

            studio.rotation.selected = false
            studio.setDualSlotEnabled(true)
            await studio.operationTask?.value
            try #require(studio.isInteractionActive)
            studio.previewOledSlot("B")
            studio.oledPlaylist.assetIDs = [b.id, a.id]
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            let snapshot = await device.snapshot()
            #expect(snapshot.oledSlots["A"] == original.oledSlots["A"] && snapshot.selectedSlot == "B")
            #expect(studio.oledPreviewSlot == nil && studio.assignedAsset("B") == nil)
            #expect(studio.isPlaylistSlot("B") && studio.isOledSynced("B") && studio.actionableOledSlots.isEmpty)
            #expect(studio.oledMode == nil && !studio.dualSlotEnabled)
            let lastJob = studio.syncJob
            studio.syncOledPlaylist()
            await studio.operationTask?.value
            #expect(studio.syncJob == lastJob && studio.uploadTask == nil)

            let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: studio.defaults, library: studio.library)
            reopened.demo = true
            reopened.choices = studio.choices
            reopened.selection = studio.selection
            reopened.assets = studio.assets
            #expect(!reopened.isOledSynced("B"))
            await reopened.refreshMirror()
            await reopened.restoreDualSlotIfReady()
            #expect(reopened.oledPlaylist == studio.oledPlaylist && reopened.oledMode == nil)
            #expect(reopened.isOledSynced("B") && reopened.assignedAsset("B") == nil)
            reopened.oledPlaylist.stillSeconds = 5
            #expect(!reopened.isOledSynced("B"))
            reopened.oledPlaylist.stillSeconds = 4
            reopened.oledPlaylist.assetIDs.reverse()
            #expect(!reopened.isOledSynced("B"))
            reopened.oledPlaylist.assetIDs.reverse()
            reopened.assets[0].recipe.contrast = 1.2
            #expect(!reopened.isOledSynced("B"))
            reopened.assets[0] = a
            #expect(reopened.isOledSynced("B"))
            reopened.mirror?.interruptedOledSlots = ["B"]
            #expect(!reopened.isOledSynced("B") && !reopened.hasUploadReceipt(for: reopened.playbackPlan(for: spec), in: "B"))
            studio.assignAsset(a.id, to: "B")
            #expect(studio.actionableOledSlots == ["B"])
            studio.syncOledSlots([("B", a)])
            await studio.uploadTask?.value
            #expect(studio.isOledSynced("B") && studio.assignedAsset("B") == a && !studio.isPlaylistSlot("B"))
            #expect(await device.snapshot().oledSlots["A"] == original.oledSlots["A"])
        }
    }

    @Test func dotMatrixUsesSavedPixelsAndIsolatesDeviceSettings() async throws {
        try await withDevice("vgn.v98pro-v4-1k.ansi") { studio, device, spec in
            let slot = try #require(spec.slots.last?.id)
            studio.createPixelAsset()
            let id = try #require(studio.pixelEditor?.id)
            await studio.pixelSaveTasks[id]?.value
            let clip = try #require(OledAssetRepository.dotMatrixBuiltIns.first)
            studio.oledPlaylist = .init(assetIDs: [clip.id, id], slot: slot)
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            let uploaded = try #require(await device.snapshot().oledSlots[slot])
            #expect(uploaded.frames.map(\.delayMs) == clip.frameDelays + [3_000])
            #expect(studio.isOledSynced(slot))
            studio.paintPixel(x: 0, y: 0, color: RGB(255, 0, 0))
            #expect(!studio.isOledSynced(slot))
            await studio.pixelSaveTasks[id]?.value
            #expect(!studio.isOledSynced(slot))
            studio.demo = false
            studio.storageKey = .hardwareSerial("OTHER")
            #expect(studio.oledPlaylist.assetIDs.isEmpty && studio.slotAssignments.isEmpty)
            studio.demo = true
            #expect(studio.oledPlaylist.assetIDs == [clip.id, id])
            studio.deleteAsset(id)
            let deadline = ContinuousClock.now + .seconds(2)
            while studio.assets.contains(where: { $0.id == id }), ContinuousClock.now < deadline { await Task.yield() }
            #expect(studio.oledPlaylist.assetIDs == [clip.id] && !studio.isOledSynced(slot))
        }
    }
}
