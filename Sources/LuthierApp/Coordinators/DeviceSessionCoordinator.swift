import AppKit
import CryptoKit
import DriverRegistry
import DriverSimulated
import HIDTransport
import KeyboardKit
import LightingEngine
import MacRemap
import OledStudio
import StateStore
import SwiftUI

@MainActor
extension StudioModel {
    struct DeviceChoice: Identifiable, Sendable {
        let id: UUID
        let device: any KeyboardDevice
    }

    struct DeviceKey: Codable, Equatable, Sendable {
        let templateID: String
        let fallback: DeviceIdentity

        init(_ device: any KeyboardDevice) {
            templateID = device.template.id
            fallback = device.identity
        }

        func matches(_ device: any KeyboardDevice) -> Bool {
            guard device.template.id == templateID, device.identity.vid == fallback.vid,
                  device.identity.isBuiltIn == fallback.isBuiltIn else { return false }
            if let serial = fallback.serial { return device.identity.serial == serial }
            // Only compare receiver serials from two successful vendor handshakes.
            if fallback.link == .receiver, let serial = fallback.transportSerial {
                let other = device.identity
                return other.link == .receiver && other.pid == fallback.pid
                    && other.transportSerial == serial && other.transportProductID == fallback.transportProductID
            }
            return device.identity == fallback
        }
    }

    var waitingForReceiver: Bool { receiverRetryTask != nil }

    var waitingKeyboardName: String? {
        guard waitingForReceiver else { return nil }
        return templates.first { $0.id == preferredDevice?.templateID }?.model ?? "无线键盘"
    }

    var connectionTitle: String {
        if demo { return "演示模式" }
        if reconnecting { return "重连中" }
        if waitingForReceiver { return "等待连接" }
        guard let device else { return "未连接" }
        switch device.identity.link {
        case .wired: return "USB 有线"
        case .receiver: return "2.4GHz"
        case .bluetooth: return "蓝牙"
        }
    }

    func reload() {
        if demo { perform(allowed: Self.switchable) { await self.loadDevices(demo: true, reload: true) } }
        else { requestRescan() }
    }

    static let switchable: [HardwareActivity] = [.idle, .directLighting, .restoringLighting, .oledInteraction, .oledSpectrum]

    func requestRescan() {
        guard !quitting else { return }
        scanPending = true
        guard scanTask == nil else { return }
        scanTask = Task { [weak self] in
            defer { self?.scanTask = nil }
            while !Task.isCancelled, self?.scanPending == true {
                guard let self else { return }
                if busy || isUploading {
                    do { try await Task.sleep(for: .milliseconds(100)) }
                    catch { return }
                    continue
                }
                scanPending = false
                guard !demo else { continue }
                starting = true
                await loadDevices(demo: false)
                starting = false
            }
        }
    }

    static func reboundChoice(in choices: [DeviceChoice], preferred: DeviceKey?) -> DeviceChoice? {
        if let preferred {
            let matches = choices.filter { preferred.matches($0.device) }
            return matches.first { $0.device.identity.link == .wired } ?? matches.first ?? choices.first
        }
        return choices.first
    }

    func setDemo(_ enabled: Bool) {
        guard demo != enabled else { return }
        perform(allowed: Self.switchable) { await self.loadDevices(demo: enabled) }
    }

    func selectDevice(_ id: UUID?) {
        guard id != selection else {
            if !demo, let device, !isUnverifiedReceiver(device) { preferredDevice = DeviceKey(device) }
            return
        }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModes()
            if !self.demo, let selected = self.choices.first(where: { $0.id == id }) {
                if self.isUnverifiedReceiver(selected.device) {
                    await self.loadDevices(demo: false, hardware: selected.device.identity)
                    return
                }
                await self.stopReceiverRetry()
                self.preferredDevice = DeviceKey(selected.device)
            }
            await self.activate(id)
        }
    }

    func loadDevices(demo requestedDemo: Bool, reload: Bool = false, templateID: String? = nil,
                     hardware: DeviceIdentity? = nil) async {
        await stopReceiverRetry()
        let previous = requestedDemo == demo ? device.map(DeviceKey.init) : nil
        if !requestedDemo { reconnecting = true }
        defer { reconnecting = false }
        do {
            do { try await stopLiveModes() }
            catch {
                appendEvent("旧会话清理：\(error.localizedDescription)")
                await lighting.disconnect()
                lightingToken = UUID()
                directState = .stopped
                liveColors = [:]
                oledMode = nil
            }
            let snapshot = try await Task.detached(priority: .userInitiated) { [registry] in
                try registry.templates.load()
            }.value
            let demos = registry.demoTemplates(in: snapshot.templates)
            demoLibrary = DevicePickerFilter(templates: demos)
            let next: [DeviceChoice]
            var target: UUID?
            if requestedDemo {
                let lookup = Dictionary(uniqueKeysWithValues: demos.map { ($0.id, $0) })
                if reload || !demo {
                    demoChoices.removeAll { lookup[$0.device.template.id] != $0.device.template }
                }
                guard let selected = (templateID ?? previous?.templateID).flatMap({ lookup[$0] }) ?? demos.first else {
                    throw DriverRegistryError.noDemoTemplate
                }
                if let cached = demoChoices.first(where: { $0.device.template == selected }) {
                    target = cached.id
                } else {
                    if let directory = demoKeymapDirectory {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    }
                    let name = SHA256.hash(data: Data(selected.id.utf8)).map { String(format: "%02x", $0) }.joined()
                    let url = demoKeymapDirectory?.appendingPathComponent(name + ".json")
                    let choice = DeviceChoice(id: UUID(), device: try registry.demo(template: selected, keymapFlashURL: url))
                    demoChoices.append(choice)
                    target = choice.id
                }
                next = demoChoices
                discoveryNotes = snapshot.issues
            } else {
                // Close existing vendor transports before opening replacement interfaces.
                let before = demo ? [] : choices.map(\.device.identity)
                await activate(nil)
                choices = []
                let result = try await discoverHardware(nil)
                next = result.devices.map { DeviceChoice(id: UUID(), device: $0) }
                let after = next.map(\.device.identity)
                for id in before where !after.contains(id) { logDevice("hid.disconnected", id) }
                for id in after where !before.contains(id) { logDevice("hid.connected", id) }
                for failure in result.failures { StudioLogger.shared.log("hid.discoveryFailed", ["error": failure]) }
                discoveryNotes = result.failures
            }
            guard !quitting else { return }
            templates = snapshot.templates
            demo = requestedDemo
            testingInput = false
            updateTap(prompt: false)
            choices = next
            if requestedDemo { await activate(target); return }
            let preferred = preferredDevice
            let matched: DeviceChoice?
            if let hardware {
                matched = next.first {
                    let actual = $0.device.identity
                    return actual.vid == hardware.vid && (actual.transportProductID ?? actual.pid) == hardware.pid
                        && actual.locationID == hardware.locationID
                }
            } else {
                matched = Self.reboundChoice(in: next, preferred: preferred)
            }
            let restored = matched.map { preferred?.matches($0.device) == true } ?? false
            if hardware != nil, let matched, isUnverifiedReceiver(matched.device) {
                if !hasPendingReceiver(for: preferred) { preferredDevice = nil }
                watchMissingReceiver()
                return
            }
            if hardware == nil, !restored {
                if hasPendingReceiver(for: preferred) {
                    watchMissingReceiver()
                    return
                }
                if let preferred, preferred.fallback.link == .receiver, let matched,
                   matched.device.identity.link == .receiver || matched.device.template.id == preferred.templateID {
                    message = "已发现其他键盘，请在顶部选择要连接的设备"
                    return
                }
            }
            if let matched, Self.ambiguous(matched, among: next),
               hardware != nil || !restored {
                message = "检测到多个匹配版本，请在顶部选择键盘型号"
                await activate(nil)
            } else {
                // Automatic system fallbacks must never become the user's preference.
                if let matched, hardware != nil || restored ||
                    (preferred == nil && registry.support(for: matched.device.template) == .supported) {
                    preferredDevice = DeviceKey(matched.device)
                }
                await activate(matched?.id)
            }
        } catch { present(error) }
    }

    private func isUnverifiedReceiver(_ device: any KeyboardDevice) -> Bool {
        device.identity.link == .receiver && registry.support(for: device.template) == .system
    }

    private func hasPendingReceiver(for preferred: DeviceKey?) -> Bool {
        let receivers = choices.map(\.device).filter { isUnverifiedReceiver($0) }
        guard !receivers.isEmpty else { return false }
        guard let preferred else {
            return choices.allSatisfy { registry.support(for: $0.device.template) == .system }
        }
        // The USB serial is not the vendor protocol serial. VID/PID only authorizes
        // probing. The keyboard must still match the saved key after discovery.
        return templates.first { $0.id == preferred.templateID }?.matches.contains { rule in
            rule.link == .receiver && receivers.contains {
                $0.identity.vid == rule.vid && $0.identity.pid == rule.pid
            }
        } == true
    }

    private func stopReceiverRetry() async {
        let task = receiverRetryTask
        receiverRetryTask = nil
        task?.cancel()
        await task?.value
    }

    private func watchMissingReceiver() {
        receiverRetryTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, !demo, !quitting else { return }
                guard !busy, hardwareActivity == .idle else { continue }
                let result = try? await discoverHardware(.receiver)
                guard !Task.isCancelled, !busy, !demo, hardwareActivity == .idle else { continue }
                if result?.devices.contains(where: { preferredDevice?.matches($0) ?? true }) == true {
                    requestRescan()
                    return
                }
            }
        }
    }

    private func logDevice(_ event: String, _ id: DeviceIdentity) {
        StudioLogger.shared.log(event, [
            "vid": String(id.vid), "pid": String(id.transportProductID ?? id.pid),
            "link": id.link.rawValue, "locationID": id.locationID.map { String($0) } ?? ""
        ])
    }

    private func activate(_ id: UUID?) async {
        stopMatrixRotation()
        matrixLastRow.removeAll()
        let previousUpload = uploadTask
        uploadTask?.cancel()
        importMediaTask?.cancel()
        pixelLoadTask?.cancel()
        let previousPoll = statusTask
        statusTask?.cancel()
        uploadToken = UUID()
        uploadTask = nil
        statusTask = nil
        cancelRecording()
        verifiedSystemMappings = []
        mappingResult = nil
        effectReadTask?.cancel()
        effectReadPending = false
        simulatedKnobs.removeAll()
        settings = SettingsState()
        dualSlotRecoveryPending = false
        storageKey = nil
        brightnessBeforeOff.removeAll()
        draftEffect = nil
        effectReadback = nil
        playback = .onboard
        cancelEffectPreview()
        cancelLiveEffect()
        let previousEvents = eventTask
        eventTask = nil
        previousEvents?.cancel()
        await previousUpload?.value
        await previousPoll?.value
        await previousEvents?.value
        endPixelEditing()
        tap.setHardwareFnHeld(false)
        pressedKeys = []
        pressedLayer = .base
        selectedOledAssetID = nil
        oledPreviewSlot = nil
        oledSpectrumLevels = []
        syncJob = nil
        currentOledSyncSlotIDs.removeAll()
        uploadProgress = nil
        mirror = nil
        status = DeviceStatus()
        receiverStatusFailed = false
        statusError = nil
        recovering = false
        selection = id
        guard !quitting, let device else { return }
        if !demo {
            storageKey = Self.storageIdentity(of: device)
        }
        if let source = device.capability((any KeyEventSource).self) {
            let stream = await source.events()
            guard selection == id else { return }
            eventTask = Task { [weak self] in
                for await event in stream {
                    guard let self, !Task.isCancelled, selection == id else { return }
                    receive(event)
                }
                if let self, selection == id, !Task.isCancelled {
                    tap.setHardwareFnHeld(false)
                    pressedKeys = []
                    pressedLayer = .base
                    if !demo { requestRescan() }
                }
            }
        }
        if !demo, let recovery = device.capability((any DirectLightingRecovery).self) {
            guard selection == id else { return }
            recovering = true
            do { try await recovery.recoverDirectLighting() }
            catch {
                guard selection == id else { return }
                playback = .failed(error.localizedDescription)
                present(error)
            }
            guard selection == id else { return }
            recovering = false
        }
        guard !Task.isCancelled, !quitting else { return }
        // Restore the journal before automatic OLED traffic. A reconnect does not authorize
        // a transfer or a display change on a keyboard with an interrupted upload.
        await refreshMirror()
        guard selection == id else { return }
        if interruptedSlots.isEmpty {
            if !sleeping { await syncClock(on: device) }
            guard selection == id else { return }
            await refreshStatus()
        }
        guard selection == id, !Task.isCancelled, !quitting else { return }
        if template?.oled?.kind == .dotMatrix, let asset = displayAssets.first {
            previewOledAsset(asset.id)
        }
        await restoreDualSlotIfReady()
        guard selection == id, !Task.isCancelled, !quitting else { return }
        startStatusPolling(choice: id)
        if !demo, let target = hidutilTarget {
            let rules = storedSystemMappings
            if rules.isEmpty {
                // External mappings also affect the inputs available to the Mac rule editor.
                if let actual = try? await hidutil.readback(target) { verifiedSystemMappings = actual }
                return
            }
            do {
                try await applySystem(rules, to: target, replacing: [])
                var config = remapConfig
                replaceRules(&config, target: target, mappings: rules)
                if config != remapConfig { _ = setRemap(config) }
            } catch { present(error) }
        }
    }

    func startStatusPolling(choice choiceID: UUID?) {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                let retrying = self?.dualSlotRecoveryPending == true || self?.receiverStatusFailed == true
                do { try await Task.sleep(for: .seconds(retrying ? 3 : 10)) }
                catch { return }
                // Let a pending HID read finish before a slot upload or device switch takes over.
                await Task { [weak self] in
                    guard let self, selection == choiceID, !busy, hardwareActivity == .idle,
                          interruptedSlots.isEmpty else { return }
                    if dualSlotRecoveryPending && configuredDualSlotMode != nil { retryDualSlotIfNeeded() }
                    else { await refreshStatus() }
                }.value
            }
        }
    }

    func selectProfile(_ index: UInt8) {
        guard index != activeProfile else { return }
        guard admit(Self.switchable) else { return }
        if isBoardDirty { pendingProfile = index }
        else { switchProfile(index, saving: false) }
    }

    func switchProfile(_ index: UInt8, saving: Bool) {
        pendingProfile = nil
        if saving && !interruptedSlots.isEmpty {
            message = "请在屏幕工作区重传或重置中断槽位"
            return
        }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModesForBoardWrite()
            if saving { try await self.flushPendingLiveEffect(saving: true) }
            try await self.capability((any ProfileSwitching).self)?.selectProfile(index)
            self.cancelEffectPreview()
            self.cancelLiveEffect()
            self.draftEffect = nil
            self.effectReadback = nil
            self.settings = SettingsState()
            self.status.activeProfile = index
            self.status.effect = nil
            self.tap.setHardwareFnHeld(false)
            self.pressedKeys = []
            await self.refreshStatus()
        }
    }

    func saveKeyboard() {
        guard interruptedSlots.isEmpty else { message = "请在屏幕工作区重传或重置中断槽位"; return }
        guard canSaveKeyboard else { return }
        if let liveEffectTask, liveEffectTask == operationTask, !isUploading, !sleeping, !quitting {
            saveAfterLiveEffect = true
            return
        }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModesForBoardWrite()
            try await self.flushPendingLiveEffect(saving: true)
        }
    }

    func commitKeyboard() async throws {
        guard let flash = capability((any FlashCommit).self) else { return }
        do {
            try await flash.commitToFlash()
            await refreshStatus()
            reportMapping(demo ? .simulated : .savedToKeyboard)
        } catch {
            reportMapping(.failed(error.localizedDescription))
            throw error
        }
    }

    func discardKeyboard() {
        guard isBoardDirty else { return }
        perform(allowed: Self.switchable) {
            guard let discard = self.capability((any RamDiscard).self) else {
                throw StudioError.discardUnavailable
            }
            try await self.stopLiveModesForBoardWrite()
            self.cancelLiveEffect()
            try await discard.discardRAMChanges()
            if self.pendingLiveEffect == nil { self.lightingDraft = nil }
            await self.refreshStatus()
        }
    }

    func changeDeviceSettings(_ action: @escaping @Sendable (any DeviceSettings) async throws -> Void) {
        guard let settings = capability((any DeviceSettings).self) else { return }
        changeRAM { _ in try await action(settings) }
    }

    func verifyPolicy() {
        guard let template else { return }
        do {
            let count = try registry.verifyPolicy(for: template)
            message = count.map { "\($0) 项策略校验通过" } ?? "当前驱动没有自定义 HID 写入"
        } catch { present(error) }
    }

    func openTemplates() {
        do {
            let folder = registry.templates.overrideDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch { present(error) }
    }

    func simulate(_ event: KeyboardEvent) {
        guard demo, let simulator = device as? SimulatedDevice else { return }
        Task {
            do {
                try await simulator.emit(event)
                if case let .keys(layer, pressed) = event, !pressed.isEmpty {
                    try await Task.sleep(for: .milliseconds(90))
                    try await simulator.emit(.keys(layer: layer, pressed: []))
                }
            } catch is CancellationError {
                return
            } catch {
                present(error)
            }
        }
    }

    private func recordReceiverFailure(_ error: any Error) {
        guard !demo, device?.identity.link == .receiver else { return }
        switch error as? TransportError {
        case .timeout, .disconnected, .io, .nak:
            // A timed-out HID session may reject all later requests. Confirm
            // the failure once before reopening it, even without a USB event.
            if receiverStatusFailed { requestRescan() }
            receiverStatusFailed = true
        default:
            receiverStatusFailed = false
        }
    }

    func refreshBasicStatus() async {
        guard let device else { return }
        let sessionID = selection
        do {
            let latest = try await device.readBasicStatus()
            guard !Task.isCancelled, sessionID == selection else { return }
            receiverStatusFailed = false
            status.effect = latest.effect
            let profileChanged = settings.profile != latest.activeProfile
            status.activeProfile = latest.activeProfile
            statusError = nil
            await refreshDynamicEffect()
            if profileChanged, sessionID == selection, !Task.isCancelled { await readDeviceSettings() }
        } catch {
            guard !Task.isCancelled, sessionID == selection else { return }
            statusError = String(describing: error)
            recordReceiverFailure(error)
        }
        guard sessionID == selection else { return }
        await refreshMirror()
    }

    func refreshStatus() async {
        guard let device else { return }
        let sessionID = selection
        let readGeneration = lightingReadGeneration
        do {
            let latest = try await device.readStatus()
            guard !Task.isCancelled, sessionID == selection else { return }
            status = latest
            receiverStatusFailed = false
            if readGeneration == lightingReadGeneration { effectReadPending = false }
            statusError = nil
            await refreshDynamicEffect()
            if sessionID == selection, !Task.isCancelled { await readDeviceSettings() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, sessionID == selection else { return }
            statusError = String(describing: error)
            settings.readError = "未能读取最新设置"
            recordReceiverFailure(error)
        }
        guard sessionID == selection else { return }
        await refreshMirror()
    }

    func refreshMirror() async {
        guard let device else { return }
        let id = selection
        if demo, let simulator = device as? SimulatedDevice, let serial = device.identity.serial {
            let snapshot = await simulator.snapshot()
            guard id == selection else { return }
            simulatedKnobs = snapshot.knobs
            var simulated = DeviceMirror(serial: serial)
            let profile = ProfileMirror(dirtyRAM: snapshot.dirtyRAM, lighting: snapshot.effect,
                                        mappings: snapshot.mappings, settings: snapshot.knobActions.reduce(into: [:]) { settings, pair in
                settings["knobBinding.\(pair.key).low"] = UInt8(truncatingIfNeeded: pair.value)
                settings["knobBinding.\(pair.key).high"] = UInt8(pair.value >> 8)
            }, dynamicSettings: snapshot.dynamicSettings, macros: snapshot.macros, socdPairs: snapshot.socdPairs)
            if let profileID = snapshot.status.activeProfile {
                simulated.profiles[profileID] = profile
                simulated.lastConfirmedProfile = profileID
            }
            simulated.dirtyRAM = snapshot.dirtyRAM
            simulated.mappings = snapshot.mappings
            simulated.macros = snapshot.macros
            simulated.socdPairs = snapshot.socdPairs
            simulated.dynamicSettings = snapshot.dynamicSettings
            simulated.lighting = snapshot.effect
            simulated.settings = snapshot.settings
            simulated.settings["oledBrightness"] = snapshot.oledBrightness
            simulated.settings["oledPower"] = snapshot.oledPower ? 1 : 0
            simulated.interruptedOledSlots = snapshot.interruptedOledSlots
            simulated.interruptedOledReceipts = snapshot.interruptedOledReceipts
            let confirmed = snapshot.oledSlots.filter { !snapshot.interruptedOledSlots.contains($0.key) }
            simulated.oledReceipts = confirmed.compactMapValues(\.receipt)
            simulated.oledFrameCounts = confirmed.mapValues { $0.frames.count }
            simulated.oledSlotTimings = confirmed.mapValues { OledSlotUploadTiming(delays: $0.frames.map(\.delayMs)) }
            mirror = simulated
        } else if let storageKey, storageKey.confidence != .readOnlyUnidentified {
            do {
                let saved = try await store.load(key: storageKey)
                if id == selection, self.storageKey == storageKey { mirror = saved }
            } catch {
                // A transient local read failure is not evidence that an upload was repaired.
                if id == selection, self.storageKey == storageKey {
                    StudioLogger.shared.log("device.mirrorReadFailed", ["error": String(describing: error)])
                }
            }
        }
    }

    private func receive(_ event: KeyboardEvent) {
        let summary: String
        switch event {
        case let .keys(layer, pressed):
            if !demo && (testingInput || StudioLogger.debugEvents) {
                StudioLogger.shared.log("hid.keys", ["layer": layer.rawValue, "pressed": pressed.joined(separator: ",")])
            }
            if testingInput, let layout = template?.layout {
                let resolver = resolver(layout)
                let down = layout.keys.filter { pressed.contains($0.id) }
                let flags = down.reduce(into: MacModifiers()) { flags, key in
                    let output = resolver.resolve(key, layer: layer).systemKey
                    flags.formUnion(MacKeyCode.modifier(forHIDUsage: output?.hidUsage))
                }
                let changed = down.filter { !pressedKeys.contains($0.id) }
                if let key = changed.first(where: { MacKeyCode.modifier(forHIDUsage: $0.hidUsage).isEmpty }) ?? changed.first {
                    inspectPhysical(key, layer: layer, modifiers: flags)
                }
            }
            pressedLayer = layer
            pressedKeys = Set(pressed)
            let descriptor = firmwareLayers.first { $0.index == layer.index }
            let fnHeld = descriptor?.isFnSemantic == true && !pressed.isEmpty
            var functionKeys = Set<UInt16>()
            if fnHeld, !demo, !sleeping, !quitting, tapRunning, inputMonitoringIssue == nil,
               let layout = template?.layout {
                functionKeys = resolver(layout).hardwareFunctionKeys(pressedKeys, layer: layer)
            }
            tap.setHardwareFnHeld(fnHeld, functionKeys: functionKeys)
            summary = "按键报告 · \(descriptor?.name ?? layer.rawValue) · \(pressed.count) 键"
        case let .profile(profile, effect):
            cancelEffectPreview()
            cancelLiveEffect()
            draftEffect = nil
            effectReadback = nil
            if status.activeProfile != profile { settings = SettingsState() }
            status.activeProfile = profile
            tap.setHardwareFnHeld(false)
            pressedKeys = []
            status.effect = effect
            scheduleEffectRead()
            summary = "切换配置 \(profile)"
        case .lightingChanged:
            scheduleEffectRead()
            summary = "键盘灯效变化"
        case let .battery(percent, charging, link):
            if let percent {
                if status.battery == nil { status.battery = BatteryInfo(percent: percent) }
                else { status.battery?.percent = percent }
            }
            if let charging { status.battery?.charging = charging }
            if let link {
                status.linkStatus = link
                if link == 1 { retryDualSlotIfNeeded() }
            }
            summary = "电池状态更新"
        case let .oledPage(page):
            status.oledPage = page
            summary = "OLED 页面 \(page)"
        default:
            summary = event.description
        }
        appendEvent(summary)
    }

    func appendEvent(_ summary: String) {
        events.insert(EventRow(message: summary), at: 0)
        if events.count > 80 { events.removeLast(events.count - 80) }
    }
}

@MainActor
extension StudioModel {
    struct SettingsState {
        var profile: UInt8?
        var confirmed: [String: SettingValue] = [:]
        var drafts: [String: SettingValue] = [:]
        var failures: [String: String] = [:]
        var readError: String?
        var notice: String?
        var generation = UUID()
    }

    var settingDescriptors: [DeviceSettingDescriptor] {
        capability((any DeviceSettings).self)?.settingDescriptors ?? []
    }

    func readDeviceSettings() async {
        guard let control = capability((any DeviceSettings).self) else { return }
        let session = selection
        let profile = status.activeProfile
        if settings.profile != profile { settings = SettingsState(profile: profile) }
        let token = UUID()
        settings.generation = token
        do {
            // A legacy status already contains all four values. Don't issue a second full HID poll.
            let values = template?.dynamicSettings == nil && !demo
                ? status.legacySettings : try await control.readSettings()
            guard !Task.isCancelled, session == selection, settings.generation == token,
                  profile == status.activeProfile else { return }
            settings.confirmed = values
            settings.readError = nil
        } catch {
            if settings.generation == token { settings.readError = "未能读取最新设置" }
        }
    }

    func editSetting(_ id: String, value: SettingValue) {
        guard let device, let descriptor = settingDescriptors.first(where: { $0.id == id }),
              descriptor.unavailableReason(on: device.identity.link) == nil else { return }
        settings.notice = nil
        settings.failures[id] = nil
        settings.drafts[id] = value == settings.confirmed[id] ? nil : value
        if template?.dynamicSettings == nil, canWriteHardware { applySettings() }
    }

    func applySettings() {
        guard let control = capability((any DeviceSettings).self), let device,
              !settings.drafts.isEmpty else { return }
        let drafts = settings.drafts
        let profile = status.activeProfile
        let session = selection
        perform(allowed: Self.switchable) { [self] in
            try await stopLiveModesForBoardWrite()
            settings.generation = UUID()
            settings.notice = nil
            for descriptor in control.settingDescriptors {
                guard session == selection, profile == status.activeProfile else { return }
                let id = descriptor.id
                guard let value = drafts[id] else { continue }
                do {
                    try descriptor.validate(value, link: device.identity.link)
                    try await control.setSetting(id, value: value)
                    settings.failures[id] = nil
                } catch {
                    settings.failures[id] = "应用失败，请重试"
                    appendEvent("未能应用「\(descriptor.title)」")
                }
            }
            await refreshStatus()
            guard session == selection, profile == status.activeProfile else { return }
            for (id, value) in drafts where settings.drafts[id] == value && settings.failures[id] == nil {
                if settings.readError == nil && settings.confirmed[id] == value {
                    settings.drafts[id] = nil
                } else {
                    settings.failures[id] = "键盘尚未确认，请重试"
                }
            }
            if settings.drafts.isEmpty {
                settings.notice = demo ? "已应用，仅在演示中生效" : isBoardDirty ? "已应用，尚未保存到键盘" : "键盘已确认"
            }
        }
    }

    func discardSettingDrafts() {
        settings.drafts.removeAll()
        settings.failures.removeAll()
        settings.notice = nil
    }

    static func storageIdentity(of device: any KeyboardDevice) -> DeviceStorageKey {
        if let stored = (device as? any DeviceStorageKeyProviding)?.storageKey { return stored }
        if let serial = device.identity.serial, !serial.isEmpty { return .hardwareSerial(serial) }
        return .init(canonicalID: "", confidence: .readOnlyUnidentified, displayLabel: "未识别")
    }

    var storageDescription: String {
        if demo { return "演示档案 · 与真实键盘隔离" }
        guard let storageKey else { return "未连接" }
        switch storageKey.confidence {
        case .hardwareSerial: return "硬件序列号"
        case .driverHardwareID: return "设备硬件标识"
        case .userAssigned: return "本地绑定档案 · \(storageKey.displayLabel)"
        case .readOnlyUnidentified: return "未识别 · 只读"
        }
    }
}

@MainActor
extension StudioModel {
    func probeEndpoints(copy: Bool) async -> String {
        let session = selection
        let identity = demo ? nil : device?.identity
        let templates = templates
        let (summary, report) = await Task.detached(priority: .utility) {
            let entries = IOKitTransport.probeAllDevices().filter { entry in
                guard let identity else { return true }
                return entry.vid == identity.vid && entry.pid == (identity.transportProductID ?? identity.pid)
                    && (identity.locationID == nil || entry.locationID == identity.locationID)
            }
            let sizes = [("输入", entries.map(\.maxInputReportSize)), ("输出", entries.map(\.maxOutputReportSize)),
                         ("特征", entries.map(\.maxFeatureReportSize))]
            let summary = sizes.compactMap { label, sizes -> String? in
                let lengths = Set(sizes.filter { $0 > 0 }).sorted().map(String.init)
                return lengths.isEmpty ? nil : label + " " + lengths.joined(separator: "/") + " B"
            }.joined(separator: " · ")
            let report = copy ? entries.map { entry in
                let matches = templates.filter { template in
                    template.matches.contains { rule in
                        rule.endpoints.contains { entry.matches(rule: rule, endpoint: $0, schema: template.schema) }
                    }
                }
                return entry.probeLine(matchingTemplateIDs: matches.map(\.id))
            }.joined(separator: "\n") : ""
            return (summary, report)
        }.value
        guard session == selection, !Task.isCancelled else { return "" }
        if copy {
            guard !report.isEmpty else { return "未发现可复制的 HID 端点" }
            let board = NSPasteboard.general
            board.clearContents()
            return board.setString(report, forType: .string) ? "已复制脱敏摘要" : "复制失败，请重试"
        }
        return summary.isEmpty ? "未读取到端点报告" : summary
    }

    var demoEndpointSummary: String {
        guard let rule = template?.matches.first(where: { $0.link == device?.identity.link }) else { return "无实体端点" }
        return rule.endpoints.map { endpoint in
            let type = template?.schema == 1 && endpoint.role == .events ? .input : endpoint.reportType
            return "\(type.rawValue) \(endpoint.reportSize) B"
        }.joined(separator: " · ") + "（模板）"
    }
}

extension DeviceLink {
    var connectionTitle: String {
        switch self {
        case .wired: "USB 有线"
        case .receiver: "2.4 GHz"
        case .bluetooth: "蓝牙"
        }
    }
}

@MainActor
extension StudioModel {
    struct HardwareCandidate: Identifiable {
        let id = UUID()
        let choiceID: UUID?
        let template: KeyboardTemplate
        let identity: DeviceIdentity
        let verification: String
        var battery: BatteryInfo?
        var ambiguous = false
        var profiles: [DeviceStorageKey] = []
    }

    static func ambiguous(_ choice: DeviceChoice, among devices: [DeviceChoice]) -> Bool {
        let target = choice.device.identity
        return devices.contains { other in
            let match = other.device.identity
            return other.device.template.id != choice.device.template.id
                && match.vid == target.vid && match.pid == target.pid && match.link == target.link
                && match.locationID == target.locationID && match.serial == target.serial
        }
    }

    func hardwareCandidates() async -> [HardwareCandidate] {
        // A demo session only inspects registry properties. No HID writes or transport claims.
        let connected: [DeviceChoice]
        let passive = demo
        if passive {
            let templates = templates
            connected = await Task.detached(priority: .userInitiated) { [registry] in
                let keyboards = (try? registry.systemKeyboards(in: templates)) ?? []
                return keyboards.map { DeviceChoice(id: UUID(), device: $0) }
            }.value
        } else { connected = choices }
        var rows: [HardwareCandidate] = []
        for choice in connected {
            guard !Task.isCancelled else { break }
            let keyboard = choice.device
            let identity = keyboard.identity
            let verification: String = switch registry.support(for: keyboard.template) {
            case .system: passive ? "待连接" : "系统键盘"
            case .pending: "协议待验证"
            case .supported: "协议已验证"
            case .simulation: "未验证"
            }
            var row = HardwareCandidate(choiceID: passive ? nil : choice.id, template: keyboard.template,
                                        identity: identity, verification: verification)
            row.ambiguous = Self.ambiguous(choice, among: connected)
            if row.ambiguous { rows.append(row); continue }
            if !passive, choice.id != selection, let source = keyboard.capability((any BatteryReporting).self) {
                row.battery = try? await source.readBattery()
            }
            if !passive, Self.storageIdentity(of: keyboard).confidence == .readOnlyUnidentified {
                row.profiles = (try? await store.localProfiles(templateID: keyboard.template.id,
                                                              vid: identity.vid, pid: identity.pid)) ?? []
            }
            rows.append(row)
        }
        return rows
    }

    func chooseHardware(_ row: HardwareCandidate, profile: DeviceStorageKey? = nil) {
        if demo {
            perform(allowed: Self.switchable) { await self.loadDevices(demo: false, hardware: row.identity) }
            return
        }
        guard let id = row.choiceID, let choice = choices.first(where: { $0.id == id }) else { return }
        guard let profile else { selectDevice(id); return }
        guard row.profiles.contains(profile), Self.storageIdentity(of: choice.device).confidence == .readOnlyUnidentified else { return }
        perform(allowed: Self.switchable) { [self] in
            try await stopLiveModes()
            let identity = choice.device.identity
            let bound = try await store.assignLocalProfile(templateID: choice.device.template.id, vid: identity.vid,
                                                           pid: identity.pid, locationID: identity.locationID, reusing: profile)
            await stopReceiverRetry()
            preferredDevice = DeviceKey(choice.device)
            if selection != id { await activate(id) }
            storageKey = bound
            await refreshMirror()
        }
    }

    func chooseDemoTemplate(_ id: String) {
        guard !demo || template?.id != id else { return }
        if demo, let existing = choices.first(where: { $0.device.template.id == id }) {
            selectDevice(existing.id)
        } else {
            perform(allowed: Self.switchable) { await self.loadDevices(demo: true, templateID: id) }
        }
    }
}
