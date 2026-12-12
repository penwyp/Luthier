import Foundation
import HIDTransport
import KeyboardKit

public struct SimulationSnapshot: Sendable, Equatable {
    public var status: DeviceStatus
    public var effect: LightingEffect?
    public var colors: [String: RGB] = [:]
    public var mappings: [FirmwareMapping] = []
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
    public var knobActions: [UInt8: UInt16] = [:]
    public var enabledKnobModes: Set<UInt8> = []
    public var flashSaves = 0
    public var dirtyRAM = false
    public var settings: [String: UInt8] = [:]
    public var interruptedOledSlots: Set<String> = []
}

public actor SimulatedDevice: KeyboardDevice, BatteryReporting, OnboardEffects, PerKeyLighting, FirmwareKeymap,
                              OledSlots, OledSpectrum, OledOverlays, KnobControl, FlashCommit, KeyEventSource,
                              ProfileSwitching, DirectLightingRecovery, RamDiscard, DeviceSettings {
    public static let driverID = "sim.v1"
    public nonisolated let template: KeyboardTemplate
    public nonisolated let identity: DeviceIdentity

    private var state: SimulationSnapshot
    private var saved: SimulationSnapshot
    private var profileRAM: [UInt8: SimulationSnapshot] = [:]
    private var profileFlash: [UInt8: SimulationSnapshot] = [:]
    private let defaults: SimulationSnapshot
    private var activeUpload = false
    private var leaseID: UUID?
    private let notificationTransport = SimTransport(
        endpoints: [EndpointDescriptor(role: .events, usagePage: 0, usage: 0, reportId: nil, reportSize: 64)],
        policy: FramePolicy(denyReason: { _, _ in "simulated keyboard notifications are input-only" },
                            allowRejection: { _, _ in nil })
    )

    public init(template: KeyboardTemplate) throws {
        try TemplateValidator.validate(template)
        self.template = template
        let match = template.matches.first
        identity = DeviceIdentity(link: match?.link ?? .wired, vid: match?.vid ?? 0, pid: match?.pid ?? 0,
                                  serial: "DEMO-\(template.id)")
        var status = DeviceStatus()
        status.firmware = "sim.1.0"
        status.linkStatus = 0
        status.layoutCode = 1
        status.pollingCode = 0
        status.profileCount = UInt8(template.capabilities.profileCount)
        status.activeProfile = template.capabilities.profileCount > 0 ? 1 : nil
        if template.capabilities.battery { status.battery = BatteryInfo(percent: 78, millivolts: 3960) }
        if template.capabilities.onboardEffects { status.effect = EffectKind.static.rawValue }
        if template.capabilities.perKeyDirect { status.directLighting = false }
        if template.capabilities.knob { status.knobMode = 0 }
        if template.oled != nil {
            status.oledFirmware = "sim.1.0"
            status.oledController = "sim.1.0"
            status.oledPage = 0
            status.oledSlot = 0
        }
        state = SimulationSnapshot(status: status)
        saved = state
        defaults = state
    }

    public nonisolated func capability<C>(_ type: C.Type) -> C? {
        guard template.capabilities.allows(type, events: true) else { return nil }
        return self as? C
    }

    public func snapshot() -> SimulationSnapshot { state }
    public func readStatus() -> DeviceStatus { state.status }

    public func readBattery() throws -> BatteryInfo {
        guard let battery = state.status.battery else { throw DeviceError.unsupported("battery") }
        return battery
    }

    public func setBattery(_ battery: BatteryInfo) async throws {
        try require(template.capabilities.battery, "battery")
        guard battery.percent <= 100 else { throw DeviceError.invalidArgument("battery percent") }
        state.status.battery = battery
        try await publish(.battery(percent: battery.percent, charging: battery.charging, link: 0))
    }

    public func selectProfile(_ index: UInt8) async throws {
        guard index > 0, Int(index) <= template.capabilities.profileCount else {
            throw DeviceError.invalidArgument("profile index")
        }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        if let current = state.status.activeProfile { profileRAM[current] = state }
        loadProfile(profileRAM[index] ?? defaults)
        state.status.activeProfile = index
        try await publish(.profile(profile: index, effect: state.status.effect))
    }

    private func loadProfile(_ snapshot: SimulationSnapshot) {
        state.effect = snapshot.effect
        state.status.effect = snapshot.status.effect
        state.mappings = snapshot.mappings
        state.knobActions = snapshot.knobActions
        state.status.knobMode = snapshot.status.knobMode
        state.enabledKnobModes = snapshot.enabledKnobModes
        state.dirtyRAM = snapshot.dirtyRAM
    }

    public func recoverDirectLighting() throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
    }

    public func setEffect(_ effect: LightingEffect) async throws {
        try require(template.capabilities.onboardEffects, "onboard effects")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard effect.brightness <= 100 else { throw DeviceError.invalidArgument("effect brightness") }
        state.dirtyRAM = true
        state.effect = effect
        state.status.effect = effect.kind.rawValue
        try await publish(.lightingChanged)
    }

    public func acquireDirectLighting() throws -> DirectLightingLease {
        try require(template.capabilities.perKeyDirect, "direct lighting")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        let id = UUID()
        leaseID = id
        state.status.directLighting = true
        return DirectLightingLease(send: { try await self.setColors($0, lease: id) },
                                   release: { await self.release(id) })
    }

    private func setColors(_ colors: [String: RGB], lease: UUID) throws {
        guard lease == leaseID else { throw DeviceError.leaseEnded }
        let ids = Set(template.layout.keys.filter { $0.ledId != nil }.map(\.id))
        guard colors.keys.allSatisfy({ ids.contains($0) }) else { throw DeviceError.invalidArgument("unknown LED key") }
        state.colors.merge(colors) { _, new in new }
    }

    private func release(_ lease: UUID) {
        guard lease == leaseID else { return }
        state.status.directLighting = false
        state.colors.removeAll()
        leaseID = nil
    }

    public func setMapping(_ mapping: FirmwareMapping) throws {
        try require(template.capabilities.firmwareKeymap, "firmware keymap")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard template.layout.keys.contains(where: { $0.id == mapping.keyID && $0.fwCode != nil && !$0.fnReserved }) else {
            throw DeviceError.invalidArgument("unknown or reserved key")
        }
        guard mapping.action != .key(0), mapping.layer == .base || mapping.action != .disabled else {
            throw DeviceError.invalidArgument("firmware action")
        }
        state.dirtyRAM = true
        state.mappings.removeAll { $0.keyID == mapping.keyID && $0.layer == mapping.layer }
        if mapping.action != .restoreDefault { state.mappings.append(mapping) }
    }

    public func upload(_ animation: OledAnimation, to slotID: String,
                       onProgress: (@Sendable (OledUploadProgress) -> Void)?) async throws {
        let (spec, _) = try slot(slotID)
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        activeUpload = true
        defer { activeUpload = false }
        let blob = try OledEncoder.encode(animation, w: spec.width, h: spec.height,
                                         maxFrames: spec.maxFrames, minDelayMs: spec.minFrameMs)
        try Task.checkCancellation()
        state.interruptedOledSlots.insert(slotID)
        let total = (blob.count + 57) / 58
        onProgress?(OledUploadProgress(completedPackets: 0, totalPackets: total, packetsPerSecond: 0))
        let batchSize = max(20, total / 40)
        for offset in stride(from: 0, to: total, by: batchSize) {
            try Task.checkCancellation()
            try await Task { try await Task.sleep(for: .milliseconds(20)) }.value
            let completed = min(total, offset + batchSize)
            onProgress?(OledUploadProgress(completedPackets: completed, totalPackets: total,
                                           packetsPerSecond: Double(completed - offset) * 50))
        }
        try Task.checkCancellation()
        state.oledSlots[slotID] = animation
        state.interruptedOledSlots.remove(slotID)
        state.dirtyRAM = true
        try await displaySlot(slotID)
    }

    public func showSlot(_ slotID: String) async throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        try await displaySlot(slotID)
    }

    private func displaySlot(_ slotID: String) async throws {
        let (spec, slot) = try slot(slotID)
        guard !state.interruptedOledSlots.contains(slotID) else {
            throw DeviceError.invalidArgument("Upload a complete animation before playing this slot")
        }
        state.selectedSlot = slotID
        state.status.oledSlot = UInt8(spec.nativePresets)
        state.enabledPages.insert(slot.page)
        try await showOledPage(slot.page)
    }

    public func showNativePreset(_ preset: UInt8) throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        guard let spec = template.oled, Int(preset) < spec.nativePresets else {
            throw DeviceError.invalidArgument("OLED preset")
        }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        state.selectedSlot = nil
        state.status.oledSlot = preset
        state.status.oledPage = 0
    }

    public func setOledPage(_ page: UInt8, enabled: Bool) throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        if enabled { state.enabledPages.insert(page) } else { state.enabledPages.remove(page) }
    }

    public func showOledPage(_ page: UInt8) async throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        state.status.oledPage = page
        try await publish(.oledPage(page))
    }

    public func configureSpectrum(layout: UInt8, style: UInt8) throws {
        try require(template.capabilities.oledSpectrum, "OLED spectrum")
        guard layout <= 2, style <= 3 else { throw DeviceError.invalidArgument("OLED spectrum layout or style") }
        state.spectrumLayout = layout
        state.spectrumStyle = style
    }

    public func sendSpectrum(_ levels: [UInt8]) throws {
        try require(template.capabilities.oledSpectrum, "OLED spectrum")
        guard levels.count == 32 else { throw DeviceError.invalidArgument("spectrum requires 32 levels") }
        state.spectrumLevels = levels
    }

    public func setOledClock(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        let value = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard value.isValidDate(in: Calendar(identifier: .gregorian)) else {
            throw DeviceError.invalidArgument("invalid OLED clock date")
        }
        state.clock = value
    }

    public func setOledBrightness(_ brightness: UInt8) throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        guard brightness <= 100 else { throw DeviceError.invalidArgument("OLED brightness") }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        state.oledBrightness = brightness
    }

    public func setOledPower(_ enabled: Bool) throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        state.oledPower = enabled
    }

    public func setVolumeOverlay(_ level: UInt8) throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        guard level <= 100 else { throw DeviceError.invalidArgument("volume overlay level") }
        state.volumeOverlay = level
    }

    public func setKnobAction(position: UInt8, action: UInt16) throws {
        try require(template.capabilities.knob, "knob")
        guard position < 3 else { throw DeviceError.invalidArgument("knob position") }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        state.knobActions[position] = action
    }

    public func setKnobMode(_ mode: UInt8) throws {
        try require(template.capabilities.knob, "knob")
        guard mode <= 7 else { throw DeviceError.invalidArgument("knob mode") }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        state.status.knobMode = mode
    }

    public func setKnobMode(_ mode: UInt8, enabled: Bool) throws {
        try require(template.capabilities.knob, "knob")
        guard mode <= 7 else { throw DeviceError.invalidArgument("knob mode") }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.dirtyRAM = true
        if enabled { state.enabledKnobModes.insert(mode) } else { state.enabledKnobModes.remove(mode) }
    }

    public func commitToFlash() throws {
        try require(template.capabilities.saveToFlash, "flash commit")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard state.interruptedOledSlots.isEmpty else {
            throw DeviceError.invalidArgument("Complete the interrupted OLED upload before saving to flash")
        }
        state.flashSaves += 1
        state.dirtyRAM = false
        if let profile = state.status.activeProfile { profileFlash[profile] = state }
        saved = state
    }

    public func discardRAMChanges() throws {
        try require(template.capabilities.saveToFlash, "RAM discard")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        let battery = state.status.battery
        let profile = state.status.activeProfile
        state = saved
        state.status.battery = battery
        state.status.activeProfile = profile
        if let profile { loadProfile(profileFlash[profile] ?? defaults) }
    }

    public func setPollingRate(_ code: UInt8) throws {
        guard template.capabilities.pollingRates?.contains(where: {
            $0.code == code && $0.supports(identity.link)
        }) == true else { throw DeviceError.invalidArgument("polling rate") }
        try setDeviceSetting("pollingCode", code)
        state.status.pollingCode = code
    }

    public func setIdleSleep(_ code: UInt8) throws {
        try require(template.capabilities.deviceSettings == true, "idle sleep")
        guard code <= 4 || code == 255 else { throw DeviceError.invalidArgument("idle sleep") }
        try setDeviceSetting("idleSleep", code)
        state.status.battery?.idle = code
    }

    public func setPowerSaving(_ code: UInt8) throws {
        try require(template.capabilities.deviceSettings == true, "power saving")
        guard code <= 2 else { throw DeviceError.invalidArgument("power saving") }
        try setDeviceSetting("powerSaving", code)
        state.status.battery?.powerSaving = code != 0
        state.status.battery?.powerSavingCode = code
    }

    public func setLowBatteryThreshold(_ percent: UInt8) throws {
        try require(template.capabilities.deviceSettings == true, "low battery threshold")
        guard percent <= 100 else { throw DeviceError.invalidArgument("low battery threshold") }
        try setDeviceSetting("lowBatteryThreshold", percent)
        state.status.battery?.lowBatteryThreshold = percent
    }

    private func setDeviceSetting(_ key: String, _ value: UInt8) throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        state.settings[key] = value
        state.dirtyRAM = true
    }

    public func events() async -> AsyncStream<KeyboardEvent> {
        let bytes = await notificationTransport.inputs(role: .events)
        return AsyncStream(bufferingPolicy: .bufferingNewest(128)) { continuation in
            let task = Task {
                let decoder = JSONDecoder()
                for await message in bytes {
                    if let event = try? decoder.decode(KeyboardEvent.self, from: Data(message)) {
                        continuation.yield(event)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Injects semantic notifications without involving the operating system keyboard stream.
    public func emit(_ event: KeyboardEvent) async throws {
        if case let .keys(_, pressed) = event {
            let keys = Set(template.layout.keys.map(\.id))
            guard pressed.allSatisfy({ keys.contains($0) }) else { throw DeviceError.invalidArgument("unknown event key") }
        }
        try await publish(event)
    }

    private func publish(_ event: KeyboardEvent) async throws {
        let message = try JSONEncoder().encode(event)
        await notificationTransport.inject(role: .events, payload: Array(message))
    }

    private func require(_ flag: Bool, _ name: String) throws {
        guard flag else { throw DeviceError.unsupported(name) }
    }

    private func slot(_ id: String) throws -> (OledSpec, OledSlotDescriptor) {
        guard template.capabilities.oledSlots, let spec = template.oled else { throw DeviceError.unsupported("OLED slots") }
        guard let slot = spec.slots.first(where: { $0.id == id }) else { throw DeviceError.invalidArgument("OLED slot") }
        return (spec, slot)
    }
}
