import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct OledRecoveryTests {
    private func withDevice(_ test: (StudioModel, SimulatedDevice, DisplaySpec) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "OledRecovery.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let template = try #require(try TemplateRegistry(overrideDirectory: directory).load().templates
            .first { $0.id == "asus.rog.azoth-extreme-se.ansi" })
        let spec = try #require(template.oled)
        let simulator = try SimulatedDevice(template: template, uploadStepDelay: .milliseconds(20))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: .init(directory: directory))
        studio.demo = true
        studio.choices = [.init(id: UUID(), device: simulator)]
        studio.selection = studio.choices.first?.id
        studio.assets = OledAssetRepository.builtIns
        defer { studio.statusTask?.cancel() }
        try await test(studio, simulator, spec)
    }

    private func cancelInFlight(_ studio: StudioModel, slot: String) async throws {
        let task = try #require(studio.uploadTask)
        let deadline = ContinuousClock.now + .seconds(4)
        while studio.isUploading, ContinuousClock.now < deadline {
            if case let .uploading(progress, _) = studio.syncJob?.items.first(where: { $0.slotID == slot })?.state,
               progress.completedPackets > 0, progress.completedPackets < progress.totalPackets {
                studio.cancelUpload()
                await task.value
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("transfer did not advance while it was cancellable")
        studio.cancelUpload()
        await task.value
    }

    @Test func cancelledPairThenExplicitBlackCanApplyAnotherGroupWithoutSavingToFlash() async throws {
        try await withDevice { studio, simulator, _ in
            let still = studio.assets[0], other = studio.assets[1], movie = studio.assets[2]
            studio.assignAsset(other.id, to: "B")
            studio.syncOledSlots([("B", other)], showAfterSync: false)
            await studio.uploadTask?.value
            studio.oledAssetPairs = [.init(name: "First", a: still.id, b: movie.id),
                                     .init(name: "Second", a: still.id, b: other.id)]
            let first = studio.oledAssetPairs[0], second = studio.oledAssetPairs[1]
            studio.applyMatrixPair(first, scope: .pair)
            let deadline = ContinuousClock.now + .seconds(1)
            while studio.uploadTask == nil, studio.matrixRotationTask != nil, ContinuousClock.now < deadline {
                await Task.yield()
            }
            try await cancelInFlight(studio, slot: "B")
            await studio.matrixRotationTask?.value
            let acknowledged = try #require(await simulator.snapshot().oledSlots["A"])
            #expect(acknowledged.receipt == still.receipt && studio.mirror?.oledReceipts["A"] == still.receipt)
            #expect(studio.interruptedSlots == ["B"] && studio.mirror?.oledReceipts["B"] == nil)
            #expect(studio.mirror?.interruptedOledReceipts["B"] == movie.receipt)
            #expect(!studio.canSaveKeyboard && studio.canResetInterruptedSlot("B"))
            studio.saveKeyboard()
            #expect(await simulator.snapshot().flashSaves == 0)

            studio.resetInterruptedSlot("B")
            await studio.uploadTask?.value
            let reset = await simulator.snapshot()
            #expect(reset.oledSlots["A"] == acknowledged && reset.oledSlots["B"]?.receipt == nil)
            #expect(reset.oledSlots["B"]?.frames.first?.rgba.prefix(4) == [0, 0, 0, 255])
            #expect(studio.interruptedSlots.isEmpty && studio.mirror?.interruptedOledReceipts.isEmpty == true)
            #expect(studio.slotAssignments["B"] == movie.id && !studio.isOledSynced("B"))
            #expect(studio.oledAssetPairs == [first, second] && studio.canApplyMatrix)

            studio.applyMatrixPair(second, scope: .pair)
            await studio.matrixRotationTask?.value
            let result = await simulator.snapshot()
            #expect(studio.currentOledSyncSlotIDs.contains("B"))
            #expect(result.oledSlots["A"] == acknowledged && result.oledSlots["B"]?.receipt == other.receipt)
            #expect(studio.isOledSynced("A") && studio.isOledSynced("B"))
            #expect(result.flashSaves == 0)
        }
    }

    @Test func retryReusesRandomOrderWithoutDrawingAgain() async throws {
        try await withDevice { studio, simulator, spec in
            let ids = studio.assets.prefix(3).map(\.id)
            studio.oledPlaylist = .init(assetIDs: ids, slot: "B", random: true)
            studio.syncOledPlaylist()
            let order = try #require(studio.oledPlaylist.lastSyncedAssetIDs)
            let receipt = try #require(studio.syncedPlaybackPlan(for: spec).receipt)
            try await cancelInFlight(studio, slot: "B")
            studio.selectPlaylist("A")
            try #require(studio.canRetryInterruptedSlot("B"))
            studio.retryInterruptedSlot("B")
            await studio.uploadTask?.value
            #expect(studio.playlist(for: "B").lastSyncedAssetIDs == order)
            #expect(await simulator.snapshot().oledSlots["B"]?.receipt == receipt)
            #expect(studio.isOledSynced("B") && studio.interruptedSlots.isEmpty)
        }
    }

    @Test func reopenedModelRetriesRecordedQueueEvenWhenAnotherQueueIsSelected() async throws {
        try await withDevice { studio, simulator, spec in
            let still = studio.assets[0], other = studio.assets[1]
            studio.assignAsset(still.id, to: "A")
            studio.syncOledSlots([("A", still)], showAfterSync: false)
            await studio.uploadTask?.value
            studio.oledPlaylist = .init(assetIDs: [other.id, still.id], stillSeconds: 1, slot: "B")
            let expected = try #require(studio.playbackPlan(for: spec, slot: "B").receipt)
            studio.syncOledPlaylist()
            try await cancelInFlight(studio, slot: "B")
            studio.selectPlaylist("A")
            let paused = await simulator.snapshot()
            let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: studio.defaults, library: studio.library)
            reopened.demo = true
            reopened.choices = studio.choices
            reopened.selection = studio.selection
            reopened.assets = studio.assets
            defer { reopened.statusTask?.cancel() }
            await reopened.refreshMirror()
            await reopened.restoreDualSlotIfReady()
            #expect(await simulator.snapshot() == paused && reopened.uploadTask == nil)
            #expect(reopened.selectedPlaylistSlot == "A" && reopened.interruptedSlots == ["B"])
            #expect(reopened.mirror?.interruptedOledReceipts["B"] == expected)
            #expect(reopened.canRetryInterruptedSlot("B") && !reopened.canRetryInterruptedSlot("A"))
            // Reordering the queue is a different write, even if it still targets B.
            let originalQueue = reopened.playlist(for: "B")
            reopened.selectPlaylist("B")
            reopened.oledPlaylist.assetIDs.reverse()
            reopened.selectPlaylist("A")
            #expect(!reopened.canRetryInterruptedSlot("B"))
            reopened.retryInterruptedSlot("B")
            #expect(reopened.uploadTask == nil)
            #expect(await simulator.snapshot() == paused)
            reopened.oledPlaylist = originalQueue
            reopened.selectPlaylist("A")

            reopened.retryInterruptedSlot("B")
            await reopened.uploadTask?.value
            let recovered = await simulator.snapshot()
            #expect(recovered.flashSaves == 0 && recovered.oledSlots["A"] == paused.oledSlots["A"])
            #expect(recovered.oledSlots["B"]?.receipt == expected && reopened.isOledSynced("B"))
            #expect(reopened.selectedPlaylistSlot == "A" && reopened.interruptedSlots.isEmpty)
        }
    }

    @Test func exactSingleRetryRestagesAfterAcknowledgementAndRejectsRecipeOrMissingIntent() async throws {
        try await withDevice { studio, simulator, _ in
            let replacement = studio.assets[0], movie = studio.assets[2]
            studio.assignAsset(movie.id, to: "B")
            studio.syncOledSlots([("B", movie)], showAfterSync: false)
            try await cancelInFlight(studio, slot: "B")
            let marker = studio.mirror?.interruptedOledReceipts["B"]
            #expect(marker == movie.receipt)
            studio.assets[2].recipeRevision += 1
            studio.assets[2].recipe.brightness = 0.75
            #expect(!studio.canRetryInterruptedSlot("B"))
            studio.assets[2] = movie
            studio.mirror?.interruptedOledReceipts["B"] = nil
            #expect(!studio.canRetryInterruptedSlot("B") && studio.canResetInterruptedSlot("B"))
            studio.mirror?.interruptedOledReceipts["B"] = marker
            studio.assignAsset(replacement.id, to: "B")
            studio.retryInterruptedSlot("B")
            #expect(studio.slotAssignments["B"] == replacement.id)
            let retry = try #require(studio.uploadTask)
            await retry.value
            #expect(studio.slotAssignments["B"] == movie.id && studio.isOledSynced("B"))
            #expect(await simulator.snapshot().oledSlots["B"]?.receipt == movie.receipt)
            #expect(await simulator.snapshot().flashSaves == 0)
        }
    }
}
