import DriverASUSRog
import Foundation
import HIDTransport
import KeyboardKit
import os
import StateStore
import Testing

struct RogDeviceTests {
    @Test func startupRecoveryWritesOnlyForAnUnownedMarker() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)
        let serial = "TEST-1"
        let (device, probe, _) = try await connect(store: store)

        try await device.recoverDirectLighting()
        #expect(probe.withLock { $0.directTransitions }.isEmpty)
        let claim = try #require(try await store.claimDirectLease(serial: serial))
        await #expect(throws: StateError.leaseInUse) { try await device.recoverDirectLighting() }
        #expect(probe.withLock { $0.directTransitions }.isEmpty)
        try await store.confirmDirectRelease(claim)

        // Use a fresh store so the above claim can stay alive through the ownership assertion.
        let staleStore = StateStore(directory: directory.appendingPathComponent("stale"))
        try await leaveStaleMarker(store: staleStore, serial: serial)
        let (reconnected, staleProbe, _) = try await connect(store: staleStore)
        try await reconnected.recoverDirectLighting()
        try await reconnected.recoverDirectLighting()
        #expect(staleProbe.withLock { $0.directTransitions } == [false])
        #expect(try await staleStore.claimDirectLease(serial: serial, onlyIfStale: true) == nil)
    }

    @Test func staleLeaseRecoveryAndExplicitFlash() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)
        let serial = "TEST-1"
        try await leaveStaleMarker(store: store, serial: serial)

        let (device, probe, _) = try await connect(store: store)
        let light = try #require(device.capability((any PerKeyLighting).self))
        let lease = try await light.acquireDirectLighting()
        #expect(probe.withLock { $0.directTransitions } == [false, true])
        try await lease.send(["KeyA": RGB(1, 2, 3)])
        #expect(probe.withLock { $0.directPackets } == [[0xc0, 0x81, 1, 0, 11, 1, 2, 3]])
        await #expect(throws: DeviceError.busy) { try await device.commitToFlash() }
        try await lease.release()
        #expect(probe.withLock { $0.directTransitions } == [false, true, false])
        #expect(try await store.claimDirectLease(serial: serial, onlyIfStale: true) == nil)

        let mapping = FirmwareMapping(keyID: "KeyA", layer: .fn, action: 110)
        try await device.setMapping(mapping)
        #expect(try await store.load(serial: serial).dirtyRAM)
        #expect(try await store.load(serial: serial).mappings == [mapping])
        #expect(probe.withLock { $0.flashWrites } == 0)
        try await device.commitToFlash()
        #expect(try await store.load(serial: serial).dirtyRAM == false)
        #expect(probe.withLock { $0.flashWrites } == 1)
    }

    @Test func oledTransferBatchesRetryAndFinalize() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (device, probe, _) = try await connect(store: StateStore(directory: directory))
        let spec = try #require(device.template.oled)
        let still = OledAnimation(frames: [
            OledFrame(rgba: [UInt8](repeating: 0, count: spec.width * spec.height * 4)),
        ])
        try await device.upload(still, to: "B")
        #expect(probe.withLock { $0.transferStart } == [0x6b, 1, 0, 0, 104, 2, 0, 0])
        #expect(probe.withLock { $0.packetIndices.count } == 636)
        #expect(probe.withLock { $0.packetIndices.prefix(20) } == probe.withLock { $0.packetIndices.dropFirst(20).prefix(20) })
        #expect(probe.withLock { $0.packetIndices.last } == 0)
        #expect(probe.withLock { $0.completedSlots } == [0x6b])
        #expect(probe.withLock { $0.flashWrites } == 0)
    }

    @Test func profileCommandAndInterruptedUploadRemainSafe() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)
        let (device, probe, _) = try await connect(store: store)
        try await device.selectProfile(6)
        #expect(probe.withLock { $0.profileCommand } == [0x51, 0, 0, 0, 6])
        await #expect(throws: DeviceError.invalidArgument("profile index")) { try await device.selectProfile(7) }
        #expect(try await store.load(serial: "TEST-1").dirtyRAM == false)

        let spec = try #require(device.template.oled)
        let receipt = OledUploadReceipt(assetID: "test", contentRevision: 22, recipeRevision: 3)
        let still = OledAnimation(frames: [OledFrame(rgba: [UInt8](repeating: 0, count: spec.width * spec.height * 4))],
                                  receipt: receipt)
        let updates = OSAllocatedUnfairLock(initialState: [OledUploadProgress]())
        let upload = Task {
            try await device.upload(still, to: "B") { progress in
                updates.withLock { $0.append(progress) }
                if progress.completedPackets > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await upload.value }
        #expect(updates.withLock { $0.map(\.completedPackets) } == [0, 20])
        #expect(probe.withLock { $0.completedSlots }.isEmpty)
        #expect(try await store.load(serial: "TEST-1").interruptedOledSlots == ["B"])
        #expect(try await store.load(serial: "TEST-1").oledReceipts.isEmpty)
        #expect(try await store.load(serial: "TEST-1").oledSlotTimings.isEmpty)
        await #expect(throws: DeviceError.self) { try await device.showSlot("B") }
        await #expect(throws: DeviceError.self) { try await device.showOledPage(4) }
        await #expect(throws: DeviceError.self) { try await device.setOledPage(4, enabled: true) }
        await #expect(throws: DeviceError.self) { try await device.commitToFlash() }
        #expect(probe.withLock { $0.completedSlots }.isEmpty)
        try await device.upload(still, to: "B")
        #expect(probe.withLock { $0.completedSlots } == [0x6b])
        #expect(try await store.load(serial: "TEST-1").interruptedOledSlots?.isEmpty == true)
        #expect(try await store.load(serial: "TEST-1").oledReceipts["B"] == receipt)
        #expect(try await store.load(serial: "TEST-1").oledSlotTimings["B"] ==
            OledSlotUploadTiming(frameCount: 1, totalDelayMs: 1000, averageDelayMs: 1000))
        let rgba = still.frames[0].rgba
        try await device.upload(.init(frames: [.init(rgba: rgba, delayMs: 5), .init(rgba: rgba, delayMs: 301)]), to: "A")
        let timings = try await store.load(serial: "TEST-1").oledSlotTimings
        #expect(timings["A"]?.frameCount == 2 && timings["A"]?.totalDelayMs == 311 && timings["A"]?.averageDelayMs == 156)
        #expect(timings["B"]?.totalDelayMs == 1000)
    }

    @Test func disconnectedUploadPersistsOnlyItsOwnInterruptionAndAllowsBlackResetOnNewSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)
        let (device, probe, _) = try await connect(store: store)
        let spec = try #require(device.template.oled)
        let black = OledFrame(rgba: (0..<(spec.width * spec.height * 4)).map { $0 % 4 == 3 ? 255 : 0 })
        let a = OledUploadReceipt(assetID: "known-A", contentRevision: 1, recipeRevision: 1)
        let b = OledUploadReceipt(assetID: "known-B", contentRevision: 2, recipeRevision: 1)
        let interrupted = OledUploadReceipt(assetID: "attempt-B", contentRevision: 3, recipeRevision: 1)
        try await device.upload(.init(frames: [black], receipt: a), to: "A")
        try await device.upload(.init(frames: [black], receipt: b), to: "B")
        let acknowledged = try await store.load(serial: "TEST-1")

        probe.withLock { $0.failTransferOpcode = 0x6b }
        await #expect(throws: TransportError.io(-73)) {
            try await device.upload(.init(frames: [black], receipt: interrupted), to: "B")
        }
        await #expect(throws: TransportError.disconnected) { _ = try await device.readBasicStatus() }
        let reopenedStore = StateStore(directory: directory)
        let (reconnected, newProbe, _) = try await connect(store: reopenedStore)
        let journal = try await reopenedStore.load(serial: "TEST-1")
        #expect(journal.interruptedOledSlots == ["B"])
        #expect(journal.interruptedOledReceipts == ["B": interrupted])
        #expect(journal.oledReceipts == ["A": a])
        #expect(journal.oledSlotTimings["A"] == acknowledged.oledSlotTimings["A"])
        #expect(newProbe.withLock { $0.completedSlots.isEmpty && $0.flashWrites == 0 })
        await #expect(throws: DeviceError.self) { try await reconnected.showSlot("B") }
        await #expect(throws: DeviceError.self) { try await reconnected.commitToFlash() }

        try await reconnected.upload(.init(frames: [black]), to: "B")
        let reset = try await reopenedStore.load(serial: "TEST-1")
        #expect(reset.interruptedOledSlots?.isEmpty == true && reset.interruptedOledReceipts.isEmpty)
        #expect(reset.oledReceipts == ["A": a] && reset.oledFrameCounts["B"] == 1)
        #expect(newProbe.withLock { $0.completedSlots } == [0x6b])

        let replacement = OledUploadReceipt(assetID: "another-group-B", contentRevision: 4, recipeRevision: 1)
        try await reconnected.upload(.init(frames: [black], receipt: replacement), to: "B")
        let completed = try await reopenedStore.load(serial: "TEST-1")
        #expect(completed.oledReceipts == ["A": a, "B": replacement])
        #expect(completed.oledSlotTimings["A"] == acknowledged.oledSlotTimings["A"])
        #expect(newProbe.withLock { $0.completedSlots == [0x6b, 0x6b] && $0.flashWrites == 0 })
    }

    @Test(.timeLimit(.minutes(1))) func physicalProfileEventRoutesWritesAndFlashToThatProfile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)
        let (device, probe, transport) = try await connect(store: store)
        let first = FirmwareMapping(keyID: "KeyA", layer: .fn, action: 110)
        let second = FirmwareMapping(keyID: "KeyA", layer: .fn, action: 112)
        try await device.setMapping(first)
        var mirror = try await store.load(serial: "TEST-1")
        #expect(mirror.dirtyRAM(for: 1))
        #expect(!mirror.dirtyRAM(for: 2))
        #expect(mirror.mappings(for: 1) == [first])
        #expect(mirror.mappings(for: 2).isEmpty)

        var events = await device.events().makeAsyncIterator()
        var otherSubscriber = await device.events().makeAsyncIterator()
        await transport.inject(role: .events, payload: [0x70, 0, 0, 4])
        #expect(await events.next() == .profile(profile: 2, effect: nil))
        try await device.setMapping(second)
        #expect(await otherSubscriber.next() == .profile(profile: 2, effect: nil))
        mirror = try await store.load(serial: "TEST-1")
        #expect(mirror.lastConfirmedProfile == 2)
        #expect(mirror.dirtyRAM(for: 1) && mirror.dirtyRAM(for: 2))
        #expect(mirror.mappings(for: 1) == [first])
        #expect(mirror.mappings(for: 2) == [second])
        #expect(probe.withLock { $0.profileCommand }.isEmpty)

        try await device.commitToFlash()
        mirror = try await store.load(serial: "TEST-1")
        #expect(mirror.dirtyRAM(for: 1))
        #expect(!mirror.dirtyRAM(for: 2))
        #expect(mirror.dirtyRAM)
        #expect(mirror.mappings(for: 1) == [first])
        #expect(mirror.mappings(for: 2) == [second])
        #expect(probe.withLock { $0.flashWrites } == 1)
    }

    @Test func deviceSettingsEnforceLinkAndValueBeforeWriting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let wiredStore = StateStore(directory: directory.appendingPathComponent("wired"))
        let receiverStore = StateStore(directory: directory.appendingPathComponent("receiver"))
        let (wired, wiredProbe, _) = try await connect(store: wiredStore, restrictFastPollingToWired: true)
        let (receiver, receiverProbe, _) = try await connect(store: receiverStore, link: .receiver, restrictFastPollingToWired: true)
        try await wired.setPollingRate(3)
        #expect(wiredProbe.withLock { $0.settingsFrames } == [[0x51, 0x31, 0, 0, 3]])
        await #expect(throws: DeviceError.invalidArgument("polling rate")) { try await receiver.setPollingRate(3) }
        await #expect(throws: DeviceError.invalidArgument("polling rate")) { try await receiver.setPollingRate(1) }
        await #expect(throws: DeviceError.invalidArgument("idle sleep")) { try await receiver.setIdleSleep(5) }
        await #expect(throws: DeviceError.invalidArgument("power saving")) { try await receiver.setPowerSaving(3) }
        await #expect(throws: DeviceError.invalidArgument("low battery threshold")) { try await receiver.setLowBatteryThreshold(101) }
        #expect(receiverProbe.withLock { $0.settingsFrames }.isEmpty)

        try await receiver.setPollingRate(0)
        try await receiver.setIdleSleep(255)
        try await receiver.setPowerSaving(2)
        try await receiver.setLowBatteryThreshold(40)
        #expect(receiverProbe.withLock { $0.settingsFrames } == [
            [0x51, 0x31, 0, 0, 0], [0x51, 0x38, 0, 0, 255], [0x51, 0x39, 0, 0, 2], [0x51, 0x3a, 0, 0, 40],
        ])
        let mirror = try await receiverStore.load(serial: "TEST-1")
        #expect(mirror.settings == ["pollingCode": 0, "idleSleep": 255, "powerSaving": 2, "lowBatteryThreshold": 40])
        #expect(mirror.settings(for: 1).isEmpty)
        #expect(mirror.dirtyRAM(for: 1))
        #expect(receiverProbe.withLock { $0.flashWrites } == 0)
    }

    private func connect(store: StateStore, link: DeviceLink = .wired, restrictFastPollingToWired: Bool = false)
        async throws -> (RogDevice, OSAllocatedUnfairLock<Probe>, SimTransport) {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        var template = try #require(try registry.load().templates.first)
        if restrictFastPollingToWired {
            template.capabilities.pollingRates = [
                PollingOption(code: 0, hz: 1_000, links: [.wired, .receiver]),
                PollingOption(code: 3, hz: 8_000, links: [.wired]),
            ]
        }
        let match = try #require(template.matches.first { $0.link == link })
        var fixture = Probe()
        if link == .receiver {
            let pid = try #require(match.pairedPid)
            let command = try #require(match.endpoints.first { $0.role == .command }?.reportId)
            let events = try #require(match.endpoints.first { $0.role == .events }?.reportId)
            fixture.pairedReply = [0xa0, 0, 1, 0, UInt8(truncatingIfNeeded: pid), UInt8(pid >> 8), command, events]
        }
        let probe = OSAllocatedUnfairLock(initialState: fixture)
        let transport = SimTransport(endpoints: match.endpoints, policy: RogFramePolicy.make(template: template),
                                     classifier: RogResponseClassifier()) { _, frame in
            if probe.withLock({ $0.failTransferOpcode == frame[0] && frame[1] == 2 }) {
                throw TransportError.io(-73)
            }
            return probe.withLock { $0.reply(to: frame) }
        }
        let device = try await RogDevice.connect(template: template, rule: match, transport: transport, store: store)
        return (device, probe, transport)
    }

    private func leaveStaleMarker(store: StateStore, serial: String) async throws {
        let claim = try #require(try await store.claimDirectLease(serial: serial))
        #expect(!claim.recovering)
    }

    private struct Probe: Sendable {
        var pairedReply: [UInt8] = []
        var settingsFrames: [[UInt8]] = []
        var directTransitions: [Bool] = []
        var directPackets: [[UInt8]] = []
        var profileCommand: [UInt8] = []
        var flashWrites = 0
        var transferStart: [UInt8] = []
        var failTransferOpcode: UInt8?
        var packetIndices: [Int] = []
        var completedSlots: [UInt8] = []
        var askedRetry = false
        var packetCount = 0

        mutating func reply(to frame: [UInt8]) -> [[UInt8]] {
            switch (frame[0], frame[1]) {
            case (0xa0, 0):
                return [pairedReply]
            case (0xa1, 0):
                return [[0xa1, 0, 0, 0] + Array("RECEIVER-1".utf8) + [0]]
            case (0x12, 0):
                return [[0x12, 0, 0, 0, 0x10, 0, 1, 0, 6, 0, 1, 0x10, 0, 1, 0]]
            case (0x12, 0x14):
                return [[0x12, 0x14, 2, 0] + Array("TEST-1".utf8) + [0]]
            case (0x74, 0):
                directTransitions.append(frame[4] == 1)
            case (0x27, 0):
                return [[0x27, 0, 0, 0, directTransitions.last == true ? 1 : 0]]
            case (0xc0, 0x81):
                directPackets.append(Array(frame.prefix(4 + Int(frame[2]) * 4)))
                return [[0xc0, 0x82, frame[2]]]
            case (0x51, 0):
                profileCommand = Array(frame.prefix(5))
            case (0x51, 0x31), (0x51, 0x38), (0x51, 0x39), (0x51, 0x3a):
                settingsFrames.append(Array(frame.prefix(5)))
            case (0x50, 0x55):
                flashWrites += 1
            case (0x6b, 1), (0x61, 1):
                transferStart = Array(frame.prefix(8))
                packetCount = Int(frame[4]) | (Int(frame[5]) << 8)
            case (0x6b, 2), (0x61, 2):
                let index = Int(frame[2]) | (Int(frame[3]) << 8)
                packetIndices.append(index)
                guard index == 0 || (packetCount - index).isMultiple(of: 20) else { return [] }
                let bytes = Array(frame.prefix(6))
                if !askedRetry {
                    askedRetry = true
                    return [bytes + [0xff, 0xaa]]
                }
                return [bytes + [0, 0]]
            case (0x6b, 3), (0x61, 3):
                completedSlots.append(frame[0])
            default: break
            }
            return [Array(frame.prefix(2))]
        }
    }
}
