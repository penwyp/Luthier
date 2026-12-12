import DriverRegistry
import DriverVgn
import Foundation
import HIDTransport
import KeyboardKit
import os
import StateStore
import Testing

struct VgnDriverTests {
    private let registry = TemplateRegistry(
        overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    )

    private func board() throws -> KeyboardTemplate {
        try #require(registry.load().templates.first { $0.id == "vgn.v98pro-v4-8k.ansi" })
    }

    @Test func rowMajorRGBAndTimingAreReversible() throws {
        let pixels = (0..<49).flatMap { [UInt8($0), 120, 240, 255] as [UInt8] }
        let rgb = (0..<49).flatMap { [UInt8($0), 120, 240] as [UInt8] }
        #expect(try VgnDotMatrixEncoder.encodeFrame(rgba: pixels) == rgb)
        #expect(try VgnDotMatrixEncoder.decodeFrame(rgb) == pixels)
        let a = OledFrame(rgba: pixels, delayMs: 50)
        let b = OledFrame(rgba: Array(repeating: 255, count: 196), delayMs: 65_535)
        let single = try VgnDotMatrixEncoder.encode(.init(frames: [a]))
        #expect(single == [1, 0, 50, 0] + rgb)
        #expect(try VgnDotMatrixEncoder.decode(single).frames == [a])
        let animation = OledAnimation(frames: [a, b])
        let data = try VgnDotMatrixEncoder.encode(animation)
        let expected: [UInt8] = [2, 0, 50, 0, 255, 255] + rgb + Array(repeating: 255, count: 147)
        #expect(data == expected)
        #expect(try VgnDotMatrixEncoder.decode(data) == animation)
        let spec = DisplaySpec(width: 2, height: 1, maxFrames: 3, minFrameMs: 10, kind: .dotMatrix, pixelFormat: .rgb888)
        let strip = OledAnimation(frames: [.init(rgba: [1, 2, 3, 255, 4, 5, 6, 255], delayMs: 20)])
        let encoded = try VgnDotMatrixEncoder.encode(strip, spec: spec)
        #expect(try VgnDotMatrixEncoder.decode(encoded, spec: spec) == strip)
        for frames in [[], [OledFrame(rgba: [1], delayMs: 50)], [OledFrame(rgba: pixels, delayMs: 49)],
                       [OledFrame(rgba: pixels, delayMs: 65_536)], Array(repeating: a, count: 61)] {
            #expect(throws: DeviceError.self) { try VgnDotMatrixEncoder.encode(.init(frames: frames)) }
        }
        for invalid in [[], [0, 0], Array(data.dropLast()), data + [1], [1, 0, 49, 0] + rgb] {
            #expect(throws: DeviceError.self) { try VgnDotMatrixEncoder.decode(invalid) }
        }
        #expect(throws: DeviceError.self) { try VgnDotMatrixEncoder.decodeFrame([], width: .max, height: 2) }
    }

    @Test func registryVerifiesBothVendorsAndRejectsTamperedMatches() throws {
        let drivers = DriverRegistry(templates: registry)
        let checks = try drivers.verifyAllPolicies()
        #expect(Set(checks.keys) == ["asus.rog.azoth-extreme.ansi", "asus.rog.azoth-extreme-se.ansi",
                                     "vgn.v98pro-v4-1k.ansi", "vgn.v98pro-v4-8k.ansi"])
        #expect(checks.values.allSatisfy { $0 > 0 })
        var template = try board()
        template.matches[0].vid = 123
        #expect(throws: TemplateError.self) { try drivers.verifyPolicy(for: template) }
        template = try board()
        template.matches[1].receiverTopology = .sharedMultiDevice
        #expect(throws: TemplateError.self) { try drivers.verifyPolicy(for: template) }
        template = try board()
        template.oled?.pixelFormat = .rgb565
        #expect(throws: TemplateError.self) { try drivers.verifyPolicy(for: template) }
    }

    @Test func pendingCaptureNeverReachesTransport() async throws {
        let plugin = VgnDriverPlugin()
        #expect(plugin.commandTable.verificationState == .pendingCapture(note: "待完成 V98Pro V4 实机 USB/2.4G 协议抓包标定"))
        #expect(plugin.commandTable.opcodes.isEmpty)
        #expect(VgnError.pendingCapture.localizedDescription.contains("抓包标定后开启硬件写入"))
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let responder: SimTransport.Responder = { _, _ in writes.withLock { $0 += 1 }; return [] }
        for template in try registry.load().templates(driver: plugin.driverID) {
            for rule in template.matches {
                let result = try await plugin.discover(template: template, rule: rule, store: StateStore())
                #expect(result.devices.isEmpty && result.failures.isEmpty)
                // Count calls before the transport policy, even if framing itself would fail.
                let spy = FramePolicy(denyReason: { _, _ in writes.withLock { $0 += 1 }; return nil },
                                      allowRejection: { _, _ in nil })
                let transport = SimTransport(endpoints: rule.endpoints, policy: spy, responder: responder)
                let device = try plugin.connect(template: template, rule: rule, transport: transport)
                #expect(device.identity.receiverTopology == rule.resolvedReceiverTopology)
                #expect(try await device.readStatus().unavailable.first?.contains("抓包") == true)
                let actions: [@Sendable () async throws -> Void] = [
                    { try await device.setSetting("osMode", value: .option("macOS")) },
                    { try await device.setPollingRate(3) }, { try await device.setIdleSleep(2) },
                    { try await device.setPowerSaving(1) }, { try await device.setLowBatteryThreshold(20) },
                    { try await device.setEffect(.init(kind: .breathing)) },
                    { try await device.setEffect(.init(effectID: "neon")) },
                    { _ = try await device.acquireDirectLighting() },
                    { try await device.setMapping(.init(keyID: "KeyA", layer: .base, action: .disabled)) },
                    { try await device.setSOCDPairs([]) }, { try await device.setMacros([]) },
                    { try await device.upload(.init(frames: []), to: "emotion-a") },
                    { try await device.showSlot("emotion-a") }, { try await device.showNativePreset(1) },
                    { try await device.setOledPage(1, enabled: true) }, { try await device.showOledPage(1) },
                    { try await device.selectProfile(1) }, { try await device.commitToFlash() },
                    { _ = try await device.readSettings() }, { _ = try await device.readBattery() },
                    { _ = try await device.readDynamicEffect() },
                ]
                for action in actions { await #expect(throws: VgnError.pendingCapture) { try await action() } }
            }
        }
        #expect(writes.withLock { $0 } == 0)
    }

    @Test func pendingCaptureRejectsOutputAndFeatureBeforeResponder() async throws {
        let plugin = VgnDriverPlugin()
        let templates = try registry.load().templates(driver: plugin.driverID)
        try #require(!templates.isEmpty)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let reason = VgnError.pendingCapture.description
        for template in templates {
            try #require(!template.matches.isEmpty)
            let policy = VgnFramePolicy.make(template: template, commandTable: plugin.commandTable)
            for rule in template.matches {
                let transport = SimTransport(endpoints: rule.endpoints, policy: policy, responder: { _, _ in
                    calls.withLock { $0 += 1 }
                    return []
                })
                var endpoint = try plugin.commandTable.endpoint(for: rule)
                await #expect(throws: PolicyError.forbidden(endpoint: endpoint, frameHex: "01", reason: reason)) {
                    try await transport.send(role: .command, payload: [1])
                }
                endpoint.reportType = .feature
                await #expect(throws: PolicyError.forbidden(endpoint: endpoint, frameHex: "01", reason: reason)) {
                    try await transport.sendFeature(role: .command, payload: [1])
                }
            }
        }
        #expect(calls.withLock { $0 } == 0)
    }

    @Test func malformedTableAndFramesFailClosed() throws {
        let template = try board()
        let rule = try #require(template.matches.first)
        let table = Fixture.table(.feature)
        let endpoint = try table.endpoint(for: rule)
        let policy = VgnFramePolicy.make(template: template, commandTable: table)
        let opcode = try #require(table.opcodes[.profile])
        let valid: [UInt8] = [opcode, 1, 0, 0, 0, 1, 0, 1, 0, 1]
        try policy.check(endpoint: endpoint, frame: valid)
        var wrong = endpoint
        wrong.reportType = .output
        #expect(throws: PolicyError.self) { try policy.check(endpoint: wrong, frame: valid) }
        for invalid in [[], [opcode], Array(valid.dropLast()), valid + [0], Array(valid.dropLast()) + [0]] {
            #expect(throws: PolicyError.self) { try policy.check(endpoint: endpoint, frame: invalid) }
        }
        var opcodes = table.opcodes
        opcodes[.dfu] = opcode
        let conflict = VgnCommandTable(verificationState: table.verificationState, reportType: .feature,
                                       reportID: table.reportID, featureSize: table.featureSize, opcodes: opcodes,
                                       ack: table.ack, nak: table.nak, event: table.event)
        #expect(throws: TemplateError.self) { try VgnDriverPlugin(commandTable: conflict).verifyPolicy(for: template) }
        let blocked = VgnFramePolicy.make(template: template, commandTable: conflict)
        #expect(throws: PolicyError.self) { try blocked.check(endpoint: endpoint, frame: valid) }
    }

    @Test(arguments: [HIDReportType.feature, .output])
    func verifiedFixtureRoundTrips(_ type: HIDReportType) async throws {
        let template = try board()
        let rule = try #require(template.matches.first { $0.link == .receiver })
        let table = Fixture.table(type)
        let endpoint = try table.endpoint(for: rule)
        let policy = VgnFramePolicy.make(template: template, commandTable: table)
        let classifier = VgnResponseClassifier(commandTable: table)
        let fixture = OSAllocatedUnfairLock(initialState: Fixture())
        let sim = SimTransport(endpoints: [endpoint], policy: policy, classifier: classifier) { endpoint, payload in
            try fixture.withLock { try $0.respond(to: payload, endpoint: endpoint, table: table) }
        } featureResponder: { _, id, length in
            #expect(id == table.reportID && length == table.featureSize)
            return fixture.withLock {
                $0.reads += 1
                return (id.map { [$0] } ?? []) + $0.reply
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(directory: directory)
        let key = DeviceStorageKey.userAssigned(UUID())
        let plugin = VgnDriverPlugin(commandTable: table)
        #expect(try plugin.verifyPolicy(for: template) != nil)
        let device = try plugin.connect(template: template, rule: rule, transport: sim, store: store,
                                        usbSerial: "RECEIVER", locationID: 42, storageKey: key)
        #expect(device.identity.serial == nil && device.identity.transportSerial == "RECEIVER")
        #expect(device.identity.receiverTopology == .dedicatedSingleDevice && device.identity.locationID == 42)
        #expect(device.directLightingProfile.restoreDelay == .zero)
        #expect(device.capability((any KnobControl).self) == nil)
        let settings = try #require(device.capability((any DeviceSettings).self))
        let effects = try #require(device.capability((any OnboardEffects).self))
        let advanced = try #require(device.capability((any AdvancedKeyControl).self))
        #expect(effects.dynamicDescriptors == template.dynamicEffects)
        #expect(settings.settingDescriptors == template.dynamicSettings)
        #expect(advanced.advancedKeyCapability == template.advancedKeys)
        var events = await sim.inputs(role: .command).makeAsyncIterator()
        #expect(try await device.readStatus().activeProfile == 1)
        if type == .output {
            await sim.inject(role: .command, payload: [0])
            #expect(await events.next() == [Fixture.event])
        }
        #expect(try await device.readBattery().percent == 84)
        try await device.selectProfile(2)
        #expect(try await device.readStatus().activeProfile == 2)
        try await settings.setPollingRate(6)
        try await settings.setSetting("debounceMs", value: .int(12))
        #expect(try await settings.readSettings() == ["pollingCode": .uint8(6), "debounceMs": .int(12)])
        let effect = DynamicEffectValue(effectID: "music", customValues: ["sensitivity": .int(42)])
        try await effects.setEffect(effect)
        #expect(try await effects.readDynamicEffect() == effect)
        let lease = try await device.acquireDirectLighting()
        try await lease.send(["KeyA": RGB(3, 2, 1)])
        await #expect(throws: DeviceError.busy) { try await device.commitToFlash() }
        try await lease.release()
        let mapping = FirmwareMapping(keyID: "KeyA", layer: .layer(3),
                                      action: .modTap(tapUsage: 4, holdUsage: 225, termMs: 160))
        try await device.setMapping(mapping)
        let pairs = [SOCDPair(id: "ad", keyA: "KeyA", keyB: "KeyD", resolution: .neutral)]
        let macros = [MacroDefinition(id: "m", name: "A", steps: [.init(usage: 4, isDown: true, delayMs: 20)])]
        try await advanced.setSOCDPairs(pairs)
        try await advanced.setMacros(macros)
        let receipt = OledUploadReceipt(assetID: "pixels", contentRevision: 3, recipeRevision: 1)
        let frame = OledFrame(rgba: Array(repeating: 255, count: 196), delayMs: 80)
        let animation = OledAnimation(frames: Array(repeating: frame, count: 5), receipt: receipt)
        let progress = OSAllocatedUnfairLock(initialState: [Double]())
        try await device.upload(animation, to: "emotion-b") { update in progress.withLock { $0.append(update.fraction) } }
        #expect(progress.withLock { $0 } == [0, 0.5, 1])
        try await device.showSlot("emotion-b")
        try await device.showNativePreset(6)
        try await device.setOledPage(1, enabled: true)
        try await device.showOledPage(1)
        try await device.commitToFlash()
        let saved = try await store.load(key: key)
        #expect(saved.oledReceipts["emotion-b"] == receipt)
        #expect(saved.profiles[2]?.mappings == [mapping])
        #expect(saved.profiles[2]?.socdPairs == pairs && saved.profiles[2]?.macros == macros)
        #expect(!saved.dirtyRAM)

        let snapshot = fixture.withLock { $0 }
        #expect(snapshot.types == [type])
        #expect(snapshot.reads == (type == .feature ? snapshot.writes : 0))
        #expect(snapshot.commands[.upload] == [1] + (try VgnDotMatrixEncoder.encode(animation)))
        #expect(snapshot.commands[.directColors]?.suffix(3) == [3, 2, 1])
        #expect(try snapshot.decode(.mapping, as: FirmwareMapping.self) == mapping)
        #expect(try snapshot.decode(.macros, as: [MacroDefinition].self) == macros)
        #expect(try snapshot.decode(.socdPairs, as: [SOCDPair].self) == pairs)
        for command in [VgnCommand.reset, .dfu, .firmwareUpdate] {
            let opcode = try #require(table.opcodes[command])
            await #expect(throws: PolicyError.self) {
                try await sim.send(role: .command, payload: [opcode, 1, 0, 0, 0, 1, 0, 1, 0, 42])
            }
        }
        await #expect(throws: PolicyError.self) { try await sim.send(role: .command, payload: [255, 0]) }
        await #expect(throws: DeviceError.self) { try await device.setSetting("debounceMs", value: .int(17)) }
        await #expect(throws: DeviceError.self) { try await device.showNativePreset(7) }
        #expect(fixture.withLock { $0.writes } == snapshot.writes)
        fixture.withLock { $0.rejectNext = true }
        await #expect(throws: TransportError.nak) { try await device.setMapping(.init(keyID: "KeyA", layer: .layer(3), action: .disabled)) }
        #expect(try await store.load(key: key).profiles[2]?.mappings == [mapping])
        let reconnected = try plugin.connect(template: template, rule: rule, transport: sim, store: store, storageKey: key)
        let conflict = FirmwareAction.socd(.init(partnerKeyID: "KeyD", resolution: .neutral))
        await #expect(throws: DeviceError.self) {
            try await reconnected.setMapping(.init(keyID: "KeyW", layer: .base, action: conflict))
        }
        #expect(fixture.withLock { $0.writes } == snapshot.writes + 1)
        fixture.withLock { $0.rejectNext = true }
        await #expect(throws: TransportError.nak) { try await reconnected.upload(animation, to: "emotion-b") }
        let interrupted = try await store.load(key: key)
        #expect(interrupted.oledReceipts["emotion-b"] == nil)
        await #expect(throws: DeviceError.self) { try await reconnected.showSlot("emotion-b") }
        await #expect(throws: DeviceError.self) { try await reconnected.showOledPage(2) }
        await #expect(throws: DeviceError.self) { try await reconnected.setOledPage(2, enabled: true) }
        await #expect(throws: DeviceError.self) { try await device.commitToFlash() }
        #expect(fixture.withLock { $0.writes } == snapshot.writes + 2)
        try await reconnected.setOledPage(2, enabled: false)
        try await reconnected.upload(animation, to: "emotion-b")
        try await reconnected.showOledPage(2)
        #expect(try await store.load(key: key).oledReceipts["emotion-b"] == receipt)
    }
}

// All numbers below belong exclusively to this in-memory test fixture.
private struct Fixture {
    static let event: UInt8 = 203
    static func table(_ type: HIDReportType) -> VgnCommandTable {
        let opcodes = Dictionary(uniqueKeysWithValues: VgnCommand.allCases.enumerated().map { ($0.element, UInt8($0.offset + 1)) })
        return .init(verificationState: .verified(captureRef: "test-fixture"), reportType: type,
                     reportID: type == .feature ? 7 : nil, featureSize: 512, opcodes: opcodes,
                     ack: 201, nak: 202, event: event)
    }

    var reply: [UInt8] = []
    var reads = 0
    var writes = 0
    var types = Set<HIDReportType>()
    var rejectNext = false
    var commands: [VgnCommand: [UInt8]] = [:]
    var profile: UInt8 = 1
    var settings: [UInt8: [String: SettingValue]] = [:]

    func decode<T: Decodable>(_ command: VgnCommand, as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: Data(commands[command] ?? []))
    }

    mutating func respond(to frame: [UInt8], endpoint: EndpointDescriptor, table: VgnCommandTable) throws -> [[UInt8]] {
        writes += 1
        types.insert(endpoint.reportType)
        guard let command = table.opcodes.first(where: { $0.value == frame[0] })?.key else { throw TransportError.invalidRequest }
        let index = Int(frame[3]) + 256 * Int(frame[4])
        let length = Int(frame[7]) + 256 * Int(frame[8])
        var response: [UInt8] = []
        if !rejectNext {
            if index == 0 { commands[command] = [] }
            commands[command, default: []] += frame[9..<9 + length]
            let encoder = JSONEncoder()
            switch command {
            case .status:
                var status = DeviceStatus()
                status.activeProfile = profile
                response = Array(try encoder.encode(status))
            case .profile: profile = frame[9]
            case .battery: response = Array(try encoder.encode(BatteryInfo(percent: 84)))
            case .setting:
                let changes = try decode(.setting, as: [String: SettingValue].self)
                settings[profile, default: [:]].merge(changes) { _, new in new }
            case .readSettings: response = Array(try encoder.encode(settings[profile, default: [:]]))
            case .readEffect: response = commands[.effect] ?? []
            default: break
            }
        }
        reply = [rejectNext ? 202 : 201] + Array(frame.prefix(5))
        rejectNext = false
        reply += [UInt8(truncatingIfNeeded: response.count), UInt8(response.count >> 8)] + response
        // A stale NAK must not complete this request. The event must reach subscribers.
        return endpoint.reportType == .feature ? [] : [[202, frame[0], 0, 0, 0, 0], [Self.event], reply]
    }
}
