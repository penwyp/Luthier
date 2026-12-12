import DriverRegistry
import DriverSimulated
import Foundation
import KeyboardKit
import Testing

struct SimulatorTests {
    @Test(arguments: ["asus.rog.azoth-extreme-se.ansi", "sim.generic-60"])
    func crossTemplateCapabilities(_ id: String) async throws {
        let templates = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let registry = DriverRegistry(templates: templates)
        let device = try registry.demo(templateID: id)
        let simulator = try #require(device as? SimulatedDevice)
        let key = try #require(device.template.layout.keys.first)
        let battery = try #require(device.capability((any BatteryReporting).self))
        #expect(try await battery.readBattery().percent == 78)
        let source = try #require(device.capability((any KeyEventSource).self))
        var events = await source.events().makeAsyncIterator()

        let effects = try #require(device.capability((any OnboardEffects).self))
        let effect = LightingEffect(kind: .rainbow, color: RGB(34, 56, 78))
        try await effects.setEffect(effect)
        #expect(await events.next() == .lightingChanged)
        #expect(await simulator.snapshot().effect == effect)

        let lights = try #require(device.capability((any PerKeyLighting).self))
        let lease = try await lights.acquireDirectLighting()
        #expect(try await device.readStatus().directLighting == true)
        await #expect(throws: DeviceError.busy) { _ = try await lights.acquireDirectLighting() }
        try await lease.send([key.id: RGB(255, 0, 128)])
        #expect(await simulator.snapshot().colors[key.id] == RGB(255, 0, 128))
        try await lease.release()
        try await lease.release()
        #expect(try await device.readStatus().directLighting == false)
        await #expect(throws: DeviceError.leaseEnded) { try await lease.send([key.id: RGB(1, 2, 3)]) }

        let mapper = try #require(device.capability((any FirmwareKeymap).self))
        let mapping = FirmwareMapping(keyID: key.id, layer: .fn, action: 112)
        try await mapper.setMapping(mapping)
        #expect(await simulator.snapshot().mappings == [mapping])
        let flash = try #require(device.capability((any FlashCommit).self))
        try await flash.commitToFlash()
        #expect(await simulator.snapshot().flashSaves == 1)

        try await simulator.emit(.keys(layer: .fn, pressed: [key.id]))
        #expect(await events.next() == .keys(layer: .fn, pressed: [key.id]))

        if let spec = device.template.oled {
            let slots = try #require(device.capability((any OledSlots).self))
            let still = OledAnimation(frames: [OledFrame(rgba: [UInt8](repeating: 255, count: spec.width * spec.height * 4))])
            for slot in spec.slots {
                try await slots.upload(still, to: slot.id)
                #expect(await events.next() == .oledPage(slot.page))
                #expect(try await device.readStatus().oledPage == slot.page)
                #expect(await simulator.snapshot().selectedSlot == slot.id)
            }
            #expect(await simulator.snapshot().oledSlots.count == 2)
            try await slots.showSlot("A")
            #expect(await events.next() == .oledPage(0))
            #expect(await simulator.snapshot().selectedSlot == "A")
            #expect(device.capability((any KnobControl).self) != nil)
        } else {
            #expect(device.capability((any OledSlots).self) == nil)
            #expect(device.capability((any KnobControl).self) == nil)
        }
    }
}
