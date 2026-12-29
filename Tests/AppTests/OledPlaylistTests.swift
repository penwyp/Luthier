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

    @Test func legacyOrderAndIndependentPreviewDraws() throws {
        let data = Data(#"{"slot":"A","assetIDs":["x","y"],"stillSeconds":2}"#.utf8)
        let list = try JSONDecoder().decode(OledPlaylist.self, from: data)
        #expect(list == .init(assetIDs: ["x", "y"], stillSeconds: 2, slot: "A"))
        var rng = FixedRotationRNG(value: .max)
        #expect(OledPlaylist.nextPreviewIndex(current: 1, count: 2, random: false, using: &rng) == 0)
        #expect(OledPlaylist.nextPreviewIndex(current: 1, count: 2, random: true, using: &rng) == 1)
    }

    @Test func randomizedUploadPreservesRosterAndFrameCount() async throws {
        try await withDevice("sim.qmk-8layer-mono") { studio, device, spec in
            let slot = studio.selectedPlaylistSlot
            let ids = [studio.assets[0].id, studio.assets[1].id, studio.assets[0].id]
            studio.oledPlaylist = .init(assetIDs: ids, slot: slot, random: true)
            for _ in 0..<2 {
                studio.syncOledPlaylist()
                await studio.uploadTask?.value
                let drawn = try #require(studio.oledPlaylist.lastSyncedAssetIDs)
                #expect(drawn.sorted() == ids.sorted())
                let plan = studio.syncedPlaybackPlan(for: spec)
                #expect(plan.assets.map(\.id) == drawn)
                #expect(studio.playbackPlan(for: spec).assets.map(\.id) == ids)
                let uploaded = try #require(await device.snapshot().oledSlots[slot])
                #expect(uploaded.frames.count == studio.playbackPlan(for: spec).frameCount)
                #expect(uploaded.receipt == plan.receipt && studio.isOledSynced(slot))
            }
            studio.oledPlaylist.stillSeconds += 1
            #expect(studio.oledPlaylist.lastSyncedAssetIDs == nil && !studio.isOledSynced(slot))
        }
    }

    @Test(arguments: ["sim.qmk-8layer-mono", "vgn.v98pro-v4-1k.ansi"])
    func independentSlotRotation(_ id: String) async throws {
        try await withDevice(id) { studio, device, spec in
            defer { studio.stopMatrixRotation() }
            let slot = try #require(spec.slots.last?.id)
            let ids = Array(studio.displayAssets.prefix(2).map(\.id))
            try #require(ids.count == 2)
            studio.appendToPlaylist(ids + [ids[0]], slot: slot)
            studio.matrixRotationDraft.slot = slot
            #expect(studio.matrixSlots == nil && studio.canApplyRotation && !studio.canApplyMatrix)
            #expect(studio.rotationChoices(for: studio.matrixRotationDraft) == ids.map { .single(slot: slot, assetID: $0) })
            for random in [false, true] {
                studio.matrixRotationDraft.random = random
                studio.runVisibleMatrixRotationPlan(timed: true)
                #expect(studio.matrixRotationSettings?.slot == slot && studio.playlistLockedForRotation(slot))
                studio.removeFromPlaylist(at: 0, slot: slot)
                #expect(studio.playlist(for: slot).assetIDs == ids + [ids[0]])
                let deadline = ContinuousClock.now + .seconds(5)
                while studio.matrixRotating && studio.nextMatrixRotationDate == nil && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                try #require(studio.nextMatrixRotationDate != nil)
                #expect(studio.activeOledSlot == slot && studio.isOledSynced(slot))
                let current = try #require(await device.snapshot().oledSlots[slot]?.receipt?.assetID)
                #expect(random ? ids.contains(current) : current == ids[0])
                studio.stopMatrixRotation()
                #expect(!studio.playlistLockedForRotation(slot))
                studio.runVisibleMatrixRotationPlan(timed: false)
                await studio.matrixRotationTask?.value
                let next = try #require(await device.snapshot().oledSlots[slot]?.receipt?.assetID)
                #expect(ids.contains(next) && next != current)
            }
            if spec.nativePresets > 0 {
                let before = await device.snapshot()
                studio.showNative(0)
                await studio.operationTask?.value
                #expect(studio.activeOledSlot == nil)
                let current = try #require(before.oledSlots[slot]?.receipt?.assetID)
                studio.oledPlaylist = .init(assetIDs: [current], slot: slot)
                studio.runVisibleMatrixRotationPlan(timed: false)
                await studio.matrixRotationTask?.value
                #expect(studio.activeOledSlot == slot && studio.currentOledSyncSlotIDs.isEmpty)
                #expect(await device.snapshot().oledSlots == before.oledSlots)
            }
        }
    }

    @Test func useAnimationNowDoesNotWriteFlashOrChangeQueues() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, _ in
            await studio.refreshStatus()
            let a = try #require(studio.displayAssets.first)
            let b = try #require(studio.displayAssets.dropFirst().first)
            let slots = try #require(studio.matrixSlots)
            studio.appendToPlaylist([b.id], slot: slots.a)
            let saved = studio.playlist(for: slots.a)
            let pair = OledAssetPair(name: "测试", a: a.id, b: b.id)
            _ = studio.addMatrixPairs([pair])
            studio.addToPairRotationQueue([pair.id])
            let before = await device.snapshot()
            studio.useOledAssetNow(a, slot: slots.a)
            await studio.uploadTask?.value
            let after = await device.snapshot()
            #expect(after.flashSaves == before.flashSaves)
            #expect(after.oledSlots[slots.a]?.receipt?.assetID == a.id)
            #expect(after.oledSlots[slots.b] == before.oledSlots[slots.b])
            #expect(studio.playlist(for: slots.a) == saved)
            #expect(studio.oledAssetPairs == [pair] && studio.pairRotationQueue == [pair])
            #expect(studio.oledBoardStartupDescription == "板载默认：未确认")
        }
    }

    @Test func boardDefaultWritesOnlyOneStandbySlotAndCommitsOnce() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, _ in
            let a = studio.assets[0], b = studio.assets[1], selected = studio.assets[2]
            let key = try #require(studio.displayPreferenceKey)
            studio.dualSlotPreferences[key] = false
            studio.assignAsset(a.id, to: "A")
            studio.assignAsset(b.id, to: "B")
            studio.syncOledSlots([("A", a), ("B", b)])
            await studio.uploadTask?.value
            try await device.commitToFlash()
            await studio.refreshStatus()
            studio.oledPlaylist = .init(assetIDs: [b.id, a.id], stillSeconds: 4, slot: "A")
            let queue = studio.oledPlaylist
            let pairs = studio.oledAssetPairs
            let rotation = studio.matrixRotationDraft
            let original = await device.snapshot()
            let standby = try #require(studio.boardDefaultOledSlot)
            #expect(standby == "A")
            studio.dualSlotPreferences[key] = true
            #expect(studio.dualSlotEnabled && studio.boardDefaultBlocker(selected) == nil)

            studio.setBoardDefaultOled(selected, slot: standby, for: studio.selection)
            await studio.uploadTask?.value

            let result = await device.snapshot()
            #expect(result.flashSaves == original.flashSaves + 1)
            #expect(result.selectedSlot == standby)
            #expect(result.oledSlots[standby]?.receipt?.assetID == selected.id)
            #expect(result.oledSlots["B"] == original.oledSlots["B"])
            #expect(studio.currentOledSyncSlotIDs == [standby])
            #expect(studio.assignedAsset("B") == b && studio.assignedAsset(standby) == selected)
            #expect(studio.oledPlaylist == queue && studio.oledAssetPairs == pairs)
            #expect(studio.matrixRotationDraft == rotation && !studio.dualSlotEnabled)
        }
    }

    @Test func boardDefaultBlocksUnrelatedEditsInterruptedSlotsAndStaleConfirmation() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, _ in
            let a = studio.assets[0]
            await studio.refreshStatus()
            let original = await device.snapshot()
            let standby = try #require(studio.boardDefaultOledSlot)
            studio.setBoardDefaultOled(a, slot: standby, for: UUID())
            #expect(studio.uploadTask == nil)

            studio.mirror?.interruptedOledSlots = ["B"]
            studio.setBoardDefaultOled(a, slot: standby, for: studio.selection)
            #expect(studio.uploadTask == nil)
            studio.mirror?.interruptedOledSlots = []

            studio.matrixRotationSettings = studio.matrixRotationDraft
            studio.setBoardDefaultOled(a, slot: standby, for: studio.selection)
            #expect(studio.uploadTask == nil)
            studio.matrixRotationSettings = nil

            studio.assignAsset(a.id, to: standby)
            studio.syncOledSlots([(standby, a)])
            await studio.uploadTask?.value
            #expect(studio.isBoardDirty)
            let beforeRejectedSave = await device.snapshot()
            studio.setBoardDefaultOled(studio.assets[1], slot: standby, for: studio.selection)
            #expect(studio.uploadTask == nil)
            let result = await device.snapshot()
            #expect(result.oledSlots == beforeRejectedSave.oledSlots && result.flashSaves == original.flashSaves)
        }
    }

    @Test func boardDefaultDoesNotCommitIfDeviceReportsDifferentProfile() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, _ in
            await studio.refreshStatus()
            let a = studio.assets[0]
            let standby = try #require(studio.boardDefaultOledSlot)
            // Model the keyboard switching Profiles independently of the host status cache.
            studio.status.activeProfile = 2
            #expect(studio.boardDefaultBlocker(a) == nil)
            studio.setBoardDefaultOled(a, slot: standby, for: studio.selection)
            await studio.uploadTask?.value
            let result = await device.snapshot()
            #expect(result.oledSlots[standby] != nil)
            #expect(result.flashSaves == 0)
            #expect(studio.message?.contains("未写入闪存") == true)
        }
    }

    @Test func boardDefaultUnavailableForOtherScreenTypes() async throws {
        try await withDevice("vgn.v98pro-v4-1k.ansi") { studio, device, spec in
            await studio.refreshStatus()
            let initial = await device.snapshot()
            #expect(studio.boardDefaultOledSlot == nil)
            studio.setBoardDefaultOled(studio.assets[0], slot: try #require(spec.slots.first?.id),
                                       for: studio.selection)
            #expect(studio.uploadTask == nil)
            #expect(await device.snapshot().flashSaves == initial.flashSaves)
        }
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

    @Test func queueSelectionPreservesLegacyPlaylistAndIndependentReceipts() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, spec in
            let a = studio.assets[0], b = studio.assets[1], clip = studio.assets[2]
            let key = try #require(studio.displayPreferenceKey)
            let legacy = OledPlaylist(assetIDs: [b.id, clip.id], stillSeconds: 6, slot: "B")
            studio.oledPlaylists[key] = legacy
            studio.appendToPlaylist([a.id, clip.id, a.id], slot: "A")
            #expect(studio.oledPlaylist == legacy)
            studio.selectedPlaylistSlot = "A"
            #expect(studio.oledPlaylist.assetIDs == [a.id, clip.id, a.id])
            studio.oledPlaylist.stillSeconds = 4
            #expect(studio.playlist(for: "B") == legacy)
            #expect(studio.slotAssignments.isEmpty && studio.syncJob == nil)
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            studio.selectPlaylist("B")
            #expect(studio.isOledSynced("A"))
            studio.syncOledPlaylist()
            await studio.uploadTask?.value
            #expect(studio.currentOledSyncSlotIDs == ["B"])
            #expect(studio.isOledSynced("A") && studio.isOledSynced("B"))
            #expect(await device.snapshot().oledSlots["A"]?.receipt == studio.playbackPlan(for: spec, slot: "A").receipt)

            let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: studio.defaults, library: studio.library)
            reopened.demo = true
            reopened.choices = studio.choices
            reopened.selection = studio.selection
            reopened.assets = studio.assets
            await reopened.refreshMirror()
            #expect(reopened.oledPlaylist == legacy)
            #expect(reopened.playlist(for: "A").stillSeconds == 4)
            reopened.oledPlaylist.assetIDs.reverse()
            #expect(reopened.isOledSynced("A") && !reopened.isOledSynced("B"))
            reopened.deleteAsset(clip.id)
            await reopened.deletingAssetsTask?.value
            #expect(reopened.playlist(for: "A").assetIDs == [a.id, a.id])
            #expect(reopened.playlist(for: "B").assetIDs == [b.id])
        }
    }

    @Test func editingAnInactiveSoloQueueDoesNotChangeSelectionOrHardware() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, _, _ in
            let a = studio.assets[0], b = studio.assets[1], c = studio.assets[2]
            studio.selectPlaylist("A")
            studio.appendToPlaylist([a.id], slot: "A")
            studio.appendToPlaylist([b.id, c.id, a.id, b.id], slot: "B")
            studio.movePlaylistItem(at: 2, by: -2, slot: "B")
            #expect(studio.playlist(for: "B").assetIDs == [a.id, b.id, c.id, b.id])
            studio.removeFromPlaylist(at: 1, slot: "B")
            studio.removeFromPlaylist(at: 9, slot: "B")
            #expect(studio.playlist(for: "B").assetIDs == [a.id, c.id, b.id])
            #expect(studio.selectedPlaylistSlot == "A" && studio.oledPlaylist.assetIDs == [a.id])
            #expect(studio.syncJob == nil && studio.slotAssignments.isEmpty)
        }
    }

    @Test func pairRotationUsesAnExplicitPersistedQueueAndSkipsUnplayableGroups() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, _ in
            defer { studio.stopMatrixRotation() }
            let a = studio.assets[0], b = studio.assets[1], c = studio.assets[2]
            let outside = OledAssetPair(name: "Never rotate", a: a.id, b: a.id)
            let first = OledAssetPair(name: "First", a: b.id, b: c.id)
            let second = OledAssetPair(name: "Second", a: a.id, b: b.id)
            let broken = OledAssetPair(name: "Repair me", a: c.id, b: "missing")
            studio.oledAssetPairs = [outside, first, second, broken]
            #expect(studio.pairRotationQueue.isEmpty && studio.rotationCandidateCount(for: .pair) == 0)
            let blank = await device.snapshot()
            studio.changeMatrix(scope: .pair, random: false)
            await studio.matrixRotationTask?.value
            #expect(await device.snapshot().oledSlots == blank.oledSlots)
            #expect(studio.slotAssignments.isEmpty)

            #expect(studio.addToPairRotationQueue([second.id, broken.id, first.id, second.id, UUID()]) == 3)
            #expect(studio.pairRotationQueue == [second, broken, first])
            #expect(studio.rotationChoices(for: .pair) == [.pair(second), .pair(first)])
            studio.movePairRotationQueueItem(at: 2, by: -2)
            #expect(studio.pairRotationQueue == [first, second, broken])
            studio.movePairRotationQueue(fromOffsets: IndexSet(integer: 2), toOffset: 1)
            #expect(studio.pairRotationQueue == [first, broken, second])
            #expect(studio.rotationChoices(for: .pair) == [.pair(first), .pair(second)])

            studio.changeMatrix(scope: .pair, random: false)
            await studio.matrixRotationTask?.value
            #expect(studio.matrixLastRow[.pair] == first.id)
            let initial = await device.snapshot()
            #expect(initial.oledSlots["A"]?.receipt == b.receipt && initial.oledSlots["B"]?.receipt == c.receipt)
            studio.changeMatrix(scope: .pair, random: true)
            await studio.matrixRotationTask?.value
            #expect(studio.matrixLastRow[.pair] == second.id)
            let next = await device.snapshot()
            #expect(next.oledSlots["A"]?.receipt == a.receipt && next.oledSlots["B"]?.receipt == b.receipt)

            let firstDevice = try #require(studio.displayPreferenceKey)
            studio.demo = false
            studio.storageKey = .hardwareSerial("ANOTHER")
            let otherDevice = try #require(studio.displayPreferenceKey)
            #expect(firstDevice != otherDevice && studio.pairRotationQueue.isEmpty)
            studio.addToPairRotationQueue([first.id])
            studio.demo = true
            #expect(studio.pairRotationQueue == [first, broken, second])

            let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: studio.defaults, library: studio.library)
            reopened.demo = true
            reopened.choices = studio.choices
            reopened.selection = studio.selection
            reopened.assets = studio.assets
            #expect(reopened.pairRotationQueue == [first, broken, second])
            reopened.removeFromPairRotationQueue([second.id])
            #expect(reopened.oledAssetPairs.contains(second))
            #expect(reopened.pairRotationQueue == [first, broken])
            reopened.oledAssetPairs.removeAll { $0.id == first.id }
            #expect(reopened.pairRotationQueue == [broken] && reopened.rotationCandidateCount(for: .pair) == 0)
            #expect(reopened.oledPairQueues[otherDevice] == nil)
            reopened.statusTask?.cancel()
        }
    }

    @Test func timerDraftSurvivesReopeningAndRunningPlanLocksOnlyItsSource() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, spec in
            defer { studio.stopMatrixRotation() }
            let roles = try #require(studio.matrixSlots)
            let x = studio.assets[0], y = studio.assets[1], z = studio.assets[2]
            studio.appendToPlaylist([x.id], slot: roles.a)
            studio.matrixRotationDraft = .init(scope: .a, random: true, minutes: 15)
            let original = studio.matrixRotationDraft
            let initial = await device.snapshot()
            studio.runVisibleMatrixRotationPlan(timed: true)
            #expect(studio.matrixRotationTask == nil && !studio.matrixRotating)
            #expect(await device.snapshot() == initial)

            studio.appendToPlaylist([y.id], slot: roles.a)
            studio.runVisibleMatrixRotationPlan(timed: true)
            #expect(studio.matrixRotationSettings == original)
            #expect(studio.visibleMatrixRotationPlan == original)
            studio.matrixRotationDraft = .init(scope: .pair, random: false, minutes: 5)
            #expect(studio.visibleMatrixRotationPlan == original)
            let deadline = ContinuousClock.now + .seconds(5)
            while studio.matrixRotating && studio.nextMatrixRotationDate == nil && ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(studio.nextMatrixRotationDate != nil)
            studio.appendToPlaylist([z.id], slot: roles.a)
            studio.appendToPlaylist([z.id], slot: roles.b)
            #expect(studio.playlist(for: roles.a).assetIDs == [x.id, y.id])
            #expect(studio.playlist(for: roles.b).assetIDs == [z.id])
            #expect(studio.playbackPlan(for: spec, slot: roles.b).assets.map(\.id) == [z.id])

            let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: studio.defaults, library: studio.library)
            reopened.demo = true
            reopened.choices = studio.choices
            reopened.selection = studio.selection
            reopened.assets = studio.assets
            defer { reopened.statusTask?.cancel() }
            #expect(reopened.visibleMatrixRotationPlan == original)
            #expect(reopened.matrixRotationTask == nil && !reopened.matrixRotating)
            studio.stopMatrixRotation()
            #expect(studio.visibleMatrixRotationPlan == original)
            studio.appendToPlaylist([z.id], slot: roles.a)
            #expect(studio.playlist(for: roles.a).assetIDs == [x.id, y.id, z.id])

            let row1 = OledAssetPair(name: "In roster", a: x.id, b: y.id)
            let row2 = OledAssetPair(name: "Also in roster", a: y.id, b: z.id)
            let outside = OledAssetPair(name: "Library only", a: z.id, b: x.id)
            studio.oledAssetPairs = [row1, row2, outside]
            studio.addToPairRotationQueue([row1.id, row2.id])
            studio.matrixRotationDraft = .init(scope: .pair, random: false, minutes: 5)
            studio.runVisibleMatrixRotationPlan(timed: true)
            #expect(studio.pairDefinitionLocked(row1.id) && !studio.pairDefinitionLocked(outside.id))
            studio.removeFromPairRotationQueue([row1.id])
            #expect(studio.pairRotationQueue.map(\.id) == [row1.id, row2.id])
            studio.oledAssetPairs[2].name = "Unrelated edit"
            #expect(studio.matrixRotating)
            studio.oledAssetPairs[0].b = z.id
            #expect(!studio.matrixRotating && studio.nextMatrixRotationDate == nil)
        }
    }

    @Test func timedChangesUseSoloQueuesOrWholePairsAndHonorRoleSwap() async throws {
        try await withDevice("asus.rog.azoth-extreme-se.ansi") { studio, device, _ in
            defer { studio.stopMatrixRotation() }
            let x = studio.assets[0], y = studio.assets[1], z = studio.assets[2]
            let pair = OledAssetPair(name: "Together", a: x.id, b: y.id)
            let next = OledAssetPair(name: "Next", a: y.id, b: z.id)
            studio.oledAssetPairs = [pair, next]
            #expect(studio.rotationCandidateCount(for: .pair) == 0)
            studio.addToPairRotationQueue([pair.id, next.id])
            #expect(studio.rotationCandidateCount(for: .pair) == 2)
            #expect(studio.rotationCandidateCount(for: .a) == 0)
            #expect(studio.rotationCandidateCount(for: .b) == 0)
            studio.appendToPlaylist([z.id, x.id, x.id], slot: "A")
            studio.appendToPlaylist([x.id, y.id], slot: "B")
            #expect(studio.rotationCandidateCount(for: .a) == 2)
            #expect(studio.rotationCandidateCount(for: .b) == 2)
            studio.changeMatrix(scope: .pair, random: false)
            await studio.matrixRotationTask?.value
            let baseline = await device.snapshot()
            #expect(baseline.oledSlots["A"]?.receipt == x.receipt && baseline.oledSlots["B"]?.receipt == y.receipt)
            #expect(studio.currentOledSyncSlotIDs == ["A", "B"])

            studio.changeMatrix(scope: .a, random: false, every: 5)
            let deadline = ContinuousClock.now + .seconds(5)
            while studio.matrixRotating && studio.nextMatrixRotationDate == nil && ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(studio.matrixRotationSettings?.scope == .a && studio.nextMatrixRotationDate != nil)
            studio.stopMatrixRotation()
            #expect(studio.nextMatrixRotationDate == nil && !studio.matrixRotating)
            let standby = await device.snapshot()
            #expect(standby.oledSlots["A"]?.receipt == z.receipt)
            #expect(standby.oledSlots["B"] == baseline.oledSlots["B"])
            #expect(studio.currentOledSyncSlotIDs == ["A"])

            studio.changeMatrix(scope: .b, random: true)
            await studio.matrixRotationTask?.value
            let trigger = await device.snapshot()
            #expect(trigger.oledSlots["A"] == standby.oledSlots["A"])
            #expect(trigger.oledSlots["B"]?.receipt == x.receipt)
            #expect(studio.currentOledSyncSlotIDs == ["B"])

            studio.dualSlotSwapped = true
            #expect(studio.playbackRoleTitle("A") == "触发" && studio.playbackRoleTitle("B") == "待机")
            studio.changeMatrix(scope: .a, random: false)
            await studio.matrixRotationTask?.value
            let swapped = await device.snapshot()
            #expect(swapped.oledSlots["A"] == trigger.oledSlots["A"])
            #expect(swapped.oledSlots["B"]?.receipt == y.receipt)
            studio.changeMatrix(scope: .pair, random: true)
            await studio.matrixRotationTask?.value
            let both = await device.snapshot()
            #expect(both.oledSlots["B"]?.receipt == x.receipt && both.oledSlots["A"]?.receipt == y.receipt)
            #expect(studio.matrixLastRow[.pair] == pair.id)
            #expect(both.flashSaves == baseline.flashSaves)
        }
    }
}
