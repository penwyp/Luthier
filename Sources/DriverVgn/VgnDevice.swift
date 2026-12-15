import Foundation
import HIDTransport
import KeyboardKit
import StateStore

public actor VgnDevice: KeyboardDevice, BatteryReporting, DeviceSettings, OnboardEffects, PerKeyLighting,
                        FirmwareKeymap, AdvancedKeyControl, OledSlots, ProfileSwitching, FlashCommit {
    public static let driverID = "vgn.vhub.v1"
    public nonisolated let template: KeyboardTemplate
    public nonisolated let identity: DeviceIdentity
    public nonisolated let verificationState: VgnProtocolVerificationState
    public nonisolated let directLightingProfile = DirectLightingProfile(restoreDelay: .zero)
    public nonisolated var advancedKeyCapability: AdvancedKeyCapability? { template.advancedKeys }
    public nonisolated var dynamicDescriptors: [DynamicEffectDescriptor] { template.dynamicEffects ?? [] }
    public nonisolated var descriptors: [EffectDescriptor] {
        EffectKind.allCases.filter { kind in
            dynamicDescriptors.contains { $0.id == String(describing: kind) }
        }.map(\.descriptor)
    }

    private let session: VgnSession
    private let gate = AsyncGate()
    private let store: StateStore
    package nonisolated let storageKey: DeviceStorageKey?
    private var sequence: UInt16 = 0
    private var lease: (id: UUID, claim: DirectLeaseClaim?)?
    private var mirror: DeviceMirror

    public init(template: KeyboardTemplate, rule: DeviceMatchRule, transport: any HIDTransport,
                commandTable: VgnCommandTable = VgnWireProfile.v98ProV4,
                store: StateStore = StateStore(), usbSerial: String? = nil,
                locationID: UInt32? = nil, storageKey: DeviceStorageKey? = nil) throws {
        session = try VgnSession(template: template, rule: rule, transport: transport, table: commandTable)
        self.template = template
        self.store = store
        verificationState = commandTable.verificationState
        let serial = rule.link == .wired ? usbSerial : nil
        identity = DeviceIdentity(link: rule.link, vid: rule.vid, pid: rule.pid, serial: serial,
                                  transportSerial: rule.link == .receiver ? usbSerial : nil,
                                  transportProductID: rule.pid, locationID: locationID,
                                  receiverTopology: rule.resolvedReceiverTopology)
        // Never use a receiver serial or port number as a keyboard storage key.
        self.storageKey = storageKey ?? serial.map(DeviceStorageKey.hardwareSerial)
        mirror = DeviceMirror(serial: self.storageKey?.canonicalID ?? "")
    }

    public nonisolated func capability<C>(_ type: C.Type) -> C? {
        guard template.capabilities.allows(type, events: false) else { return nil }
        if type is (any AdvancedKeyControl).Type, advancedKeyCapability == nil { return nil }
        return self as? C
    }

    /// Keep Set/Get Feature pairs and multipart transfers atomic across actor suspensions.
    /// Check verification before validation, disk access, lease acquisition or I/O.
    private func transaction<T: Sendable>(duringLease: Bool = false,
        _ work: @escaping @Sendable (isolated VgnDevice) async throws -> T
    ) async throws -> T {
        guard case .verified = verificationState else { throw VgnError.pendingCapture }
        return try await gate.perform {
            try await self.prepare(duringLease: duringLease)
            return try await work(self)
        }
    }

    private func prepare(duringLease: Bool) async throws {
        guard duringLease || lease == nil else { throw DeviceError.busy }
        if lease == nil, let storageKey {
            // A different session can change the profile or interrupt an upload.
            // Do not touch the file system for each frame of an active lease.
            mirror = try await store.load(key: storageKey)
        }
    }

    @discardableResult
    private func exchange(_ command: VgnCommand, bytes: [UInt8] = [],
                          progress: (@Sendable (OledUploadProgress) -> Void)? = nil) async throws -> [UInt8] {
        sequence &+= 1
        return try await session.exchange(command, transaction: sequence, body: bytes, progress: progress)
    }

    private func read<T: Decodable>(_ command: VgnCommand) async throws -> T {
        try await JSONDecoder().decode(T.self, from: Data(exchange(command)))
    }

    private func write<T: Encodable>(_ command: VgnCommand, _ value: T) async throws {
        try await exchange(command, bytes: Array(JSONEncoder().encode(value)))
    }

    public func readStatus() async throws -> DeviceStatus {
        if case let .pendingCapture(note) = verificationState {
            var status = DeviceStatus()
            status.unavailable = [note]
            return status
        }
        return try await transaction(duringLease: true) { device in
            let status: DeviceStatus = try await device.read(.status)
            if let profile = status.activeProfile {
                try device.validateProfile(profile)
                if device.mirror.lastConfirmedProfile != profile {
                    try await device.updateMirror { $0.lastConfirmedProfile = profile }
                }
            }
            return status
        }
    }

    public func readBattery() async throws -> BatteryInfo {
        try await transaction(duringLease: true) { device in
            let battery: BatteryInfo = try await device.read(.battery)
            guard battery.percent <= 100 else { throw TransportError.invalidRequest }
            return battery
        }
    }

    public func readSettings() async throws -> [String: SettingValue] {
        try await transaction(duringLease: true) { device in
            let values: [String: SettingValue] = try await device.read(.readSettings)
            for (id, value) in values { try device.validateSetting(id, value) }
            return values
        }
    }

    private func validateSetting(_ id: String, _ value: SettingValue) throws {
        guard let descriptor = settingDescriptors.first(where: { $0.id == id }) else {
            throw DeviceError.unsupported(id)
        }
        try descriptor.validate(value, link: identity.link)
        if id == "pollingCode" {
            guard let code = descriptor.byteCode(for: value),
                  template.capabilities.pollingRates?.contains(where: {
                      $0.code == code && $0.supports(identity.link)
                  }) == true else { throw DeviceError.invalidArgument("回报率") }
        }
    }

    public func setSetting(_ id: String, value: SettingValue) async throws {
        try await transaction { device in
            try device.validateSetting(id, value)
            try await device.write(.setting, [id: value])
            try await device.updateProfile { $0.dynamicSettings[id] = value }
        }
    }

    public func setPollingRate(_ code: UInt8) async throws { try await setSetting("pollingCode", value: .uint8(code)) }
    public func setIdleSleep(_ code: UInt8) async throws { try await setSetting("idleSleep", value: .uint8(code)) }
    public func setPowerSaving(_ code: UInt8) async throws { try await setSetting("powerSaving", value: .uint8(code)) }
    public func setLowBatteryThreshold(_ percent: UInt8) async throws {
        try await setSetting("lowBatteryThreshold", value: .uint8(percent))
    }

    public func readDynamicEffect() async throws -> DynamicEffectValue? {
        try await transaction(duringLease: true) { try await $0.read(.readEffect) }
    }

    public func setEffect(_ effect: LightingEffect) async throws {
        try await setEffect(DynamicEffectValue(effect))
    }

    public func setEffect(_ effect: DynamicEffectValue) async throws {
        try await transaction { device in
            guard let descriptor = device.dynamicDescriptors.first(where: { $0.id == effect.effectID }) else {
                throw DeviceError.unsupported("灯效 \(effect.effectID)")
            }
            try descriptor.validate(effect)
            try await device.write(.effect, effect)
            try await device.updateProfile { $0.lighting = effect.legacyEffect }
        }
    }

    public func acquireDirectLighting() async throws -> DirectLightingLease {
        try await transaction { device in
            var claim: DirectLeaseClaim?
            if let key = device.storageKey {
                claim = try await device.store.claimDirectLease(key: key)
                guard let claim else { throw DeviceError.busy }
                if claim.recovering { try await device.write(.directMode, false) }
            }
            try await device.write(.directMode, true)
            let id = UUID()
            device.lease = (id, claim)
            return DirectLightingLease(send: { try await device.sendColors($0, leaseID: id) },
                                       release: { try await device.releaseLighting(id) })
        }
    }

    private func sendColors(_ colors: [String: RGB], leaseID: UUID) async throws {
        try await transaction(duringLease: true) { device in
            guard device.lease?.id == leaseID else { throw DeviceError.leaseEnded }
            var bytes: [UInt8] = []
            for key in colors.keys.sorted() {
                guard let color = colors[key], let leds = device.template.layout.keys.first(where: { $0.id == key })?.resolvedLedIds,
                      !leds.isEmpty else { throw DeviceError.invalidArgument("未知按键灯 \(key)") }
                for led in leds { bytes += littleEndian(Int(led)) + [color.red, color.green, color.blue] }
            }
            if !bytes.isEmpty { try await device.exchange(.directColors, bytes: bytes) }
        }
    }

    private func releaseLighting(_ id: UUID) async throws {
        try await transaction(duringLease: true) { device in
            guard let lease = device.lease, lease.id == id else { return }
            try await device.write(.directMode, false)
            if let claim = lease.claim { try await device.store.confirmDirectRelease(claim) }
            device.lease = nil
        }
    }

    public func setMapping(_ mapping: FirmwareMapping) async throws {
        try await transaction { device in
            let current = device.currentProfile
            try device.template.validateMapping(mapping, mappings: current.mappings, socdPairs: current.socdPairs)
            try await device.write(.mapping, mapping)
            try await device.updateProfile {
                $0.mappings.removeAll { $0.keyID == mapping.keyID && $0.layer == mapping.layer }
                if mapping.action != .restoreDefault { $0.mappings.append(mapping) }
            }
        }
    }

    public func setSOCDPairs(_ pairs: [SOCDPair]) async throws {
        try await transaction { device in
            try device.template.validateSOCDConfiguration(pairs, mappings: device.currentProfile.mappings)
            try await device.write(.socdPairs, pairs)
            try await device.updateProfile { $0.socdPairs = pairs }
        }
    }

    public func setMacros(_ macros: [MacroDefinition]) async throws {
        try await transaction { device in
            try device.template.validateMacros(macros)
            try await device.write(.macros, macros)
            try await device.updateProfile { $0.macros = macros }
        }
    }

    private func slot(_ id: String) throws -> (DisplaySpec, UInt8) {
        guard let spec = template.oled, let index = spec.slots.firstIndex(where: { $0.id == id }),
              let slot = UInt8(exactly: index) else { throw DeviceError.invalidArgument("未知情绪槽") }
        return (spec, slot)
    }

    public func upload(_ animation: OledAnimation, to slot: String,
                       onProgress: (@Sendable (OledUploadProgress) -> Void)?) async throws {
        try await transaction { device in
            let (spec, index) = try device.slot(slot)
            let bytes = try VgnDotMatrixEncoder.encode(animation, spec: spec)
            try await device.updateMirror {
                $0.interruptedOledSlots = ($0.interruptedOledSlots ?? []).union([slot])
                if let receipt = animation.receipt { $0.interruptedOledReceipts[slot] = receipt }
                $0.oledReceipts.removeValue(forKey: slot)
                $0.oledFrameCounts[slot] = nil
                $0.oledSlotTimings[slot] = nil
            }
            try await device.exchange(.upload, bytes: [index] + bytes, progress: onProgress)
            try await device.updateMirror {
                $0.interruptedOledSlots?.remove(slot)
                $0.interruptedOledReceipts[slot] = nil
                $0.oledReceipts[slot] = animation.receipt
                $0.oledFrameCounts[slot] = animation.frames.count
                $0.dirtyRAM = true
            }
        }
    }

    public func showSlot(_ slot: String) async throws {
        try await transaction { device in
            let (_, index) = try device.slot(slot)
            guard device.mirror.interruptedOledSlots?.contains(slot) != true else {
                throw DeviceError.invalidArgument("请先完成点阵上传")
            }
            try await device.exchange(.slot, bytes: [index])
        }
    }

    public func showNativePreset(_ preset: UInt8) async throws {
        try await transaction { device in
            guard Int(preset) < device.template.oled?.nativePresets ?? 0 else {
                throw DeviceError.invalidArgument("未知表情预设")
            }
            try await device.exchange(.preset, bytes: [preset])
        }
    }

    private func validatePage(_ page: UInt8, activating: Bool = true) throws {
        if page == nativePage { return }
        guard let slot = template.oled?.slots.first(where: { $0.page == page }) else {
            throw DeviceError.invalidArgument("未知点阵页面")
        }
        if activating, mirror.interruptedOledSlots?.contains(slot.id) == true {
            throw DeviceError.invalidArgument("请先完成点阵上传")
        }
    }

    public func setOledPage(_ page: UInt8, enabled: Bool) async throws {
        try await transaction { device in
            try device.validatePage(page, activating: enabled)
            try await device.exchange(.pageEnabled, bytes: [page, enabled ? 1 : 0])
        }
    }

    public func showOledPage(_ page: UInt8) async throws {
        try await transaction { device in
            try device.validatePage(page)
            try await device.exchange(.page, bytes: [page])
        }
    }

    private func validateProfile(_ index: UInt8) throws {
        guard index > 0, Int(index) <= template.capabilities.profileCount else {
            throw DeviceError.invalidArgument("配置编号超出范围")
        }
    }

    public func selectProfile(_ index: UInt8) async throws {
        try await transaction { device in
            try device.validateProfile(index)
            try await device.exchange(.profile, bytes: [index])
            try await device.updateMirror { $0.lastConfirmedProfile = index }
        }
    }

    public func commitToFlash() async throws {
        try await transaction { device in
            guard device.template.capabilities.saveToFlash else { throw DeviceError.unsupported("保存到板载存储") }
            guard device.mirror.interruptedOledSlots?.isEmpty != false else {
                throw DeviceError.invalidArgument("请先完成点阵上传")
            }
            try await device.exchange(.commit)
            try await device.updateProfile(dirty: false) { _ in }
        }
    }

    private var currentProfile: ProfileMirror {
        mirror.profiles[mirror.lastConfirmedProfile ?? 1] ?? ProfileMirror()
    }

    private func updateProfile(dirty: Bool = true, _ change: @Sendable (inout ProfileMirror) -> Void) async throws {
        let index = mirror.lastConfirmedProfile ?? 1
        try await updateMirror { mirror in
            var profile = mirror.profiles[index] ?? ProfileMirror()
            change(&profile)
            profile.dirtyRAM = dirty
            mirror.profiles[index] = profile
            mirror.dirtyRAM = mirror.profiles.values.contains(where: \.dirtyRAM)
        }
    }

    private func updateMirror(_ change: @Sendable (inout DeviceMirror) -> Void) async throws {
        if let storageKey {
            mirror = try await store.update(key: storageKey, change)
        } else {
            change(&mirror)
        }
    }
}

extension VgnDevice: DeviceStorageKeyProviding {}
