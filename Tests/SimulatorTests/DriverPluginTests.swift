import DriverRegistry
import DriverSimulated
import Foundation
import KeyboardKit
import StateStore
import Testing

struct DriverPluginTests {
    private let registry = TemplateRegistry(
        overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    )

    private struct FixturePlugin: KeyboardDriverPlugin {
        let driverID = "fixture.v2"

        func discover(template: KeyboardTemplate, rule: DeviceMatchRule,
                      store: StateStore) async throws -> DriverRegistry.Discovery {
            .init(devices: [try SimulatedDevice(template: template)])
        }

        func verifyPolicy(for template: KeyboardTemplate) throws -> Int? { 7 }
    }

    @Test func injectedPluginHandlesDiscoveryAndVerification() async throws {
        var template = try #require(registry.load().templates.first)
        template.driver = FixturePlugin().driverID
        template.id = "fixture"
        let directory = registry.overrideDirectory
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(template).write(to: directory.appendingPathComponent("fixture.json"))
        let drivers = DriverRegistry(templates: registry, plugins: [FixturePlugin()])
        #expect(try drivers.verifyAllPolicies() == [template.id: 7])
        let result = try await drivers.discover(link: .wired, includeGeneric: false)
        #expect(result.failures.isEmpty)
        #expect(result.devices.map(\.template.id) == [template.id])
        let demos = try drivers.demoTemplates()
        #expect(Set(demos.map(\.id)) == Set(try registry.load().templates.filter { $0.driver != "generic.mac.v1" }.map(\.id)))
        #expect(try drivers.demo().template == demos.first)
    }

    @Test func vendorSlotRestrictionsAreAppliedOnlyByThePlugin() throws {
        let drivers = DriverRegistry(templates: registry)
        let original = try #require(registry.load().templates.first { $0.driver == RogDriverPlugin().driverID })
        #expect(try drivers.verifyPolicy(for: original) != nil)
        var invalid = original
        invalid.oled?.slots[0].opcode = 0
        try TemplateValidator.validate(invalid)
        #expect(throws: TemplateError.self) { try drivers.verifyPolicy(for: invalid) }
        invalid = original
        invalid.oled?.slots[1].page = original.oled?.slots[0].page ?? 0
        try TemplateValidator.validate(invalid)
        #expect(throws: TemplateError.self) { try drivers.verifyPolicy(for: invalid) }
    }

    @Test func legacyCapabilitiesBridgeAndMatrixUpload() async throws {
        var template = try #require(registry.load().templates.first { $0.capabilities.knob })
        template.schema = 2
        template.oled = .init(width: 7, height: 7, maxFrames: 600, minFrameMs: 10, slots: [.init(id: "dots")],
                              kind: .dotMatrix, pixelFormat: .rgb888)
        let device = try SimulatedDevice(template: template)
        let settings = try #require(device.capability((any DeviceSettings).self))
        #expect(settings.settingDescriptors.map(\.id) == ["pollingCode", "idleSleep", "powerSaving", "lowBatteryThreshold"])
        try await settings.setSetting("idleSleep", value: .uint8(255))
        #expect(try await settings.readSettings()["idleSleep"] == .uint8(255))
        let knob = try #require(device.capability((any KnobControl).self))
        try await knob.setKnobAction(knobID: "Knob", position: 0, action: 42)
        #expect(await device.snapshot().knobActions[0] == 42)
        #expect(device.dynamicDescriptors == device.descriptors.map(\.asDynamic))
        let pixels = (0..<196).map(UInt8.init)
        let animation = OledAnimation(frames: [.init(rgba: pixels, delayMs: 10)])
        try await device.upload(animation, to: "dots")
        #expect(await device.snapshot().oledSlots["dots"] == animation)
    }
}
