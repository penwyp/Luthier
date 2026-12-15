import Foundation
import HIDTransport
import KeyboardKit
import StateStore

public actor RogDevice: KeyboardDevice, BatteryReporting, OnboardEffects, PerKeyLighting, FirmwareKeymap,
                        OledSlots, OledSpectrum, OledOverlays, KnobControl, FlashCommit, KeyEventSource,
                        ProfileSwitching, DirectLightingRecovery, DeviceSettings {
    public static let driverID = RogWirePolicy.driverID
    public static let lightingProfile = DirectLightingProfile(
        wiredMaxFPS: 60, wirelessMaxFPS: 15, restoreDelay: .seconds(4)
    )
    public nonisolated var directLightingProfile: DirectLightingProfile { Self.lightingProfile }
    public nonisolated let template: KeyboardTemplate
    public nonisolated let identity: DeviceIdentity
    private nonisolated let hasEvents: Bool

    private let transport: any HIDTransport
    private let store: StateStore
    private let payloadSize: Int
    private let ledIDs: [String: [UInt8]]
    private let gate = AsyncGate()
    private let eventParser: RogEventParser
    private var firmware: String
    private var activeProfile: UInt8?
    private var eventTask: Task<Void, Never>?
    private var eventSubscribers: [UUID: AsyncStream<KeyboardEvent>.Continuation] = [:]
    private var activeLease: (id: UUID, claim: DirectLeaseClaim)?

    public static func connect(template: KeyboardTemplate, rule: DeviceMatchRule, transport: any HIDTransport,
                               store: StateStore = StateStore(), usbSerial: String? = nil,
                               hasEvents: Bool? = nil, locationID: UInt32? = nil) async throws -> RogDevice {
        try RogFramePolicy.validate(template: template)
        guard template.driver == driverID, template.matches.contains(rule),
              let command = rule.endpoints.first(where: { $0.role == .command }) else {
            throw TransportError.invalidTemplate
        }

        var transportSerial: String?
        if rule.link == .receiver {
            let pairs = try await RogReply.pairedDevices(query(.pairedDevices, through: transport))
            guard let pair = pairs.first(where: { $0.pid == rule.pairedPid }),
                  pair.controlReportID == command.reportId,
                  rule.endpoints.first(where: { $0.role == .events }).map({ $0.reportId == pair.eventReportID }) ?? true else {
                throw TransportError.missingEndpoint(.receiver)
            }
            do {
                transportSerial = try await RogReply.serial(query(.receiverSerial, through: transport), receiver: true)
            } catch TransportError.nak { transportSerial = usbSerial }
        }
        let info = try await RogReply.info(query(.info, through: transport), link: rule.link)
        guard let firmware = info.firmware else { throw TransportError.disconnected }

        let serial: String?
        do {
            serial = try await RogReply.serial(query(.serial, through: transport))
        } catch TransportError.nak {
            serial = nil
        }
        let identity = DeviceIdentity(link: rule.link, vid: rule.vid, pid: rule.pairedPid ?? rule.pid,
                                      serial: serial ?? (rule.link == .receiver ? nil : usbSerial),
                                      transportSerial: transportSerial ?? (rule.link == .receiver ? usbSerial : nil),
                                      transportProductID: rule.pid, locationID: locationID,
                                      receiverTopology: rule.resolvedReceiverTopology)
        let device = RogDevice(template: template, identity: identity, firmware: firmware, payloadSize: command.payloadSize,
                               hasEvents: hasEvents ?? rule.endpoints.contains { $0.role == .events },
                               transport: transport, store: store)
        await device.confirmProfile(info.activeProfile)
        await device.listenForEvents()
        return device
    }

    private init(template: KeyboardTemplate, identity: DeviceIdentity, firmware: String, payloadSize: Int,
                 hasEvents: Bool, transport: any HIDTransport, store: StateStore) {
        self.template = template
        self.identity = identity
        self.firmware = firmware
        self.payloadSize = payloadSize
        // RogFramePolicy.validate has checked that every address fits the ROG wire format.
        ledIDs = Dictionary(uniqueKeysWithValues: template.layout.keys.map { ($0.id, $0.resolvedLedIds.map(UInt8.init)) })
        self.hasEvents = hasEvents
        self.transport = transport
        self.store = store
        eventParser = RogEventParser(template: template)
    }

    deinit {
        eventTask?.cancel()
        for subscriber in eventSubscribers.values { subscriber.finish() }
    }

    private func confirmProfile(_ profile: UInt8) async {
        guard profile > 0, Int(profile) <= template.capabilities.profileCount else {
            activeProfile = nil
            return
        }
        guard profile != activeProfile else { return }
        activeProfile = profile
        if let serial = identity.serial {
            _ = try? await store.update(serial: serial) { $0.lastConfirmedProfile = profile }
        }
    }

    private func listenForEvents() async {
        guard hasEvents else { return }
        let input = await transport.inputs(role: .events)
        let parser = eventParser
        eventTask = Task { [weak self] in
            for await payload in input {
                guard let event = parser.parse(payload) else { continue }
                if case let .profile(profile, _) = event {
                    try? await self?.transaction { await $0.confirmProfile(profile) }
                }
                await self?.publish(event)
            }
            await self?.finishEvents()
        }
    }

    private func publish(_ event: KeyboardEvent) {
        for subscriber in eventSubscribers.values { subscriber.yield(event) }
    }

    private func finishEvents() {
        eventTask = nil
        for subscriber in eventSubscribers.values { subscriber.finish() }
        eventSubscribers.removeAll()
    }

    private func removeEventSubscriber(_ id: UUID) { eventSubscribers.removeValue(forKey: id) }

    public nonisolated func capability<C>(_ type: C.Type) -> C? {
        guard template.capabilities.allows(type, events: hasEvents) else { return nil }
        return self as? C
    }

    private func basicStatus() async throws -> DeviceStatus {
        let info = try await RogReply.info(read(.info), link: identity.link)
        guard let version = info.firmware else { throw TransportError.disconnected }
        firmware = version
        var status = DeviceStatus()
        status.firmware = version
        status.receiverFirmware = info.receiverFirmware
        status.profileCount = info.profileCount
        status.effect = info.effect
        await confirmProfile(info.activeProfile)
        status.activeProfile = activeProfile
        return status
    }

    public func readBasicStatus() async throws -> DeviceStatus {
        try await transaction { try await $0.basicStatus() }
    }

    public func readStatus() async throws -> DeviceStatus {
        try await transaction { device in
            var status = try await device.basicStatus()
            let capabilities = device.template.capabilities
            func collect<T>(_ read: RogRead, _ parse: ([UInt8]) throws -> T) async throws -> T? {
                do { return try await parse(device.read(read)) }
                catch is TransportError { try Task.checkCancellation() }
                catch is RogProtocolError { try Task.checkCancellation() }
                status.unavailable.append(read.rawValue)
                return nil
            }

            status.linkStatus = try await collect(.link) { try RogReply.byte($0, for: .link) }
            status.layoutCode = try await collect(.layout) { try RogReply.byte($0, for: .layout) }
            status.pollingCode = try await collect(.polling) { try RogReply.byte($0, for: .polling) }
            if capabilities.battery {
                status.battery = try await collect(.battery, RogReply.battery)
            }
            if capabilities.knob {
                status.knobMode = try await collect(.knobMode) { try RogReply.byte($0, for: .knobMode) }
            }
            if device.template.oled != nil {
                status.oledFirmware = try await collect(.oledFirmware) { try RogReply.oledVersion($0) } ?? nil
                status.oledController = try await collect(.oledController) { try RogReply.oledVersion($0, controller: true) } ?? nil
                status.oledPage = try await collect(.oledPage) { try RogReply.byte($0, for: .oledPage) }
                status.oledSlot = try await collect(.animationSlot) { try RogReply.byte($0, for: .animationSlot) }
            }
            if capabilities.perKeyDirect {
                status.directLighting = try await collect(.softwareDirect) { try RogReply.byte($0, for: .softwareDirect) != 0 }
            }
            return status
        }
    }

    public func readBattery() async throws -> BatteryInfo {
        try require(template.capabilities.battery, "battery")
        return try await transaction { try await RogReply.battery($0.read(.battery)) }
    }

    public func events() async -> AsyncStream<KeyboardEvent> {
        let (stream, continuation) = AsyncStream<KeyboardEvent>.makeStream(bufferingPolicy: .bufferingNewest(128))
        guard eventTask != nil else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        eventSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.removeEventSubscriber(id) } }
        return stream
    }

    public func selectProfile(_ index: UInt8) async throws {
        guard Int(index) <= template.capabilities.profileCount else {
            throw DeviceError.invalidArgument("profile index")
        }
        let frame = try RogFrame.profile(index)
        try await transaction { device in
            guard device.activeLease == nil else { throw DeviceError.busy }
            try await device.ack(frame)
            await device.confirmProfile(index)
        }
    }

    public func setEffect(_ effect: LightingEffect) async throws {
        try require(template.capabilities.onboardEffects, "onboard effects")
        let frames = try RogFrame.lighting(effect)
        try await mutate("onboardEffects", profileChange: { $0.lighting = effect }) { device in
            let started = ContinuousClock.now
            var fields = device.lightingContext
            fields["effect"] = String(describing: effect.kind)
            fields["brightness"] = String(effect.brightness)
            fields["frames"] = String(frames.count)
            for (index, frame) in frames.enumerated() {
                do {
                    try await device.ack(frame)
                } catch {
                    fields["failedFrame"] = String(index + 1)
                    fields["command"] = frame.map { String(format: "%02X", $0) }.joined(separator: " ")
                    fields["elapsed"] = String(describing: started.duration(to: .now))
                    fields["error"] = String(describing: error)
                    StudioLogger.shared.log("lighting.effectFailed", fields)
                    throw error
                }
            }
            fields["elapsed"] = String(describing: started.duration(to: .now))
            StudioLogger.shared.log("lighting.effectAcknowledged", fields)
        }
    }

    public func setMapping(_ mapping: FirmwareMapping) async throws {
        try require(template.capabilities.firmwareKeymap, "firmware keymap")
        guard let key = template.layout.keys.first(where: { $0.id == mapping.keyID }),
              let code = key.fwCode, !key.fnReserved else {
            throw DeviceError.invalidArgument("unknown or reserved key")
        }
        let action: UInt16
        switch mapping.action {
        case let .key(target):
            guard target != 0 else { throw DeviceError.invalidArgument("empty key action") }
            action = target
        case .restoreDefault: action = mapping.layer == .base ? code : 0
        case .disabled:
            guard mapping.layer == .base else { throw DeviceError.unsupported("Fn disable") }
            action = 0
        default: throw DeviceError.unsupported("ROG firmware action")
        }
        let frame = try RogFrame.keymap(code: code, layer: mapping.layer, action: action)
        try await mutate("firmwareKeymap", profileChange: {
            $0.mappings.removeAll { $0.keyID == mapping.keyID && $0.layer == mapping.layer }
            if mapping.action != .restoreDefault { $0.mappings.append(mapping) }
        }) { try await $0.ack(frame) }
    }

    public func commitToFlash() async throws {
        try require(template.capabilities.saveToFlash, "flash commit")
        try await mutate("flashCommit", markDirty: false, profileChange: { $0.dirtyRAM = false },
                         change: { mirror in mirror.dirtyRAM = mirror.profiles.values.contains(where: \.dirtyRAM) }) { device in
            let mirror = try await device.store.load(serial: device.serial())
            guard mirror.interruptedOledSlots?.isEmpty != false else {
                throw DeviceError.invalidArgument("Complete the interrupted OLED upload before saving to flash")
            }
            try await device.ack(RogFrame.flashSave, timeout: .seconds(4))
        }
    }

    public func acquireDirectLighting() async throws -> DirectLightingLease {
        try require(template.capabilities.perKeyDirect, "direct lighting")
        return try await transaction { try await $0.acquireLease() }
    }

    /// Call during startup if stale leases should be recovered before the first lighting operation.
    public func recoverDirectLighting() async throws {
        try require(template.capabilities.perKeyDirect, "direct lighting")
        try await transaction { device in
            guard device.activeLease == nil else { throw DeviceError.busy }
            guard let claim = try await device.store.claimDirectLease(serial: device.serial(), onlyIfStale: true) else { return }
            try await device.restoreOnboardLighting()
            try await device.store.confirmDirectRelease(claim)
        }
    }

    private var lightingContext: [String: String] {
        ["link": identity.link.rawValue, "firmware": firmware,
         "profile": activeProfile.map { String($0) } ?? "unknown"]
    }

    private func setDirectMode(_ enabled: Bool) async throws {
        var fields = lightingContext
        fields["enabled"] = String(enabled)
        do {
            try await ack(RogFrame.softwareDirect(enabled))
            StudioLogger.shared.log("lighting.directAcknowledged", fields)
        } catch {
            fields["error"] = String(describing: error)
            StudioLogger.shared.log("lighting.directFailed", fields)
            throw error
        }
    }

    private func acquireLease() async throws -> DirectLightingLease {
        guard activeLease == nil else { throw DeviceError.busy }
        guard let claim = try await store.claimDirectLease(serial: serial()) else { throw DeviceError.busy }
        let id = UUID()
        if claim.recovering { try await restoreOnboardLighting() }

        do {
            try await setDirectMode(true)
        } catch {
            // A lost ACK can mean the firmware entered direct mode. Leave the recovery marker until confirmed.
            let recovered = await Task { () -> Bool in
                do {
                    try await self.restoreOnboardLighting()
                    return true
                } catch {
                    try? await self.transport.send(role: .command, payload: RogFrame.softwareDirect(false))
                    return false
                }
            }.value
            if recovered { try? await store.confirmDirectRelease(claim) }
            throw error
        }
        activeLease = (id, claim)
        return DirectLightingLease(send: { colors in
            try await self.transaction { try await $0.sendDirect(colors, leaseID: id) }
        }, release: {
            try await self.transaction { try await $0.releaseLease(id) }
        })
    }

    private func sendDirect(_ colors: [String: RGB], leaseID: UUID) async throws {
        guard activeLease?.id == leaseID else { throw DeviceError.leaseEnded }
        var entries: [(UInt8, RGB)] = []
        for (key, color) in colors {
            guard let ids = ledIDs[key], !ids.isEmpty else { throw DeviceError.invalidArgument("unknown LED key \(key)") }
            for id in ids { entries.append((id, color)) }
        }
        entries.sort { $0.0 < $1.0 }
        for frame in try RogFrame.directColors(entries) {
            _ = try await transport.request(role: .command, payload: frame,
                                            expectPrefix: [0xc0, 0x82, frame[2]], timeout: .milliseconds(750))
        }
    }

    private func releaseLease(_ id: UUID) async throws {
        guard let lease = activeLease, lease.id == id else { return }
        do {
            try await restoreOnboardLighting()
            try await store.confirmDirectRelease(lease.claim)
            activeLease = nil
        } catch TransportError.disconnected {
            try? await transport.send(role: .command, payload: RogFrame.softwareDirect(false))
            activeLease = nil
            throw TransportError.disconnected
        }
    }

    private func restoreOnboardLighting() async throws {
        try await setDirectMode(false)
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            let value = try await RogReply.byte(read(.softwareDirect), for: .softwareDirect)
            if value == 0 { return }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw TransportError.timeout
    }

    public func upload(_ animation: OledAnimation, to slotID: String,
                       onProgress: (@Sendable (OledUploadProgress) -> Void)?) async throws {
        let (spec, slot) = try oledSlot(slotID)
        let blob = try RogDisplayEncoder.encode(animation, spec: spec)
        // Read the emitted LE16 delay table, including the encoder's still-frame convention.
        let timing = OledSlotUploadTiming(delays: animation.frames.indices.map { index in
            let offset = 2 + index * 2
            return Int(blob[offset]) | (Int(blob[offset + 1]) << 8)
        })
        let packets = try RogFrame.oledPackets(opcode: slot.opcode, blob: blob, payloadSize: payloadSize)
        try await mutate("oledUpload", change: {
            $0.oledReceipts[slotID] = animation.receipt
            $0.oledFrameCounts[slotID] = animation.frames.count
            $0.oledSlotTimings[slotID] = timing
            $0.interruptedOledSlots?.remove(slotID)
            $0.interruptedOledReceipts[slotID] = nil
        }) { device in
            let start = ContinuousClock.now
            onProgress?(OledUploadProgress(completedPackets: 0, totalPackets: packets.count, packetsPerSecond: 0))
            try Task.checkCancellation()
            try await device.store.update(serial: device.serial()) {
                var interrupted = $0.interruptedOledSlots ?? []
                interrupted.insert(slotID)
                $0.interruptedOledSlots = interrupted
                // A black recovery that itself fails must not lose the previous retry target.
                if let receipt = animation.receipt { $0.interruptedOledReceipts[slotID] = receipt }
                $0.oledReceipts[slotID] = nil
                $0.oledFrameCounts[slotID] = nil
                $0.oledSlotTimings[slotID] = nil
            }
            // Drain the in-flight ACK before cancellation returns control to other commands.
            try await Task {
                try await device.ack(RogFrame.oledStart(opcode: slot.opcode, packetCount: UInt32(packets.count)))
            }.value
            for offset in stride(from: 0, to: packets.count, by: RogFrame.oledBatchSize) {
                try Task.checkCancellation()
                let end = min(offset + RogFrame.oledBatchSize, packets.count)
                let batch = Array(packets[offset..<end])
                let remaining = UInt32(packets.count - end)
                try await Task {
                    for attempt in 1...3 {
                        let reply = try await device.transport.requestBatch(role: .command, payloads: batch,
                                                                            expectPrefix: [slot.opcode, 2],
                                                                            timeout: .seconds(3))
                        do {
                            try RogReply.checkOledBatch(reply, opcode: slot.opcode, remaining: remaining)
                            break
                        } catch RogProtocolError.retryBatch where attempt < 3 { continue }
                    }
                }.value
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                onProgress?(OledUploadProgress(completedPackets: end, totalPackets: packets.count,
                                               packetsPerSecond: Double(end) / max(seconds, 0.001)))
            }
            try Task.checkCancellation()
            try await Task { try await device.ack(RogFrame.playSlot(opcode: slot.opcode), timeout: .seconds(5)) }.value
        }
    }

    public func showSlot(_ slotID: String) async throws {
        let (_, slot) = try oledSlot(slotID)
        try await mutate("oledSlot", markDirty: false, change: { $0.settings["oledPage"] = slot.page }) { device in
            try await device.checkPageReady(slot.page)
            try await device.ack(RogFrame.enablePage(slot.page, enabled: true))
            try await device.ack(RogFrame.showPage(slot.page))
            try await device.ack(RogFrame.playSlot(opcode: slot.opcode))
        }
    }

    public func showNativePreset(_ preset: UInt8) async throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        guard let oled = template.oled, Int(preset) < oled.nativePresets else {
            throw DeviceError.invalidArgument("OLED preset")
        }
        try await mutate("oledPreset", change: {
            $0.settings["oledPreset"] = preset
            $0.settings["oledPage"] = 0
        }) { device in
            try await device.ack(RogFrame.oledPreset(preset))
            try await device.ack(RogFrame.showPage(0))
        }
    }

    public func setOledPage(_ page: UInt8, enabled: Bool) async throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        guard page <= 4 else { throw DeviceError.invalidArgument("OLED page") }
        let key = "oledPageEnabled.\(page)"
        try await mutate(key, change: { $0.settings[key] = enabled ? 1 : 0 }) { device in
            if enabled { try await device.checkPageReady(page) }
            try await device.ack(RogFrame.enablePage(page, enabled: enabled))
        }
    }

    public func showOledPage(_ page: UInt8) async throws {
        try require(template.capabilities.oledSlots, "OLED slots")
        guard page <= 4 else { throw DeviceError.invalidArgument("OLED page") }
        try await mutate("oledPage", markDirty: false, change: { $0.settings["oledPage"] = page }) { device in
            try await device.checkPageReady(page)
            try await device.ack(RogFrame.showPage(page))
        }
    }

    // Page restoration (e.g. on leaving spectrum mode) must respect interrupted uploads too.
    private func checkPageReady(_ page: UInt8) async throws {
        let mirror = try await store.load(serial: serial())
        if template.oled?.slots.contains(where: {
            $0.page == page && mirror.interruptedOledSlots?.contains($0.id) == true
        }) == true {
            throw DeviceError.invalidArgument("请先完成中断的 OLED 上传")
        }
    }

    public func configureSpectrum(layout: UInt8, style: UInt8) async throws {
        try require(template.capabilities.oledSpectrum, "OLED spectrum")
        guard layout <= 2, style <= 3 else { throw DeviceError.invalidArgument("OLED spectrum layout or style") }
        try await mutate("oledSpectrum", markDirty: false, change: {
            $0.settings["spectrumLayout"] = layout
            $0.settings["spectrumStyle"] = style
        }) { try await $0.ack(RogFrame.spectrumMode(layout: layout, style: style)) }
    }

    public func sendSpectrum(_ levels: [UInt8]) async throws {
        try require(template.capabilities.oledSpectrum, "OLED spectrum")
        let frame = try RogFrame.spectrum(levels)
        try await transaction { try await $0.transport.send(role: .command, payload: frame) }
    }

    public func setOledClock(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) async throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        let frame = try RogFrame.oledClock(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        try await transaction { try await $0.ack(frame) }
    }

    public func setOledBrightness(_ brightness: UInt8) async throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        guard brightness <= 100 else { throw DeviceError.invalidArgument("OLED brightness") }
        try await setting("oledBrightness", brightness, RogFrame.oledBrightness(brightness), profileScoped: false)
    }

    public func setOledPower(_ enabled: Bool) async throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        try await setting("oledPower", enabled ? 1 : 0, RogFrame.oledPower(enabled), profileScoped: false)
    }

    public func setVolumeOverlay(_ level: UInt8) async throws {
        try require(template.capabilities.oledOverlays, "OLED overlays")
        guard level <= 100 else { throw DeviceError.invalidArgument("volume overlay level") }
        try await transaction { try await $0.ack(RogFrame.volumeOverlay(level), timeout: .seconds(3)) }
    }

    public func setKnobAction(position: UInt8, action: UInt16) async throws {
        try require(template.capabilities.knob, "knob")
        let frame = try RogFrame.knobBinding(position: position, action: action)
        try await mutate("knobBinding", profileChange: {
            $0.settings["knobBinding.\(position).low"] = UInt8(truncatingIfNeeded: action)
            $0.settings["knobBinding.\(position).high"] = UInt8(action >> 8)
        }) { try await $0.ack(frame) }
    }

    public func setKnobMode(_ mode: UInt8) async throws {
        try require(template.capabilities.knob, "knob")
        guard mode <= 7 else { throw DeviceError.invalidArgument("knob mode") }
        try await setting("knobMode", mode, RogFrame.knobMode(mode))
    }

    public func setKnobMode(_ mode: UInt8, enabled: Bool) async throws {
        try require(template.capabilities.knob, "knob")
        guard mode <= 7 else { throw DeviceError.invalidArgument("knob mode") }
        try await setting("knobModeEnabled.\(mode)", enabled ? 1 : 0, RogFrame.enableKnobMode(mode, enabled: enabled))
    }

    public func setPollingRate(_ code: UInt8) async throws {
        guard template.capabilities.pollingRates?.contains(where: {
            $0.code == code && $0.supports(identity.link)
        }) == true else { throw DeviceError.invalidArgument("polling rate") }
        try await setting("pollingCode", code, RogFrame.pollingRate(code), profileScoped: false)
    }

    public func setIdleSleep(_ code: UInt8) async throws {
        try require(template.capabilities.deviceSettings == true, "idle sleep")
        guard code <= 4 || code == 255 else { throw DeviceError.invalidArgument("idle sleep") }
        try await setting("idleSleep", code, RogFrame.idleSleep(code), profileScoped: false)
    }

    public func setPowerSaving(_ code: UInt8) async throws {
        try require(template.capabilities.deviceSettings == true, "power saving")
        guard code <= 2 else { throw DeviceError.invalidArgument("power saving") }
        try await setting("powerSaving", code, RogFrame.powerSaving(code), profileScoped: false)
    }

    public func setLowBatteryThreshold(_ percent: UInt8) async throws {
        try require(template.capabilities.deviceSettings == true, "low battery threshold")
        guard percent <= 100 else { throw DeviceError.invalidArgument("low battery threshold") }
        try await setting("lowBatteryThreshold", percent, RogFrame.lowBatteryThreshold(percent), profileScoped: false)
    }

    private func setting(_ key: String, _ value: UInt8, _ frame: [UInt8], markDirty: Bool = true,
                         profileScoped: Bool = true) async throws {
        if profileScoped {
            try await mutate(key, markDirty: markDirty, profileChange: { $0.settings[key] = value }) {
                try await $0.ack(frame)
            }
        } else {
            try await mutate(key, markDirty: markDirty, change: { $0.settings[key] = value }) { try await $0.ack(frame) }
        }
    }

    private func mutate(_ operation: String, markDirty: Bool = true,
                        profileChange: (@Sendable (inout ProfileMirror) -> Void)? = nil,
                        change: @escaping @Sendable (inout DeviceMirror) -> Void = { _ in },
                        work: @escaping @Sendable (isolated RogDevice) async throws -> Void) async throws {
        try await transaction { device in
            guard device.activeLease == nil else { throw DeviceError.busy }
            let serial = try device.serial()
            let firmware = device.firmware
            let profile = device.activeProfile
            try Task.checkCancellation()
            do {
                try await work(device)
            } catch {
                try? await device.store.recordVerification(serial: serial, firmware: firmware, operation: operation,
                                                           result: (error as? TransportError) == .nak ? .rejected : .indeterminate)
                throw error
            }
            try await device.store.update(serial: serial) { mirror in
                if markDirty { mirror.dirtyRAM = true }
                if let profile, markDirty || profileChange != nil {
                    var data = mirror.profiles[profile, default: ProfileMirror()]
                    if markDirty { data.dirtyRAM = true }
                    profileChange?(&data)
                    mirror.profiles[profile] = data
                    if markDirty && profileChange != nil {
                        mirror.lighting = data.lighting
                        mirror.mappings = data.mappings
                        // Keep device-wide settings and mirror legacy profile keys for existing readers.
                        mirror.settings.merge(data.settings) { _, new in new }
                    }
                } else if let profileChange {
                    var legacy = ProfileMirror(dirtyRAM: mirror.dirtyRAM, lighting: mirror.lighting,
                                               mappings: mirror.mappings, settings: mirror.settings)
                    profileChange(&legacy)
                    mirror.lighting = legacy.lighting
                    mirror.mappings = legacy.mappings
                    mirror.settings = legacy.settings
                }
                change(&mirror)
                mirror.verification[firmware, default: [:]][operation] = .acknowledged
            }
        }
    }

    private func transaction<T: Sendable>(_ work: @escaping @Sendable (isolated RogDevice) async throws -> T) async throws -> T {
        try await gate.perform { try await work(self) }
    }

    private func ack(_ frame: [UInt8], timeout: Duration = .seconds(1)) async throws {
        _ = try await transport.request(role: .command, payload: frame, expectPrefix: Array(frame.prefix(2)), timeout: timeout)
    }

    private func read(_ query: RogRead) async throws -> [UInt8] {
        try await Self.query(query, through: transport)
    }

    private static func query(_ query: RogRead, through transport: any HIDTransport) async throws -> [UInt8] {
        try await transport.request(role: query.role, payload: query.frame, expectPrefix: Array(query.frame.prefix(2)))
    }

    private func require(_ supported: Bool, _ name: String) throws {
        guard supported else { throw DeviceError.unsupported(name) }
    }

    private func serial() throws -> String {
        guard let serial = identity.serial, !serial.isEmpty else { throw DeviceError.missingSerial }
        return serial
    }

    private func oledSlot(_ id: String) throws -> (OledSpec, OledSlotDescriptor) {
        guard template.capabilities.oledSlots, let oled = template.oled else { throw DeviceError.unsupported("OLED slots") }
        guard let slot = oled.slots.first(where: { $0.id == id }) else { throw DeviceError.invalidArgument("OLED slot") }
        return (oled, slot)
    }
}
