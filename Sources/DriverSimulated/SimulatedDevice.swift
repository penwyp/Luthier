import Foundation
import HIDTransport
import KeyboardKit

public actor SimulatedDevice: KeyboardDevice, BatteryReporting, OnboardEffects, PerKeyLighting, FirmwareKeymap,
                              OledSlots, OledSpectrum, OledOverlays, KnobControl, FlashCommit, KeyEventSource,
                              ProfileSwitching, DirectLightingRecovery, RamDiscard, DeviceSettings, AdvancedKeyControl {
    public static let driverID = "sim.v1"
    public nonisolated let template: KeyboardTemplate
    public nonisolated let identity: DeviceIdentity
    public nonisolated let directLightingProfile: DirectLightingProfile
    public nonisolated let settingDescriptors: [DeviceSettingDescriptor]
    public nonisolated var advancedKeyCapability: AdvancedKeyCapability? { template.advancedKeys }
    public nonisolated var descriptors: [EffectDescriptor] {
        guard let effects = template.dynamicEffects else { return EffectKind.allCases.map(\.descriptor) }
        return EffectKind.allCases.filter { kind in
            effects.contains { $0.id == String(describing: kind) }
        }.map(\.descriptor)
    }
    public nonisolated var dynamicDescriptors: [DynamicEffectDescriptor] {
        template.dynamicEffects ?? descriptors.map(\.asDynamic)
    }
    public nonisolated var defaultStyle: UInt8 { template.oled?.spectrum?.defaultStyle ?? 1 }

    private var state: SimulationSnapshot
    private var saved: SimulationSnapshot
    private var profileRAM: [UInt8: SimulationSnapshot] = [:]
    private var profileFlash: [UInt8: SimulationSnapshot] = [:]
    private let keymapFlashURL: URL?
    private let uploadStepDelay: Duration
    private let defaults: SimulationSnapshot
    private var activeUpload = false
    private var leaseID: UUID?
    private let notificationTransport = SimTransport(
        endpoints: [EndpointDescriptor(role: .events, usagePage: 0, usage: 0, reportId: nil, reportSize: 64)],
        policy: FramePolicy(denyReason: { _, _ in "simulated keyboard notifications are input-only" },
                            allowRejection: { _, _ in nil })
    )

    public init(template: KeyboardTemplate, directLightingProfile: DirectLightingProfile = .init(),
                keymapFlashURL: URL? = nil, uploadStepDelay: Duration = .milliseconds(20)) throws {
        try TemplateValidator.validate(template)
        self.template = template
        self.keymapFlashURL = keymapFlashURL
        self.uploadStepDelay = uploadStepDelay
        self.directLightingProfile = directLightingProfile
        let match = template.matches.first
        identity = DeviceIdentity(link: match?.link ?? .wired, vid: match?.vid ?? 0, pid: match?.pid ?? 0,
                                  serial: "DEMO-\(template.id)", receiverTopology: match?.resolvedReceiverTopology)
        settingDescriptors = template.settingDescriptors(for: identity.link)
        var status = DeviceStatus()
        status.firmware = "sim.1.0"
        status.linkStatus = 0
        status.layoutCode = 1
        status.pollingCode = template.capabilities.pollingRates?.first { $0.supports(match?.link ?? .wired) }?.code
        status.profileCount = UInt8(template.capabilities.profileCount)
        status.activeProfile = template.capabilities.profileCount > 0 ? 1 : nil
        if template.capabilities.battery { status.battery = BatteryInfo(percent: 78, millivolts: 3960) }
        if template.capabilities.onboardEffects {
            status.effect = template.dynamicEffects == nil ? EffectKind.static.rawValue : template.dynamicEffects?.first?.protocolCode
        }
        if template.capabilities.perKeyDirect { status.directLighting = false }
        if template.capabilities.knob { status.knobMode = 0 }
        if template.oled != nil {
            status.oledFirmware = "sim.1.0"
            status.oledController = "sim.1.0"
            status.oledPage = 0
            status.oledSlot = 0
        }
        state = SimulationSnapshot(status: status, knobs: template.layout.resolvedKnobs, settings: settingDescriptors)
        if template.capabilities.onboardEffects, let initial = template.dynamicEffects?.first {
            let effect = DynamicEffectValue(effectID: initial.id)
            state.dynamicEffect = effect
            state.effect = effect.legacyEffect
        }
        defaults = state
        if let keymapFlashURL {
            guard keymapFlashURL.isFileURL else { throw DeviceError.invalidArgument("模拟键盘档案需要本地路径") }
            do {
                let flash = try JSONDecoder().decode(SimulatedKeymapFlash.self, from: Data(contentsOf: keymapFlashURL))
                profileFlash = try flash.restore(template: template, defaults: defaults)
                if let restored = profileFlash[status.activeProfile ?? 0] { state = restored }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // New simulator, no committed keymaps yet.
            }
        }
        saved = state
    }

    public nonisolated func capability<C>(_ type: C.Type) -> C? {
        if type is (any AdvancedKeyControl).Type, advancedKeyCapability == nil { return nil }
        if type is (any DeviceSettings).Type { return settingDescriptors.isEmpty ? nil : self as? C }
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
        state.syncBatterySettings()
        try await publish(.battery(percent: battery.percent, charging: battery.charging, link: 0))
    }

    public func selectProfile(_ index: UInt8) async throws {
        guard index > 0, Int(index) <= template.capabilities.profileCount else {
            throw DeviceError.invalidArgument("profile index")
        }
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        if let current = state.status.activeProfile { profileRAM[current] = state }
        loadProfile(profileRAM[index] ?? profileFlash[index] ?? defaults)
        state.status.activeProfile = index
        try await publish(.profile(profile: index, effect: state.status.effect))
    }

    private func loadProfile(_ snapshot: SimulationSnapshot) {
        state.effect = snapshot.effect
        state.dynamicEffect = snapshot.dynamicEffect
        state.status.effect = snapshot.status.effect
        state.mappings = snapshot.mappings
        state.macros = snapshot.macros
        state.socdPairs = snapshot.socdPairs
        state.knobs = snapshot.knobs
        state.status.knobMode = snapshot.status.knobMode
        if template.dynamicSettings != nil {
            state.dynamicSettings = snapshot.dynamicSettings
            state.settings = snapshot.settings
            state.status.pollingCode = snapshot.status.pollingCode
            state.syncBatterySettings()
        }
        state.dirtyRAM = snapshot.dirtyRAM
    }

    public func recoverDirectLighting() throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
    }

    public func setEffect(_ effect: LightingEffect) async throws {
        try await applyEffect(DynamicEffectValue(effect), legacy: effect)
    }

    public func setEffect(_ effect: DynamicEffectValue) async throws {
        try await applyEffect(effect, legacy: effect.legacyEffect)
    }

    public func readDynamicEffect() async throws -> DynamicEffectValue? {
        try require(template.capabilities.onboardEffects, "onboard effects")
        return state.dynamicEffect
    }

    private func applyEffect(_ effect: DynamicEffectValue, legacy: LightingEffect?) async throws {
        try require(template.capabilities.onboardEffects, "onboard effects")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard let descriptor = dynamicDescriptors.first(where: { $0.id == effect.effectID }) else {
            throw DeviceError.unsupported(effect.effectID)
        }
        try descriptor.validate(effect)
        state.dirtyRAM = true
        state.effect = legacy
        state.dynamicEffect = effect
        state.status.effect = descriptor.protocolCode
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
        let ids = Set(template.layout.keys.filter { !$0.resolvedLedIds.isEmpty }.map(\.id))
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
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        try template.validateMapping(mapping, mappings: state.mappings, socdPairs: state.socdPairs)
        state.dirtyRAM = true
        state.mappings.removeAll { $0.keyID == mapping.keyID && $0.layer == mapping.layer }
        if mapping.action != .restoreDefault { state.mappings.append(mapping) }
    }

    public func setSOCDPairs(_ pairs: [SOCDPair]) throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        try template.validateSOCDConfiguration(pairs, mappings: state.mappings)
        state.socdPairs = pairs
        state.dirtyRAM = true
    }

    public func setMacros(_ macros: [MacroDefinition]) throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        try template.validateMacros(macros)
        state.macros = macros
        state.dirtyRAM = true
    }

    public func upload(_ animation: OledAnimation, to slotID: String,
                       onProgress: (@Sendable (OledUploadProgress) -> Void)?) async throws {
        let (spec, _) = try slot(slotID)
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        activeUpload = true
        defer { activeUpload = false }
        // Simulate transfer progress without imposing any vendor's wire format or frame limits.
        let count = animation.frames.count
        let minDelay = count == 1 || template.schema == 1 ? 0 : spec.wireMinFrameMs
        guard (1...spec.maxFrames).contains(count), spec.width <= Int.max / 4 / spec.height / count,
              animation.frames.allSatisfy({
                  $0.rgba.count == spec.width * spec.height * 4 && (minDelay...Int(UInt16.max)).contains($0.delayMs)
              }) else { throw DeviceError.invalidArgument("display frame count, dimensions or delay") }
        let pixels = spec.width * spec.height
        let frameBytes = switch spec.pixelFormat {
        case .rgb565: pixels * 2
        case .rgb888: pixels * 3
        case .mono1Bit: (pixels + 7) / 8
        }
        try Task.checkCancellation()
        state.interruptedOledSlots.insert(slotID)
        if let receipt = animation.receipt { state.interruptedOledReceipts[slotID] = receipt }
        let total = (2 + (2 + frameBytes) * count + 57) / 58
        onProgress?(OledUploadProgress(completedPackets: 0, totalPackets: total, packetsPerSecond: 0))
        let batchSize = max(20, total / 40)
        for offset in stride(from: 0, to: total, by: batchSize) {
            try Task.checkCancellation()
            try await Task.sleep(for: uploadStepDelay)
            let completed = min(total, offset + batchSize)
            onProgress?(OledUploadProgress(completedPackets: completed, totalPackets: total,
                                           packetsPerSecond: Double(completed - offset) * 50))
        }
        try Task.checkCancellation()
        if spec.pixelFormat == .mono1Bit {
            let frames = try animation.frames.map { frame in
                let pixels = try DisplayQuantizer.pixels(frame.rgba, width: spec.width, height: spec.height, format: .mono1Bit)
                return OledFrame(rgba: pixels, delayMs: frame.delayMs)
            }
            state.oledSlots[slotID] = OledAnimation(frames: frames, receipt: animation.receipt)
        } else {
            state.oledSlots[slotID] = animation
        }
        state.interruptedOledSlots.remove(slotID)
        state.interruptedOledReceipts[slotID] = nil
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
        if enabled { try checkPageReady(page) }
        state.dirtyRAM = true
        if enabled { state.enabledPages.insert(page) } else { state.enabledPages.remove(page) }
    }

    public func showOledPage(_ page: UInt8) async throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        try checkPageReady(page)
        state.status.oledPage = page
        try await publish(.oledPage(page))
    }

    private func checkPageReady(_ page: UInt8) throws {
        if template.oled?.slots.contains(where: { $0.page == page && state.interruptedOledSlots.contains($0.id) }) == true {
            throw DeviceError.invalidArgument("请先完成屏幕上传")
        }
    }

    public func configureSpectrum(layout: UInt8, style: UInt8) throws {
        try require(template.capabilities.oledSpectrum, "OLED spectrum")
        let spec = template.oled?.spectrum
        guard spec?.layouts.contains(layout) ?? (layout <= 2), spec?.styles.contains(style) ?? (style <= 3) else {
            throw DeviceError.invalidArgument("OLED spectrum layout or style")
        }
        state.spectrumLayout = layout
        state.spectrumStyle = style
    }

    public func sendSpectrum(_ levels: [UInt8]) throws {
        try require(template.capabilities.oledSpectrum, "OLED spectrum")
        guard levels.count == (template.oled?.spectrum?.barCount ?? 32) else {
            throw DeviceError.invalidArgument("spectrum bar count")
        }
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

    public nonisolated func options(for knobID: String) -> KnobOptions {
        var result = options
        if let directions = template.layout.resolvedKnobs.first(where: { $0.id == knobID })?.directions {
            result.directions = directions
        }
        return result
    }

    private func primaryKnob() throws -> String {
        guard let id = state.primaryKnobID else { throw DeviceError.unsupported("knob") }
        return id
    }

    public func setKnobAction(position: UInt8, action: UInt16) async throws {
        try await setKnobAction(knobID: primaryKnob(), position: position, action: action)
    }

    public func setKnobMode(_ mode: UInt8) async throws {
        try await setKnobMode(knobID: primaryKnob(), mode: mode)
    }

    public func setKnobMode(_ mode: UInt8, enabled: Bool) async throws {
        try await setKnobMode(knobID: primaryKnob(), mode: mode, enabled: enabled)
    }

    public func setKnobAction(knobID: String, position: UInt8, action: UInt16) async throws {
        try updateKnob(knobID) { knob in
            guard Int(position) < options(for: knobID).directions.count else {
                throw DeviceError.invalidArgument("knob position")
            }
            knob.actions[position] = action
        }
    }

    public func setKnobMode(knobID: String, mode: UInt8) async throws {
        try updateKnob(knobID, mode: mode) { $0.mode = mode }
    }

    public func setKnobMode(knobID: String, mode: UInt8, enabled: Bool) async throws {
        try updateKnob(knobID, mode: mode) { knob in
            if enabled { knob.enabledModes.insert(mode) } else { knob.enabledModes.remove(mode) }
        }
    }

    private func updateKnob(_ id: String, mode: UInt8? = nil, change: (inout SimulatedKnob) throws -> Void) throws {
        try require(template.capabilities.knob, "knob")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard var knob = state.knobs[id] else { throw DeviceError.invalidArgument("knob ID") }
        if let mode, Int(mode) >= options(for: id).knobModes.count { throw DeviceError.invalidArgument("knob mode") }
        try change(&knob)
        state.knobs[id] = knob
        if id == state.primaryKnobID { state.status.knobMode = knob.mode }
        state.dirtyRAM = true
    }

    public func commitToFlash() throws {
        try require(template.capabilities.saveToFlash, "flash commit")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard state.interruptedOledSlots.isEmpty else {
            throw DeviceError.invalidArgument("Complete the interrupted OLED upload before saving to flash")
        }
        let profile = state.status.activeProfile ?? 0
        if let keymapFlashURL {
            var bindings = profileFlash.mapValues(SimulatedKeymapFlash.Bindings.init)
            bindings[profile] = .init(state)
            let flash = SimulatedKeymapFlash(templateID: template.id, profiles: bindings)
            try JSONEncoder().encode(flash).write(to: keymapFlashURL, options: .atomic)
        }
        state.flashSaves += 1
        state.dirtyRAM = false
        profileFlash[profile] = state
        saved = state
    }

    public func discardRAMChanges() throws {
        try require(template.capabilities.saveToFlash, "RAM discard")
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        let battery = state.status.battery
        let profile = state.status.activeProfile
        state = saved
        state.status.battery = battery
        state.syncBatterySettings()
        state.status.activeProfile = profile
        if let profile { loadProfile(profileFlash[profile] ?? defaults) }
    }

    public func readSettings() async throws -> [String: SettingValue] { state.dynamicSettings }

    public func setPollingRate(_ code: UInt8) async throws {
        try await setSetting("pollingCode", value: .uint8(code))
    }

    public func setIdleSleep(_ code: UInt8) async throws {
        try await setSetting("idleSleep", value: .uint8(code))
    }

    public func setPowerSaving(_ code: UInt8) async throws {
        try await setSetting("powerSaving", value: .uint8(code))
    }

    public func setLowBatteryThreshold(_ percent: UInt8) async throws {
        try await setSetting("lowBatteryThreshold", value: .uint8(percent))
    }

    public func setSetting(_ id: String, value: SettingValue) async throws {
        guard leaseID == nil, !activeUpload else { throw DeviceError.busy }
        guard let descriptor = settingDescriptors.first(where: { $0.id == id }) else {
            throw DeviceError.unsupported(id)
        }
        if template.dynamicSettings == nil, id == "lowBatteryThreshold", case let .uint8(percent) = value {
            // The legacy API accepts all percentages even though its picker lists only presets.
            guard percent <= 100 else { throw DeviceError.invalidArgument("low battery threshold") }
        } else {
            try descriptor.validate(value, link: identity.link)
        }
        if id == "pollingCode", let rates = template.capabilities.pollingRates {
            guard let code = descriptor.byteCode(for: value),
                  rates.contains(where: { $0.code == code && $0.supports(identity.link) }) else {
                throw DeviceError.invalidArgument("polling rate")
            }
        }
        state.apply(value, to: descriptor)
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
