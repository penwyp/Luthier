import Foundation
import KeyboardKit

public struct SimulatedKnob: Sendable, Equatable {
    public var actions: [UInt8: UInt16] = [:]
    public var mode: UInt8 = 0
    public var enabledModes: Set<UInt8> = []
}

public struct SimulationSnapshot: Sendable, Equatable {
    public var status: DeviceStatus
    public var effect: LightingEffect?
    public var dynamicEffect: DynamicEffectValue?
    public var colors: [String: RGB] = [:]
    public var mappings: [FirmwareMapping] = []
    public var macros: [MacroDefinition] = []
    public var socdPairs: [SOCDPair] = []
    public var oledSlots: [String: OledAnimation] = [:]
    public var enabledPages: Set<UInt8> = []
    public var selectedSlot: String?
    public var oledBrightness: UInt8 = 100
    public var oledPower = true
    public var clock: DateComponents?
    public var volumeOverlay: UInt8?
    public var spectrumLayout: UInt8 = 0
    public var spectrumStyle: UInt8 = 0
    public var spectrumLevels: [UInt8] = []
    public var knobs: [String: SimulatedKnob] = [:]
    let primaryKnobID: String?
    public var knobActions: [UInt8: UInt16] { primaryKnobID.flatMap { knobs[$0]?.actions } ?? [:] }
    public var enabledKnobModes: Set<UInt8> { primaryKnobID.flatMap { knobs[$0]?.enabledModes } ?? [] }
    public var flashSaves = 0
    public var dirtyRAM = false
    public var settings: [String: UInt8] = [:]
    public var dynamicSettings: [String: SettingValue] = [:]
    public var interruptedOledSlots: Set<String> = []
    public var interruptedOledReceipts: [String: OledUploadReceipt] = [:]

    init(status: DeviceStatus, knobs: [KnobDescriptor], settings: [DeviceSettingDescriptor]) {
        self.status = status
        primaryKnobID = knobs.first?.id
        for knob in knobs { self.knobs[knob.id] = SimulatedKnob() }
        for descriptor in settings { apply(descriptor.defaultValue, to: descriptor) }
    }

    mutating func apply(_ value: SettingValue, to descriptor: DeviceSettingDescriptor) {
        let id = descriptor.id
        dynamicSettings[id] = value
        settings[id] = descriptor.byteCode(for: value)
        if id == "pollingCode" { status.pollingCode = settings[id] }
        syncBatterySettings()
    }

    // Keep device settings when the simulated battery reading changes or RAM is discarded.
    mutating func syncBatterySettings() {
        if let idle = settings["idleSleep"] { status.battery?.idle = idle }
        if let power = settings["powerSaving"] {
            status.battery?.powerSaving = power != 0
            status.battery?.powerSavingCode = power
        }
        if let threshold = settings["lowBatteryThreshold"] { status.battery?.lowBatteryThreshold = threshold }
    }
}

/// Optional, isolated flash for a simulator that needs to survive recreation.
/// Only committed keymaps belong here. Never serialize live leases or host remaps.
struct SimulatedKeymapFlash: Codable {
    let templateID: String
    let profiles: [UInt8: Bindings]

    struct Bindings: Codable {
        let mappings: [FirmwareMapping]
        let macros: [MacroDefinition]
        let socdPairs: [SOCDPair]

        init(_ state: SimulationSnapshot) {
            mappings = state.mappings
            macros = state.macros
            socdPairs = state.socdPairs
        }
    }

    func restore(template: KeyboardTemplate, defaults: SimulationSnapshot) throws -> [UInt8: SimulationSnapshot] {
        guard template.id == templateID else { throw DeviceError.invalidArgument("模拟键盘档案与模板不匹配") }
        var snapshots = [UInt8: SimulationSnapshot]()
        for (index, bindings) in profiles {
            guard (index > 0 || template.capabilities.profileCount == 0), Int(index) <= template.capabilities.profileCount else {
                throw DeviceError.invalidArgument("模拟键盘档案配置编号无效")
            }
            var snapshot = defaults
            if !bindings.macros.isEmpty { try template.validateMacros(bindings.macros) }
            if !bindings.socdPairs.isEmpty { try template.validateSOCDConfiguration(bindings.socdPairs) }
            snapshot.macros = bindings.macros
            snapshot.socdPairs = bindings.socdPairs
            for mapping in bindings.mappings {
                try template.validateMapping(mapping, mappings: snapshot.mappings, socdPairs: snapshot.socdPairs)
                snapshot.mappings.append(mapping)
            }
            snapshots[index] = snapshot
        }
        return snapshots
    }
}
