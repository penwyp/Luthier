import DriverRegistry
import DriverSimulated
import Foundation
import KeyboardKit
import os
import Testing

struct UniversalSimulatorTests {
    private func demo(_ id: String) throws -> SimulatedDevice {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = DriverRegistry(templates: TemplateRegistry(overrideDirectory: directory))
        return try #require(registry.demo(templateID: id) as? SimulatedDevice)
    }

    @Test(arguments: ["vgn.v98pro-v4-8k.ansi", "vgn.v98pro-v4-1k.ansi"])
    func vgnEffectsAndSettings(_ id: String) async throws {
        let device = try demo(id)
        let effects = try #require(device.capability((any OnboardEffects).self))
        #expect(effects.dynamicDescriptors == device.template.dynamicEffects)
        let music = DynamicEffectValue(effectID: "music", brightness: 52, customValues: ["sensitivity": .int(73)])
        try await effects.setEffect(music)
        #expect(try await effects.readDynamicEffect() == music)
        await #expect(throws: DeviceError.self) {
            try await effects.setEffect(.init(effectID: "music", customValues: ["sensitivity": .int(101)]))
        }
        #expect(await device.snapshot().dynamicEffect == music)

        let settings = try #require(device.capability((any DeviceSettings).self))
        let defaults = Dictionary(uniqueKeysWithValues: settings.settingDescriptors.map { ($0.id, $0.defaultValue) })
        #expect(try await settings.readSettings() == defaults)
        #expect(await device.readStatus().pollingCode == 3)
        let rate = try #require(device.template.capabilities.pollingRates?.last)
        try await settings.setPollingRate(rate.code)
        #expect(try await settings.readSettings()["pollingCode"] == .uint8(rate.code))
        try await settings.setSetting("pollingCode", value: .uint8(1))
        try await settings.setIdleSleep(255)
        try await settings.setSetting("powerSaving", value: .uint8(2))
        try await settings.setLowBatteryThreshold(40)
        try await settings.setSetting("debounceMs", value: .int(9))
        try await settings.setSetting("osMode", value: .option("macOS"))
        let values = try await settings.readSettings()
        #expect(values["idleSleep"] == .uint8(255))
        #expect(values["lowBatteryThreshold"] == .uint8(40))
        #expect(values["debounceMs"] == .int(9))
        #expect(values["osMode"] == .option("macOS"))
        let status = await device.readStatus()
        #expect(status.pollingCode == 1)
        #expect(status.battery?.idle == 255)
        #expect(status.battery?.powerSavingCode == 2)
        #expect(status.battery?.lowBatteryThreshold == 40)
        await #expect(throws: DeviceError.self) { try await settings.setPollingRate(rate.code + 1) }

        try await device.commitToFlash()
        try await device.selectProfile(2)
        #expect(try await settings.readSettings() == defaults)
        try await device.selectProfile(1)
        #expect(try await settings.readSettings() == values)
        let legacy = LightingEffect(kind: .breathing, color: .init(2, 3, 4))
        try await effects.setEffect(legacy)
        #expect(try await effects.readDynamicEffect() == DynamicEffectValue(legacy))
        try await settings.setPowerSaving(0)
        try await device.discardRAMChanges()
        #expect(try await effects.readDynamicEffect() == music)
        #expect(try await settings.readSettings() == values)
        #expect(try await device.readBattery().powerSavingCode == 2)
    }

    @Test func vgnAdvancedActionsAndProfilePersistence() async throws {
        let template = try demo("vgn.v98pro-v4-8k.ansi").template
        let flash = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: flash) }
        let device = try SimulatedDevice(template: template, keymapFlashURL: flash)
        let advanced = try #require(device.capability((any AdvancedKeyControl).self))
        let keymap = try #require(device.capability((any FirmwareKeymap).self))
        let macro = MacroDefinition(id: "m", name: "Tab", steps: [
            .init(usage: 43, isDown: true, delayMs: 0), .init(usage: 43, isDown: false, delayMs: 20),
        ])
        let pairs: [SOCDPair] = [
            .init(id: "ad", keyA: "KeyA", keyB: "KeyD", resolution: .neutral),
            .init(id: "as", keyA: "KeyA", keyB: "KeyS", resolution: .firstInputPriority, layer: .fn),
        ]
        try await advanced.setMacros([macro])
        try await advanced.setSOCDPairs(pairs)
        let mappings: [FirmwareMapping] = [
            .init(keyID: "KeyA", layer: .base, action: .socd(.init(partnerKeyID: "KeyD", resolution: .neutral))),
            .init(keyID: "KeyD", layer: .fn, action: .modTap(tapUsage: 7, holdUsage: 225, termMs: 150)),
            .init(keyID: "KeyA", layer: .layer(2), action: .dks(.init(down1: 4, down2: 5, up1: 6, up2: 7))),
            .init(keyID: "KeyD", layer: .layer(2), action: .toggle(usage: 7)),
            .init(keyID: "KeyA", layer: .layer(3), action: .rapidSelect(partnerKeyID: "KeyD")),
            .init(keyID: "KeyS", layer: .layer(3), action: .macro(id: macro.id, name: macro.name)),
        ]
        for mapping in mappings { try await keymap.setMapping(mapping) }
        await #expect(throws: DeviceError.self) {
            try await advanced.setSOCDPairs(pairs + [.init(id: "ds", keyA: "KeyD", keyB: "KeyS", resolution: .neutral)])
        }
        await #expect(throws: DeviceError.self) {
            try await keymap.setMapping(.init(keyID: "KeyS", layer: .base,
                                              action: .socd(.init(partnerKeyID: "KeyD", resolution: .neutral))))
        }
        await #expect(throws: DeviceError.self) { try await advanced.setMacros([macro, macro]) }
        try await device.commitToFlash()
        try await device.selectProfile(2)
        let fresh = await device.snapshot()
        #expect(fresh.mappings.isEmpty && fresh.socdPairs.isEmpty && fresh.macros.isEmpty)
        try await device.selectProfile(1)
        #expect(await device.snapshot().mappings == mappings)
        try await advanced.setSOCDPairs([])
        try await keymap.setMapping(.init(keyID: "KeyS", layer: .layer(3), action: .restoreDefault))
        try await advanced.setMacros([])
        try await device.discardRAMChanges()
        let restored = await device.snapshot()
        #expect(restored.mappings == mappings)
        #expect(restored.socdPairs == pairs)
        #expect(restored.macros == [macro])
        #expect(!restored.dirtyRAM)
        let reopened = try SimulatedDevice(template: template, keymapFlashURL: flash)
        let persisted = await reopened.snapshot()
        #expect(persisted.macros == [macro] && persisted.socdPairs == pairs && persisted.mappings == mappings)
        try await reopened.selectProfile(2)
        #expect(await reopened.snapshot().macros.isEmpty)
    }

    @Test func aliceKnobsAreIndependent() async throws {
        let device = try demo("sim.alice-dual-knob")
        let control = try #require(device.capability((any KnobControl).self))
        #expect(control.options(for: "right").directions == ["逆时针", "按下", "顺时针"])
        try await control.setKnobAction(position: 1, action: 0xbb)
        try await control.setKnobAction(knobID: "right", position: 1, action: 0xbc)
        try await control.setKnobMode(knobID: "left", mode: 1)
        try await control.setKnobMode(knobID: "right", mode: 4)
        try await control.setKnobMode(1, enabled: true)
        try await control.setKnobMode(knobID: "right", mode: 4, enabled: true)
        await #expect(throws: DeviceError.self) { try await control.setKnobMode(knobID: "unknown", mode: 0) }
        try await device.selectProfile(2)
        #expect(await device.snapshot().knobs["right"]?.actions.isEmpty == true)
        try await device.selectProfile(1)
        let state = await device.snapshot()
        #expect(state.knobActions == [1: 0xbb])
        #expect(state.knobs["left"]?.actions == state.knobActions)
        #expect(state.knobs["right"]?.actions == [1: 0xbc])
        #expect(state.status.knobMode == 1)
        #expect(state.knobs["right"]?.mode == 4)
        #expect(state.enabledKnobModes == [1])
        #expect(state.knobs["right"]?.enabledModes == [4])
    }

    @Test func qmkLayersAreIndependent() async throws {
        let device = try demo("sim.qmk-8layer-mono")
        let actions: [FirmwareAction] = [
            .layerSwitch(.momentary, targetLayer: 7), .transparent, .disabled, .consumer(0xe9),
            .key(4), .key(5), .key(6), .key(7),
        ]
        for (index, action) in actions.enumerated() {
            try await device.setMapping(.init(keyID: "KeyA", layer: .layer(UInt8(index)), action: action))
        }
        await #expect(throws: DeviceError.self) {
            try await device.setMapping(.init(keyID: "KeyA", layer: .base, action: .layerSwitch(.to, targetLayer: 8)))
        }
        #expect(await device.snapshot().mappings.map(\.action) == actions)
        try await device.setMapping(.init(keyID: "KeyA", layer: .fn, action: .restoreDefault))
        #expect(await device.snapshot().mappings.map(\.layer.index) == [0, 2, 3, 4, 5, 6, 7])
    }

    @Test func hallEffectSettingsRespectRangeAndStep() async throws {
        let device = try demo("sim.hall-effect-65")
        let settings = try #require(device.capability((any DeviceSettings).self))
        try await settings.setSetting("actuationPoint", value: .double(1.8))
        try await settings.setSetting("rapidTrigger", value: .double(0.1))
        try await settings.setSetting("socdMode", value: .option("lastInputPriority"))
        await #expect(throws: DeviceError.self) { try await settings.setSetting("actuationPoint", value: .double(4.1)) }
        await #expect(throws: DeviceError.self) { try await settings.setSetting("rapidTrigger", value: .double(0.15)) }
        let values = try await settings.readSettings()
        #expect(values["actuationPoint"] == .double(1.8))
        #expect(values["rapidTrigger"] == .double(0.1))
        #expect(values["socdMode"] == .option("lastInputPriority"))
    }

    @Test(arguments: ["vgn.v98pro-v4-8k.ansi", "sim.qmk-8layer-mono", "asus.rog.azoth-extreme.ansi"])
    func displayUploadsPreserveReceiptAndProgress(_ id: String) async throws {
        let device = try demo(id)
        let spec = try #require(device.template.oled)
        let display = try #require(device.capability((any OledSlots).self))
        let slot = try #require(spec.slots.first)
        let receipt = OledUploadReceipt(assetID: "art", contentRevision: 1, recipeRevision: 3)
        let pixels = [UInt8](repeating: 255, count: spec.width * spec.height * 4)
        let frame = OledFrame(rgba: pixels, delayMs: spec.minFrameMs)
        let animation = OledAnimation(frames: [frame], receipt: receipt)
        let updates = OSAllocatedUnfairLock(initialState: [OledUploadProgress]())
        try await display.upload(animation, to: slot.id) { update in updates.withLock { $0.append(update) } }
        let progress = updates.withLock { $0 }
        #expect(progress.first?.fraction == 0)
        #expect(progress.last?.fraction == 1)
        let expectedPackets = switch spec.pixelFormat {
        case .rgb565: 616
        case .rgb888: 3
        case .mono1Bit: 18
        }
        #expect(progress.last?.totalPackets == expectedPackets)
        if spec.kind == .dotMatrix {
            let second = OledFrame(rgba: pixels, delayMs: spec.minFrameMs + 25)
            let animated = OledAnimation(frames: [frame, second], receipt: receipt)
            try await display.upload(animated, to: "emotion-b")
            #expect(await device.snapshot().oledSlots["emotion-b"] == animated)
            #expect(await device.snapshot().selectedSlot == "emotion-b")
            try await display.showSlot(slot.id)
            await #expect(throws: DeviceError.self) {
                let short = OledFrame(rgba: pixels, delayMs: spec.minFrameMs - 1)
                try await display.upload(.init(frames: [frame, short]), to: slot.id)
            }
        } else if spec.pixelFormat == .mono1Bit {
            var colored = pixels
            colored.replaceSubrange(0..<4, with: [255, 0, 0, 255])
            try await display.upload(.init(frames: [.init(rgba: colored)]), to: slot.id)
            let stored = try #require(await device.snapshot().oledSlots[slot.id]?.frames.first)
            #expect(stored.rgba.prefix(8) == [0, 0, 0, 255, 255, 255, 255, 255])
            try await display.upload(animation, to: slot.id)
        }
        await #expect(throws: DeviceError.self) {
            try await display.upload(.init(frames: [.init(rgba: [0])]), to: slot.id)
        }
        await #expect(throws: DeviceError.self) {
            try await display.upload(.init(frames: Array(repeating: frame, count: spec.maxFrames + 1)), to: slot.id)
        }
        let state = await device.snapshot()
        #expect(state.selectedSlot == slot.id)
        #expect(state.status.oledPage == slot.page)
        #expect(state.oledSlots[slot.id] == animation)
        #expect(state.interruptedOledSlots.isEmpty)
    }
}
