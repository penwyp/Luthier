import DriverASUSRog
import Foundation
import HIDTransport
import KeyboardKit
import StateStore
import Testing

struct ProtocolTests {
    @Test func capturedInfoBatterySerialAndReceiver() throws {
        let pairs = try RogReply.pairedDevices([0xa0, 0, 1, 0, 0xf1, 0x1c, 2, 4])
        #expect(pairs.count == 1)
        #expect(pairs.first?.pid == 0x1cf1)
        #expect(pairs.first?.controlReportID == 2)
        #expect(pairs.first?.eventReportID == 4)
        let legacy = try RogReply.pairedDevices([0xa0, 0, 1, 0xf1, 0x1c, 2, 4])
        #expect(legacy == pairs)
        #expect(throws: RogProtocolError.self) { _ = try RogReply.pairedDevices([0xa0, 0, 1, 0, 0xf1]) }

        let info: [UInt8] = [0x12, 0, 0, 0, 0x04, 0, 0x07, 0, 6, 4, 3, 0x10, 0, 1, 0]
        let wired = try RogReply.info(info, link: .wired)
        #expect(wired.firmware == "7.00.04")
        #expect(wired.receiverFirmware == nil)
        #expect(wired.profileCount == 6)
        #expect(wired.effect == 4)
        #expect(wired.activeProfile == 3)
        let wireless = try RogReply.info(info, link: .receiver)
        #expect(wireless.receiverFirmware == "7.00.04")
        #expect(wireless.firmware == "1.00.10")

        let battery = try RogReply.battery([0x12, 1, 0, 0, 0, 39, 4, 2, 1, 40, 0, 0x74, 0x0f])
        #expect(battery.percent == 39)
        #expect(battery.lowBattery && battery.charging && battery.powerSaving)
        #expect(battery.lowBatteryThreshold == 40)
        #expect(battery.powerSavingCode == 2)
        #expect(battery.millivolts == 3956)
        let serial = Array("SERIAL-1".utf8) + [0]
        #expect(try RogReply.serial([0x12, 0x14, 2, 0] + serial) == "SERIAL-1")
        #expect(try RogReply.serial([0xa1, 0, 0, 0] + serial, receiver: true) == "SERIAL-1")
        #expect(RogRead.serial.frame == [0x12, 0x14, 2])
        #expect(throws: TransportError.nak) { _ = try RogReply.battery([0xff, 0xaa]) }
    }

    @Test func lightingAndKeymapVectors() throws {
        let color = RGB(1, 2, 3)
        let secondary = RGB(4, 5, 6)
        #expect(try RogFrame.lighting(LightingEffect(kind: .static, color: color)) ==
                [[0x51, 0x2c, 0, 0, 255, 80, 0, 0, 2, 1, 2, 3]])
        #expect(try RogFrame.lighting(LightingEffect(kind: .breathing, color: color, speed: 15)) ==
                [[0x51, 0x2c, 1, 0, 15, 80, 0, 255, 255, 1, 2, 3, 1, 2, 3, 0, 0, 0]])
        let rainbow = LightingEffect(kind: .rainbow, color: color, secondaryColor: secondary, direction: 3)
        #expect(try RogFrame.lighting(rainbow) == [
            [0x51, 0x2c, 4, 2, 20, 80, 0, 3, 1, 2, 0, 1, 2, 3, 100, 4, 5, 6],
            [0x51, 0x2c, 4, 1, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0],
            [0x51, 0x2c, 4, 0, 255, 0, 0, 0, 0, 0, 0],
        ])
        let quicksand = LightingEffect(kind: .quicksand, color: color, secondaryColor: secondary, direction: 6)
        #expect(try RogFrame.lighting(quicksand) == [
            [0x51, 0x2c, 7, 1, 20, 80, 0, 6, 0, 1, 2, 3, 4, 5, 6, 1, 2, 3],
            [0x51, 0x2c, 7, 0, 4, 5, 6, 1, 2, 3, 4, 5, 6, 0, 0, 0],
        ])
        for kind in EffectKind.allCases {
            let frames = try RogFrame.lighting(LightingEffect(kind: kind))
            #expect(frames.allSatisfy { $0[2] == kind.rawValue })
            #expect(frames.count == (kind == .rainbow || kind == .ripple ? 3 : kind == .quicksand ? 2 : 1))
        }
        #expect(try RogFrame.keymap(code: 123, layer: .base, action: 123) == [0x51, 0x20, 0x7b, 0, 0x7b, 0])
        #expect(try RogFrame.keymap(code: 123, layer: .fn, action: 0) == [0x51, 0x20, 0x7b, 0x9f, 0, 0])
        #expect(try RogFrame.directColors([(0x35, RGB(3, 2, 1))]) == [[0xc0, 0x81, 1, 0, 0x35, 3, 2, 1]])
        #expect(try RogFrame.knobBinding(position: 0, action: 0x01e8) == [0x71, 1, 0, 0, 7, 0xa4, 0, 0xe8, 1])
        #expect(try RogFrame.oledClock(year: 2026, month: 11, day: 17, hour: 13, minute: 5, second: 20) ==
                [0x63, 0, 0, 0, 0, 0xea, 0x07, 11, 17, 13, 5])
    }

    @Test func deviceSettingsVectorsAndWirePolicy() throws {
        let template = try template()
        let command = try #require(template.matches.first?.endpoints.first { $0.role == .command })
        let policy = RogFramePolicy.make(template: template)
        let vectors: [(actual: [UInt8], expected: [UInt8], invalid: UInt8)] = [
            (RogFrame.pollingRate(3), [0x51, 0x31, 0, 0, 3], 4),
            (RogFrame.idleSleep(255), [0x51, 0x38, 0, 0, 255], 5),
            (RogFrame.powerSaving(2), [0x51, 0x39, 0, 0, 2], 3),
            (RogFrame.lowBatteryThreshold(100), [0x51, 0x3a, 0, 0, 100], 101),
        ]
        for vector in vectors {
            #expect(vector.actual == vector.expected)
            try policy.check(endpoint: command, frame: vector.actual)
            let prefix = Array(vector.expected.prefix(2))
            #expect(throws: PolicyError.self) { try policy.check(endpoint: command, frame: prefix + [0, 0, vector.invalid]) }
            #expect(throws: PolicyError.self) { try policy.check(endpoint: command, frame: prefix + [0, 1, 0]) }
            #expect(throws: PolicyError.self) { try policy.check(endpoint: command, frame: prefix + [0, 0]) }
        }
    }

    @Test func decodesLegacyDeviceMirrorWithoutProfiles() throws {
        let json = """
        {
          "serial": "LEGACY-1",
          "dirtyRAM": true,
          "mappings": [{"keyID": "KeyA", "layer": "fn", "action": 110}],
          "settings": {"oledBrightness": 80},
          "verification": {"1.00.10": {"firmwareKeymap": "acknowledged"}}
        }
        """
        let mirror = try JSONDecoder().decode(DeviceMirror.self, from: Data(json.utf8))
        #expect(mirror.serial == "LEGACY-1")
        #expect(mirror.oledSlotTimings.isEmpty && mirror.oledSlotCalibrations.isEmpty)
        #expect(mirror.dirtyRAM(for: nil))
        #expect(mirror.mappings(for: nil) == [FirmwareMapping(keyID: "KeyA", layer: .fn, action: 110)])
        #expect(mirror.settings(for: nil) == ["oledBrightness": 80])
        #expect(mirror.verification["1.00.10"]?["firmwareKeymap"] == .acknowledged)
        #expect(mirror.profiles.isEmpty && mirror.lastConfirmedProfile == nil)
        #expect(!mirror.dirtyRAM(for: 2))
        #expect(try JSONDecoder().decode(DeviceMirror.self, from: JSONEncoder().encode(mirror)) == mirror)
        var updated = mirror
        updated.oledSlotTimings["B"] = .init(delays: [20, 200])
        updated.oledSlotCalibrations["B"] = .init(referenceFrames: 100, referenceDelayMs: 40, measuredDurationMs: 16000)
        let saved = try JSONDecoder().decode(DeviceMirror.self, from: JSONEncoder().encode(updated))
        #expect(saved == updated)
        #expect(saved.oledSlotTimings["B"]?.playbackMs(calibration: saved.oledSlotCalibrations["B"]) == 360)
    }

    @Test func rogSlotEncodesHighFrameRatesWithoutChangingLegacyDefaults() throws {
        var spec = DisplaySpec(width: 1, height: 1, maxFrames: 180, minFrameMs: 40,
                               slots: [.init(id: "A", opcode: 0x61)])
        #expect(spec.officialMaxFPS == 25 && spec.wireMaxFPS == 100 && spec.wireMinFrameMs == 10)
        let fast = (10...39).map { OledFrame(rgba: [255, 0, 0, 255], delayMs: $0) }
        let delays: [UInt8] = (10...39).flatMap { [UInt8($0), 0] }
        let mixed = OledAnimation(frames: fast + [.init(rgba: [0, 0, 0, 255], delayMs: 300)])
        let encoded = try RogDisplayEncoder.encode(mixed, spec: spec)
        #expect(Array(encoded.prefix(64)) == [31, 0] + delays + [44, 1])
        spec.slots = []
        let slotless = try RogDisplayEncoder.encode(.init(frames: fast), spec: spec)
        #expect(Array(slotless.prefix(62)) == [30, 0] + delays)
        #expect(throws: DeviceError.self) { _ = try OledEncoder.encode(mixed, w: 1, h: 1, minDelayMs: 9) }
        let matrix = DisplaySpec(width: 7, height: 7, maxFrames: 600, minFrameMs: 50, kind: .dotMatrix)
        #expect(matrix.wireMinFrameMs == 50 && matrix.wireMaxFPS == 20)
    }

    @Test func oledUploadAndEncoderVectors() throws {
        let rgba: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128]
        let encoded: [UInt8] = [0x1f, 0x00, 0x00, 0xf8, 0x10, 0x84, 0xe0, 0x07]
        #expect(try OledEncoder.encodeFrame(rgba: rgba, w: 2, h: 2) == encoded)
        let preview = try OledEncoder.quantizePreview(rgba: rgba, w: 2, h: 2)
        #expect(preview == Array(rgba.prefix(12)) + [132, 130, 132, 255])
        #expect(try OledEncoder.encodeFrame(rgba: preview, w: 2, h: 2) == encoded)
        let still = OledAnimation(frames: [OledFrame(rgba: rgba)])
        #expect(try OledEncoder.encode(still, w: 2, h: 2) == [1, 0, 0xe8, 3] + encoded)
        let animation = OledAnimation(frames: [OledFrame(rgba: rgba, delayMs: 12), OledFrame(rgba: rgba, delayMs: 300)])
        #expect(try OledEncoder.encode(animation, w: 2, h: 2) == [2, 0, 40, 0, 44, 1] + encoded + encoded)
        #expect(throws: DeviceError.self) { _ = try OledEncoder.encode(still, w: 3, h: 2) }
        let full = OledAnimation(frames: [OledFrame(rgba: [UInt8](repeating: 0, count: 184 * 97 * 4))])
        let blob = try OledEncoder.encode(full)
        #expect(blob.count == 35_700)
        for (opcode, reportSize, packetCount) in [(UInt8(0x61), 64, 616), (UInt8(0x6b), 63, 627)] {
            let packets = try RogFrame.oledPackets(opcode: opcode, blob: blob, payloadSize: reportSize)
            #expect(packets.count == packetCount)
            #expect(packets[0].count == reportSize)
            #expect(Array(packets[0].prefix(6)) == [opcode, 2, UInt8(truncatingIfNeeded: packetCount - 1), 2, 0, 0])
            #expect(Array(packets[packetCount - 1].prefix(6)) == [opcode, 2, 0, 0, 0, 0])
            #expect(packets.flatMap { $0.dropFirst(6) } == blob)
            #expect(RogFrame.oledStart(opcode: opcode, packetCount: UInt32(packetCount)) ==
                    [opcode, 1, 0, 0, UInt8(truncatingIfNeeded: packetCount), 2, 0, 0])
            try RogReply.checkOledBatch([opcode, 2, 0, 0, 0, 0, 0, 0], opcode: opcode, remaining: 0)
            #expect(throws: RogProtocolError.retryBatch) {
                try RogReply.checkOledBatch([opcode, 2, 0, 0, 0, 0, 0xff, 0xaa], opcode: opcode, remaining: 0)
            }
        }
    }

    @Test func eventVectorsAndNumberedReportFraming() throws {
        let parser = RogEventParser(template: try template())
        #expect(parser.parse([0x94]) == .oledDoubleTap)
        #expect(parser.parse([0x95]) == .oledSwipe(-1))
        #expect(parser.parse([0x96]) == .oledSwipe(1))
        #expect(parser.parse([0x93, 0, 0, 4]) == .oledPage(4))
        #expect(parser.parse([0x71, 1, 0x10]) == .keys(layer: .base, pressed: ["Escape", "KeyA"]))
        #expect(parser.parse([0x61, 0, 3]) == .keys(layer: .fn, pressed: ["Fn", "F1"]))
        #expect(parser.parse([0x72, 4]) == .knob(4))
        #expect(parser.parse([0x81, 2, 1, 77]) == .battery(percent: 77, charging: nil, link: nil))
        #expect(parser.parse([0x81, 2, 0, 1]) == .battery(percent: nil, charging: true, link: nil))
        #expect(parser.parse([0x81, 3, 0, 1]) == .battery(percent: nil, charging: nil, link: 1))
        #expect(parser.parse([0x70, 0, 0, 8]) == .profile(profile: 3, effect: nil))
        #expect(parser.parse([0x70, 8]) == .lightingChanged)
        #expect(parser.parse([0x71]) == nil)

        let matches = try template().matches
        let wired = matches[0].endpoints[0]
        let wireless = matches[1].endpoints[1]
        let event = matches[1].endpoints[2]
        let a = try ReportFraming.output([0x12, 0], endpoint: wired)
        let b = try ReportFraming.output([0x12, 0], endpoint: wireless)
        #expect(a.count == 64 && Array(a.prefix(3)) == [0x12, 0, 0])
        #expect(b.count == 64 && Array(b.prefix(3)) == [2, 0x12, 0])
        #expect(ReportFraming.input(a, reportID: 0, endpoint: wired) == a)
        #expect(ReportFraming.input(b, reportID: 2, endpoint: wireless)?.first == 0x12)
        #expect(ReportFraming.input([4, 0x94], reportID: 4, endpoint: event) == [0x94])
        #expect(ReportFraming.input([5, 0x94], reportID: 4, endpoint: event) == nil)
        #expect(throws: TransportError.invalidReportSize) { _ = try ReportFraming.output(a, endpoint: wireless) }
    }

    @Test func transportMatchesEchoAndDetectsNAK() async throws {
        let template = try template()
        let sim = SimTransport(endpoints: template.matches[0].endpoints,
                               policy: RogFramePolicy.make(template: template), classifier: RogResponseClassifier()) { _, bytes in
            bytes[1] == 0 ? [[0x90, 1], [0x12, 0, 22]] : [[0xff, 0xaa]]
        }
        var unsolicited = await sim.inputs(role: .command).makeAsyncIterator()
        #expect(try await sim.request(role: .command, payload: [0x12, 0], expectPrefix: [0x12, 0]) == [0x12, 0, 22])
        #expect(await unsolicited.next() == [0x90, 1])
        await #expect(throws: TransportError.nak) {
            _ = try await sim.request(role: .command, payload: [0x12, 1], expectPrefix: [0x12, 1])
        }
        let silent = SimTransport(endpoints: template.matches[0].endpoints, policy: RogFramePolicy.make(template: template))
        await #expect(throws: TransportError.timeout) {
            _ = try await silent.request(role: .command, payload: [0x12, 0], expectPrefix: [0x12, 0],
                                         timeout: .milliseconds(30))
        }
        await silent.inject(role: .command, payload: [0x12, 0, 99])
        await #expect(throws: TransportError.disconnected) {
            _ = try await silent.request(role: .command, payload: [0x12, 0], expectPrefix: [0x12, 0])
        }
    }

    @Test func perSerialMirrorAndStaleLease() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = StateStore(directory: dir)
        let second = StateStore(directory: dir)
        #expect(try await first.load(serial: "Demo/01").dirtyRAM == false)
        try await first.update(serial: "Demo/01") { $0.dirtyRAM = true }
        try await first.recordVerification(serial: "Demo/01", firmware: "1.00.10",
                                           operation: "oled", result: .acknowledged)
        let mirror = try await second.load(serial: "Demo/01")
        #expect(mirror.dirtyRAM)
        #expect(mirror.verification["1.00.10"]?["oled"] == .acknowledged)
        #expect(try await first.load(serial: "Demo/02").dirtyRAM == false)
        try await simulateCrash(first, second)
        let recovery = try #require(try await second.claimDirectLease(serial: "Demo/01", onlyIfStale: true))
        #expect(recovery.recovering)
        try await second.confirmDirectRelease(recovery)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("direct/Demo%2F01/direct-lease.lock").path))
    }

    private func simulateCrash(_ first: StateStore, _ second: StateStore) async throws {
        let claim = try #require(try await first.claimDirectLease(serial: "Demo/01"))
        #expect(!claim.recovering)
        await #expect(throws: StateError.leaseInUse) {
            _ = try await second.claimDirectLease(serial: "Demo/01")
        }
        withExtendedLifetime(claim) {}
    }

    private func template() throws -> KeyboardTemplate {
        let store = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return try #require(try store.load().templates.first)
    }
}
