import AppKit
import DriverRegistry
import DriverSimulated
import HIDTransport
import KeyboardKit
import LightingEngine
import MacRemap
import OledStudio
import StateStore
import ServiceManagement
import SwiftUI

enum PlaybackSource: Equatable {
    case shader(PerKeyShaderMode), clip(UUID)

    init(_ settings: LightingScheduler.Settings) {
        if settings.mode == .keyframeClip, let clip = settings.clip { self = .clip(clip.id) }
        else { self = .shader(settings.mode) }
    }
}

enum LightingPlayback: Equatable {
    case onboard, starting, playing(PlaybackSource), restoring, failed(String)
}

enum HardwareActivity: Equatable {
    case idle, directLighting, oledInteraction, oledSpectrum, oledSyncing, restoringLighting

    var notice: String {
        switch self {
        case .idle: "正在处理键盘操作"
        case .directLighting: "Mac 动画正在播放，请先停止播放"
        case .oledInteraction: "OLED 双槽互动正在运行"
        case .oledSpectrum: "OLED 实时频谱正在运行"
        case .oledSyncing: "OLED 正在同步中"
        case .restoringLighting: "正在恢复键盘灯效…"
        }
    }
}

@MainActor @Observable
final class StudioModel {
    struct DeviceChoice: Identifiable {
        let id: UUID
        let device: any KeyboardDevice
    }

    struct DeviceKey: Equatable {
        let templateID: String
        let serial: String?
        let fallback: DeviceIdentity

        init(_ device: any KeyboardDevice) {
            templateID = device.template.id
            serial = device.identity.serial
            fallback = device.identity
        }

        func matches(_ device: any KeyboardDevice) -> Bool {
            guard device.template.id == templateID else { return false }
            if let serial { return device.identity.serial == serial }
            return device.identity == fallback
        }
    }

    struct EventRow: Identifiable {
        let id = UUID()
        let time = Date()
        let message: String
    }

    enum StudioError: LocalizedError {
        case discardUnavailable

        var errorDescription: String? {
            switch self {
            case .discardUnavailable: "此设备没有经过验证的 RAM 回退命令。可通过键盘重新上电加载已保存的设置。"
            }
        }
    }

    private let store: StateStore
    private let workspaceNotifications: NotificationCenter
    private let defaults: UserDefaults
    let registry: DriverRegistry
    let library: OledAssetRepository
    let renderer: OledRenderCoordinator
    let posters: PosterCache
    let clipStore: KeyframeClipStore
    let lighting = LightingScheduler()
    let interaction = DualSlotInteractionEngine()
    private let remapStore: MacRemapStore
    private let tap = CGEventTapEngine()
    private let hidutil = HidutilRemapper()

    private var startupTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var permissionPoll: Task<Void, Never>?
    private var activationTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?
    private var liveCleanupTask: Task<Void, Never>?
    private var lightingReadGeneration = UUID()
    private var effectReadPending = false
    private var effectReadTask: Task<Void, Never>?
    private(set) var playback: LightingPlayback = .onboard {
        didSet {
            if case let .failed(reason) = playback {
                StudioLogger.shared.log("lighting.failed", ["error": reason])
            }
        }
    }
    private var brightnessBeforeOff: [UInt8?: UInt8] = [:]
    var restoreBrightness: UInt8 { brightnessBeforeOff[activeProfile] ?? 80 }
    var draftEffect: LightingEffect?
    var reportedEffect: EffectKind? { status.effect.flatMap(EffectKind.init(rawValue:)) }
    var lastAppliedEffect: LightingEffect? { mirror?.lighting(for: activeProfile) }
    var effectDescriptors: [EffectDescriptor] { capability((any OnboardEffects).self)?.descriptors ?? [] }
    var editingEffect: LightingEffect? {
        if let draftEffect { return correctingDirection(draftEffect) }
        guard let reportedEffect else { return nil }
        return boardEffect ?? newEffect(reportedEffect)
    }

    private func correctingDirection(_ effect: LightingEffect) -> LightingEffect {
        let options = effect.kind.descriptor.directionOptions
        guard let first = options.first, !options.contains(effect.direction) else { return effect }
        var corrected = effect
        corrected.direction = first
        return corrected
    }

    func newEffect(_ kind: EffectKind) -> LightingEffect {
        LightingEffect(kind: kind, color: lightPrimary, secondaryColor: lightSecondary,
                       direction: kind.descriptor.directionOptions.first ?? 0, speedLevel: .normal, colorMode: .single)
    }

    func editEffect(_ effect: LightingEffect) {
        if effect.brightness == 0, let previous = editingEffect?.brightness, previous > 0 {
            brightnessBeforeOff[activeProfile] = previous
        }
        draftEffect = effect
    }

    func toggleEditorBrightness() {
        guard var effect = editingEffect else { return }
        if draftEffect == nil, boardEffect != nil {
            setBacklight(enabled: effect.brightness == 0)
        } else {
            // Keep unapplied colors and example parameters local until the user applies them.
            effect.brightness = effect.brightness == 0 ? restoreBrightness : 0
            editEffect(effect)
        }
    }

    func quickEffect(_ kind: EffectKind) -> LightingEffect {
        var effect = newEffect(kind)
        guard let source = boardEffect ?? editingEffect else { return effect }
        if source.kind == kind { return source }
        effect.brightness = source.brightness
        effect.color = source.color
        effect.secondaryColor = source.secondaryColor
        effect.background = source.background
        let descriptor = kind.descriptor
        if descriptor.supportsColorMode {
            effect.colorMode = source.resolvedColorMode
        } else if descriptor.hasGradient || descriptor.hasPalette {
            effect.colorMode = source.resolvedColorMode == .random ? .random : .single
        }
        // Keep custom stops and palette for a round trip through a single-color mode.
        effect.gradient = source.gradient
        effect.palette = source.palette
        return effect
    }

    private var effectPreviewTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var pendingEffect: LightingEffect?
    private var starting = false
    private var recovering = false
    private var sleeping = false
    private var quitting = false
    private var demoChoices: [DeviceChoice] = []
    private var monitor: HIDDeviceMonitor?
    private var monitorTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanPending = false
    private var preferredDevice: DeviceKey?
    private var clipSaveTask: Task<Void, Never>?
    private var recipeSaveTasks: [String: Task<Void, Never>] = [:]
    private var recordingToken = UUID()
    private var demoKeyMonitor: Any?
    private(set) var hardwareRemap = MacRemapConfig()
    private(set) var demoRemap = MacRemapConfig()
    private var verifiedSystemMappings: [HidutilMapping] = []
    private let trustCheck: (Bool) -> Bool
    private(set) var recordingModifiers = MacModifiers()
    private(set) var mappingResult: MappingApplyResult?
    var shouldSwallowPreviewKeys = false
    var isFrameEditorActive = false
    var testingInput = false {
        didSet {
            tap.setDiagnosticsEnabled(testingInput && !demo)
            if testingInput != oldValue {
                StudioLogger.shared.log("input.testing", ["enabled": String(testingInput), "demo": String(demo)])
            }
            diagnostic = nil
        }
    }
    struct InputDiagnostic {
        var physical: KeyDescriptor?
        var resolved: ResolvedMapping?
        var input: KeyCombo?
        var decision: RemapDecision?
        var rawFlags: String?
        var inputTimestamp: UInt64?
        var status: String
        let time = ContinuousClock.now

        func matches(_ combo: KeyCombo?) -> Bool {
            // HID and Quartz can disagree on modifiers and either one can arrive first.
            guard let combo else { return false }
            return combo.keyCode == (input ?? resolved?.input)?.keyCode && time.duration(to: .now) <= .milliseconds(250)
        }
    }
    private(set) var diagnostic: InputDiagnostic?

    func inspectPhysical(_ key: KeyDescriptor, layer: KeyLayer, modifiers: MacModifiers) {
        guard testingInput, let layout = template?.layout else { return }
        let match = resolver(layout).resolve(key, layer: layer, modifiers: modifiers)
        if diagnostic?.physical == nil, diagnostic?.matches(match.input) == true {
            diagnostic?.physical = key
            diagnostic?.resolved = match
        } else {
            let status = demo ? "演示模拟 · 未派发" : tapRunning ? "尚未收到系统事件" : "Mac 增强未监听"
            diagnostic = InputDiagnostic(physical: key, resolved: match, status: status)
        }
    }
    private var tapSession = UUID()
    private var postingDenied = false
    private var lightingToken = UUID()
    private var interactionToken = UUID()
    private var uploadToken = UUID()

    var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: "luthier.appearance") }
    }

    var demo = CommandLine.arguments.contains("--demo")
    var choices: [DeviceChoice] = []
    var selection: UUID?
    var device: (any KeyboardDevice)? { choices.first { $0.id == selection }?.device }
    var template: KeyboardTemplate? { device?.template }
    var templates: [KeyboardTemplate] = []
    var discoveryNotes: [String] = []
    var status = DeviceStatus()
    var mirror: DeviceMirror?
    var busy: Bool { starting || recovering || operationTask != nil || liveCleanupTask != nil || sleeping || quitting }
    var statusError: String? {
        didSet {
            if let statusError, statusError != oldValue {
                StudioLogger.shared.log("hid.statusFailed", ["error": statusError])
            }
        }
    }
    var message: String?
    var errorMessage: String?
    var events: [EventRow] = []
    var liveColors: [String: RGB] = [:]
    private(set) var directState: LightingScheduler.Status = .stopped {
        didSet {
            if directState == .restoring {
                if oldValue != .restoring { restorationStartedAt = .now }
            } else {
                restorationStartedAt = nil
            }
        }
    }
    private(set) var restorationStartedAt: Date?
    private(set) var directBrightness = 1.0
    var oledMode: DualSlotInteractionEngine.Mode?
    var uploadProgress: OledUploadProgress?
    var isUploading: Bool { uploadTask != nil }
    var isDirect: Bool { directState != .stopped }
    var hardwareActivity: HardwareActivity {
        if directState == .restoring { return .restoringLighting }
        if isUploading { return .oledSyncing }
        if isDirect { return .directLighting }
        switch oledMode {
        case .dualSlot: return .oledInteraction
        case .spectrum: return .oledSpectrum
        case nil: return .idle
        }
    }
    var canWriteHardware: Bool { device != nil && !busy && hardwareActivity == .idle }
    var isBoardDirty: Bool { mirror?.dirtyRAM(for: activeProfile) == true }
    var isDirty: Bool { isBoardDirty }
    var activeProfile: UInt8? { status.activeProfile ?? mirror?.lastConfirmedProfile }
    var interruptedSlots: Set<String> { mirror?.interruptedOledSlots ?? [] }
    var canSaveKeyboard: Bool {
        isBoardDirty && interruptedSlots.isEmpty && capability((any FlashCommit).self) != nil
    }
    var saveTitle: String {
        if !interruptedSlots.isEmpty { return "先重传 OLED" }
        if isBoardDirty { return "保存到键盘 ⌘S" }
        return "已同步"
    }
    var pendingProfile: UInt8?
    var pressedKeys: Set<String> = []
    var pressedLayer: KeyLayer = .base
    var syncJob: OledSyncJob?
    var clips: [KeyframeClip] = []
    private(set) var oledAssignments: [String: [String: String]] {
        didSet { defaults.set(oledAssignments, forKey: "luthier.oledAssignments") }
    }
    var openOledWorkspace = false
    // The first custom slot can share its page with the factory presets.
    var activeNativePreset: Int? {
        guard oledMode == nil, let spec = template?.oled, let slots = capability((any OledSlots).self),
              status.oledPage == slots.nativePage, let index = status.oledSlot,
              Int(index) < spec.nativePresets else { return nil }
        return Int(index)
    }
    var activeOledSlot: String? {
        guard !isSpectrumActive, activeNativePreset == nil, let page = status.oledPage else { return nil }
        return template?.oled?.slots.first { $0.page == page }?.id
    }
    let oledPreview = OledPreviewPlayer()
    private(set) var selectedOledAssetID: String?
    private(set) var oledPreviewSlot: String?
    var oledSpectrumLevels: [UInt8] = []
    var previewNativePreset: OledPresetDescriptor? {
        guard oledPreviewSlot == nil, selectedOledAssetID == nil, let index = activeNativePreset else { return nil }
        return template?.oled?.presetDescriptor(at: index)
    }
    var selectedOledAsset: OledAssetSummary? {
        guard previewNativePreset == nil else { return nil }
        return assets.first { $0.id == selectedOledAssetID } ?? assets.first
    }
    var previewSlotLabel: String? {
        previewNativePreset.map { "内置 #\($0.id)" } ?? oledPreviewSlot.map { "槽位 \($0)" }
    }
    var isSpectrumActive: Bool { if case .spectrum = oledMode { true } else { false } }
    var isInteractionActive: Bool { if case .dualSlot = oledMode { true } else { false } }
    var lightPrimary = RGB(255, 46, 147)
    var lightSecondary = RGB(0, 229, 255)
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var recording = false
    var reconnecting = false
    var localFileAction: LocalFileAction?
    var importMediaTask: Task<Void, Never>?

    enum LocalFileAction { case importConfig, exportConfig }

    var assets: [OledAssetSummary] = []
    var remapConfig: MacRemapConfig {
        get { demo ? demoRemap : hardwareRemap }
        set {
            if demo { demoRemap = newValue }
            else { hardwareRemap = newValue }
        }
    }
    var hasPendingMacRules: Bool {
        remapConfig.l2Enabled && (remapConfig.macFunctionRowEnabled || remapConfig.customRules.contains(where: \.enabled))
    }
    var axTrusted = false
    var tapRunning = false
    private(set) var frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    var connectionTitle: String {
        if demo { return "演示模式" }
        if reconnecting { return "重连中" }
        guard let device else { return "未连接" }
        switch device.identity.link {
        case .wired: return "USB 有线"
        case .receiver: return "2.4GHz"
        case .bluetooth: return "蓝牙"
        }
    }

    init(workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
         defaults: UserDefaults = .standard, clipStore: KeyframeClipStore = KeyframeClipStore(),
         remapStore: MacRemapStore = MacRemapStore(), library: OledAssetRepository = .init(),
         trustCheck: @escaping (Bool) -> Bool = accessibilityTrusted) {
        self.trustCheck = trustCheck
        self.library = library
        renderer = OledRenderCoordinator(repository: library)
        posters = PosterCache(repository: library)
        let store = StateStore()
        self.store = store
        self.workspaceNotifications = workspaceNotifications
        self.defaults = defaults
        self.clipStore = clipStore
        self.remapStore = remapStore
        theme = AppTheme(rawValue: defaults.string(forKey: "luthier.appearance") ?? "") ?? .obsidianPro
        oledAssignments = defaults.dictionary(forKey: "luthier.oledAssignments") as? [String: [String: String]] ?? [:]
        registry = DriverRegistry(store: store)
    }

    func start() async {
        if startupTask == nil, !quitting {
            startupTask = Task { [weak self] in await self?.bootstrap() }
        }
        await startupTask?.value
    }

    private func bootstrap() async {
        starting = true
        defer { starting = false }
        do { hardwareRemap = try remapStore.load() }
        catch { present(error) }
        do { clips = try await clipStore.load() }
        catch { present(error) }
        do {
            let savedLibrary = try await library.load()
            assets = savedLibrary.assets
            discoveryNotes = savedLibrary.issues
        } catch { present(error) }
        let monitor = registry.monitorDevices()
        self.monitor = monitor
        monitorTask = Task { [weak self] in
            for await _ in monitor.events() {
                guard let self, !Task.isCancelled else { return }
                if !demo { requestRescan() }
            }
        }
        let becameActive = NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
        activationTask = Task { [weak self] in
            for await _ in becameActive {
                guard let self, !quitting else { return }
                refreshPermission()
            }
        }
        let activated = workspaceNotifications.notifications(named: NSWorkspace.didActivateApplicationNotification)
        let willSleep = workspaceNotifications.notifications(named: NSWorkspace.willSleepNotification)
        let didWake = workspaceNotifications.notifications(named: NSWorkspace.didWakeNotification)
        workspaceTask = Task { [weak self] in
            for await _ in activated {
                guard let self else { return }
                frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                tap.setFrontmostBundleID(frontmostBundleID)
                refreshPermission()
            }
        }
        sleepTask = Task { [weak self] in
            for await _ in willSleep {
                guard let self else { return }
                sleeping = true
                _ = stopForLifecycle()
            }
        }
        wakeTask = Task { [weak self] in
            for await _ in didWake {
                guard let self else { return }
                sleeping = false
                await liveCleanupTask?.value
                if demo { await syncClock(on: device) }
                else { requestRescan() }
            }
        }
        await loadDevices(demo: demo)
    }

    func reload() {
        if demo { perform(allowed: Self.switchable) { await self.loadDevices(demo: true, reload: true) } }
        else { requestRescan() }
    }

    private static let switchable: [HardwareActivity] = [.idle, .directLighting, .restoringLighting, .oledInteraction, .oledSpectrum]
    private static let oledControls: [HardwareActivity] = [.idle, .oledInteraction, .oledSpectrum]

    private func requestRescan() {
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
        guard id != selection else { return }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModes()
            if !self.demo, let selected = self.choices.first(where: { $0.id == id }) {
                self.preferredDevice = DeviceKey(selected.device)
            }
            await self.activate(id)
        }
    }

    private func loadDevices(demo requestedDemo: Bool, reload: Bool = false) async {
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
            let snapshot = try registry.templates.load()
            let next: [DeviceChoice]
            if requestedDemo {
                if demoChoices.isEmpty || reload {
                    demoChoices = try registry.demoTemplates().map { template in
                        if let existing = demoChoices.first(where: { $0.device.template == template }) { return existing }
                        return DeviceChoice(id: UUID(), device: try registry.demo(templateID: template.id))
                    }
                }
                next = demoChoices
                discoveryNotes = snapshot.issues
            } else {
                // Close existing vendor transports before opening replacement interfaces.
                let before = demo ? [] : choices.map(\.device.identity)
                await activate(nil)
                choices = []
                let result = try await registry.discover()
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
            let matched = Self.reboundChoice(in: next, preferred: requestedDemo ? previous : preferredDevice ?? previous)
            if !requestedDemo, preferredDevice == nil, let matched { preferredDevice = DeviceKey(matched.device) }
            await activate(matched?.id)
        } catch { present(error) }
    }

    private func logDevice(_ event: String, _ id: DeviceIdentity) {
        StudioLogger.shared.log(event, [
            "vid": String(id.vid), "pid": String(id.transportProductID ?? id.pid),
            "link": id.link.rawValue, "locationID": id.locationID.map { String($0) } ?? ""
        ])
    }

    private func activate(_ id: UUID?) async {
        cancelRecording()
        verifiedSystemMappings = []
        mappingResult = nil
        effectReadTask?.cancel()
        effectReadPending = false
        brightnessBeforeOff.removeAll()
        draftEffect = nil
        playback = .onboard
        cancelEffectPreview()
        let previousEvents = eventTask
        eventTask = nil
        previousEvents?.cancel()
        let previousPoll = statusTask
        statusTask = nil
        previousPoll?.cancel()
        await previousPoll?.value
        await previousEvents?.value
        tap.setHardwareFnHeld(false)
        pressedKeys = []
        pressedLayer = .base
        selectedOledAssetID = nil
        oledPreviewSlot = nil
        oledSpectrumLevels = []
        syncJob = nil
        mirror = nil
        status = DeviceStatus()
        statusError = nil
        selection = id
        guard !quitting, let device else { return }
        if let source = device.capability((any KeyEventSource).self) {
            let stream = await source.events()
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
            recovering = true
            do { try await recovery.recoverDirectLighting() }
            catch { playback = .failed(error.localizedDescription); present(error) }
            recovering = false
        }
        guard !Task.isCancelled, !quitting else { return }
        if !sleeping { await syncClock(on: device) }
        await refreshStatus()
        guard !Task.isCancelled, !quitting else { return }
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

    private func startStatusPolling(choice id: UUID?) {
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) }
                catch { return }
                // Let a pending HID read finish before a slot upload or device switch takes over.
                await Task { [weak self] in
                    if let self, selection == id, !busy, hardwareActivity == .idle { await refreshStatus() }
                }.value
            }
        }
    }

    func capability<C>(_ type: C.Type) -> C? { device?.capability(type) }

    func setEffect(_ effect: LightingEffect) {
        cancelEffectPreview()
        applyEffect(effect)
    }

    func previewEffect(_ effect: LightingEffect) {
        guard effect.kind == .static else { return }
        if effectPreviewTask == nil, !canWriteHardware { showBusy(); return }
        pendingEffect = effect
        guard effectPreviewTask == nil else { return }
        effectPreviewTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(60)) }
                catch { return }
                guard let self else { return }
                guard let effect = pendingEffect, canWriteHardware else {
                    pendingEffect = nil
                    effectPreviewTask = nil
                    return
                }
                pendingEffect = nil
                applyEffect(effect)
                await operationTask?.value
                if Task.isCancelled { return }
                if pendingEffect == nil {
                    effectPreviewTask = nil
                    return
                }
            }
        }
    }

    func cancelEffectPreview() {
        effectPreviewTask?.cancel()
        effectPreviewTask = nil
        pendingEffect = nil
    }

    private func applyEffect(_ effect: LightingEffect) {
        guard let effects = capability((any OnboardEffects).self) else { return }
        perform {
            try await effects.setEffect(effect)
            await self.refreshBasicStatus()
            if let draft = self.draftEffect, self.correctingDirection(draft) == effect { self.draftEffect = nil }
        }
    }

    func selectProfile(_ index: UInt8) {
        guard index != activeProfile else { return }
        guard admit(Self.oledControls) else { return }
        if isBoardDirty { pendingProfile = index }
        else { switchProfile(index, saving: false) }
    }

    func switchProfile(_ index: UInt8, saving: Bool) {
        pendingProfile = nil
        if saving && !interruptedSlots.isEmpty {
            message = "请先完成中断的 OLED 槽位重传"
            return
        }
        perform(allowed: Self.oledControls) {
            try await self.stopInteraction()
            if saving { try await self.capability((any FlashCommit).self)?.commitToFlash() }
            try await self.capability((any ProfileSwitching).self)?.selectProfile(index)
            self.cancelEffectPreview()
            self.draftEffect = nil
            self.status.activeProfile = index
            self.status.effect = nil
            self.pressedKeys = []
            await self.refreshStatus()
        }
    }

    func resolver(_ layout: KeyboardLayout) -> MappingResolver {
        MappingResolver(layout: layout, firmware: boardMappings, system: hidutilMappings,
                        config: remapConfig, running: demo || tapRunning, postingDenied: !demo && postingDenied,
                        frontmostBundleID: frontmostBundleID)
    }

    @discardableResult
    private func reportMapping(_ result: MappingApplyResult) -> MappingApplyResult {
        mappingResult = result
        message = result.title
        return result
    }

    func setMapping(key: KeyDescriptor, layer: KeyLayer, action: FirmwareAction) {
        guard let mapper = capability((any FirmwareKeymap).self), canWriteHardware else {
            reportMapping(.failed("当前无法应用键盘映射"))
            return
        }
        let mapping = FirmwareMapping(keyID: key.id, layer: layer, action: action)
        perform {
            do {
                try await mapper.setMapping(mapping)
                await self.refreshStatus()
                if let layout = self.template?.layout {
                    let result = self.resolver(layout).resolve(key, layer: layer)
                    if result.finalAction != nil || result.systemKey != result.firmwareKey {
                        self.reportMapping(.shadowed("已应用到键盘，输出还会被 Mac 映射修改"))
                        return
                    }
                }
                self.reportMapping(self.demo ? .simulated : .appliedToKeyboardRAM)
            } catch {
                self.reportMapping(.failed(error.localizedDescription))
                throw error
            }
        }
    }

    func setKnobAction(position: UInt8, action: UInt16) {
        changeRAM { try await $0.capability((any KnobControl).self)?.setKnobAction(position: position, action: action) }
    }

    func setKnobMode(_ mode: UInt8) {
        changeRAM { try await $0.capability((any KnobControl).self)?.setKnobMode(mode) }
    }

    func showingNative(_ index: Int) -> Bool {
        activeNativePreset == index
    }

    func showNative(_ index: UInt8) {
        guard let slots = capability((any OledSlots).self) else { return }
        perform(allowed: Self.oledControls) {
            try await self.stopInteraction()
            try await slots.showNativePreset(index)
            self.status.oledPage = slots.nativePage
            self.status.oledSlot = index
            self.selectedOledAssetID = nil
            self.oledPreviewSlot = nil
            await self.refreshStatus()
        }
    }

    func showSlot(_ slot: String) {
        guard let slots = capability((any OledSlots).self) else { return }
        perform(allowed: Self.oledControls) {
            try await self.stopInteraction()
            try await slots.showSlot(slot)
            self.didDisplaySlot(slot)
            if self.isOledSynced(slot) { self.previewOledSlot(slot) }
            await self.refreshStatus()
        }
    }

    private func didDisplaySlot(_ slot: String) {
        status.oledPage = template?.oled?.slots.first { $0.id == slot }?.page
        status.oledSlot = nil
    }

    func saveKeyboard() {
        guard interruptedSlots.isEmpty else { message = "请先完成中断的 OLED 槽位重传"; return }
        guard isBoardDirty, let flash = capability((any FlashCommit).self) else { return }
        perform(allowed: Self.oledControls) {
            try await self.stopInteraction()
            do {
                try await flash.commitToFlash()
                await self.refreshStatus()
                self.reportMapping(self.demo ? .simulated : .savedToKeyboard)
            } catch {
                self.reportMapping(.failed(error.localizedDescription))
                throw error
            }
        }
    }

    func discardKeyboard() {
        guard isBoardDirty else { return }
        perform {
            guard let discard = self.capability((any RamDiscard).self) else {
                throw StudioError.discardUnavailable
            }
            try await discard.discardRAMChanges()
            await self.refreshStatus()
        }
    }

    func startLighting(_ settings: LightingScheduler.Settings) {
        perform(allowed: Self.oledControls) { [self] in
            guard let device = self.device else { return }
            try await self.stopInteraction()
            guard !sleeping, !quitting else { return }
            self.directBrightness = settings.brightness
            let token = UUID()
            self.lightingToken = token
            self.liveColors = [:]
            self.playback = .starting
            do {
                try await self.lighting.start(device: device, settings: settings, onFrame: { [weak self] frame in
                    Task { @MainActor in if self?.lightingToken == token { self?.liveColors = frame } }
                }, onStatus: { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.lightingToken == token else { return }
                        switch state {
                        case let .failed(reason):
                            self.playback = .failed(reason)
                            self.errorMessage = reason
                            if self.directState == .restoring { self.directState = state }
                        case .restoring:
                            self.playback = .restoring
                            self.directState = state
                        case .stopped:
                            self.directState = state
                            self.liveColors = [:]
                            await self.refreshBasicStatus()
                        case .running: break
                        }
                    }
                })
                self.directState = .running
                self.playback = .playing(PlaybackSource(settings))
            } catch {
                self.playback = .failed(error.localizedDescription)
                throw error
            }
        }
    }

    func updateLighting(_ settings: LightingScheduler.Settings) {
        guard directState == .running, playback == .playing(PlaybackSource(settings)) else { return }
        Task { await lighting.update(settings, preservingBrightness: true) }
    }

    func setDirectBrightness(_ value: Double) {
        guard directState == .running else { return }
        directBrightness = min(1, max(0, value))
        Task { await lighting.setBrightness(directBrightness) }
    }

    func stopLighting() {
        perform(allowed: [.directLighting, .restoringLighting]) {
            try await self.returnLighting()
            await self.refreshStatus()
        }
    }

    private func returnLighting() async throws {
        guard isDirect else { return }
        playback = .restoring
        directState = .restoring
        do {
            try await lighting.stopAndRelease()
            playback = .onboard
            directState = .stopped
            liveColors = [:]
            lightingToken = UUID()
        } catch {
            playback = .failed(error.localizedDescription)
            directState = .failed(error.localizedDescription)
            throw error
        }
    }

    func setInteraction(_ mode: DualSlotInteractionEngine.Mode?) {
        if case let .dualSlot(active, idle, _, _, _) = mode,
           active == idle || !isOledSynced(active) || !isOledSynced(idle) {
            message = "请先为槽位 A 和 B 分配并同步素材"
            return
        }
        perform(allowed: Self.oledControls) { [self] in
            try await self.stopInteraction()
            guard !sleeping, !quitting, !isDirect, let mode, let device = self.device else { return }
            let token = UUID()
            self.interactionToken = token
            try await self.interaction.start(device: device, mode: mode, onLevels: { [weak self] values in
                Task { @MainActor [weak self] in
                    if self?.interactionToken == token { self?.oledSpectrumLevels = values }
                }
            }) { [weak self] reason in
                Task { @MainActor in
                    guard self?.interactionToken == token else { return }
                    StudioLogger.shared.log("oled.interactionFailed", ["error": reason])
                    self?.oledMode = nil
                    self?.errorMessage = reason
                }
            }
            self.oledMode = mode
            if case let .dualSlot(_, idle, _, _, _) = mode { didDisplaySlot(idle) }
        }
    }

    private func stopInteraction() async throws {
        defer {
            oledMode = nil
            oledSpectrumLevels = []
            interactionToken = UUID()
        }
        try await interaction.stop()
    }

    private func stopLiveModes() async throws {
        cancelEffectPreview()
        if let uploadTask {
            uploadTask.cancel()
            await uploadTask.value
        }
        do { try await returnLighting() }
        catch {
            try? await stopInteraction()
            throw error
        }
        try await stopInteraction()
    }

    func importMedia(_ url: URL, crop: OledCropMode) {
        importMedia([url], crop: crop)
    }

    func importMedia(_ urls: [URL], crop: OledCropMode, assigning slot: String? = nil) {
        guard importMediaTask == nil else { message = "正在导入 OLED 素材"; return }
        guard let spec = template?.oled else { return }
        let selected = selection
        importMediaTask = Task { [weak self] in
            guard let self else { return }
            defer { importMediaTask = nil }
            for url in urls {
                guard !Task.isCancelled else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    let asset = try await OledMediaDecoder().decode(url, crop: crop, maxFrames: spec.maxFrames,
                                                                    minFrameDelayMs: spec.minFrameMs)
                    let summary = try await library.save(asset)
                    assets.append(summary)
                    guard selection == selected else { continue }
                    if let slot {
                        assignAsset(asset.id, to: slot)
                        previewOledSlot(slot)
                    } else { previewOledAsset(asset.id) }
                    message = "已导入 \(asset.name)"
                } catch { present(error) }
            }
        }
    }

    func syncOledSlots(_ items: [(slot: String, asset: OledAssetSummary)], showAfterSync: Bool = true) {
        guard !items.isEmpty, admit(Self.switchable),
              let spec = template?.oled, let slots = capability((any OledSlots).self) else { return }
        let requested = spec.slots.compactMap { slot in items.first { $0.slot == slot.id } }
        guard !requested.isEmpty else { return }
        let previousPreset = activeNativePreset
        let previousSlot = activeOledSlot
        let previousPage = status.oledPage
        let selected = selection
        let token = UUID()
        uploadToken = token
        let previous = syncJob?.items ?? []
        let next = requested.map { OledSlotSyncItem(slotID: $0.slot, assetID: $0.asset.id, assetName: $0.asset.name) }
        syncJob = OledSyncJob(id: token, items: previous.filter { prior in !next.contains { $0.id == prior.id } } + next)
        let poll = statusTask
        statusTask = nil
        poll?.cancel()
        uploadProgress = nil
        uploadTask = Task { [self] in
            await poll?.value
            do {
                try Task.checkCancellation()
                try await returnLighting()
                try await stopInteraction()
                var lastSynced: String?
                for (slot, asset) in requested {
                    try Task.checkCancellation()
                    updateSyncItem(slot, .uploading(.init(completedPackets: 0, totalPackets: 0, packetsPerSecond: 0), etaSeconds: nil))
                    do {
                        await recipeSaveTasks[asset.id]?.value
                        guard !assets.contains(where: { $0.id == asset.id && $0.receipt != asset.receipt }) else {
                            throw OledMediaError.invalidAsset
                        }
                        let processor = Task.detached(priority: .userInitiated) { [library] in
                            let frames = try await library.frames(assetID: asset.id, revision: asset.contentRevision, spec: spec)
                            let processed = try OledFrameProcessor.process(frames, recipe: asset.recipe, width: spec.width,
                                                                          height: spec.height, minFrameMs: spec.minFrameMs)
                            return OledAnimation(frames: processed.frames, receipt: asset.receipt)
                        }
                        let animation = try await withTaskCancellationHandler {
                            try await processor.value
                        } onCancel: { processor.cancel() }
                        try Task.checkCancellation()
                        try await slots.upload(animation, to: slot) { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self, uploadToken == token, case let .uploading(old, _) = syncState(slot),
                                      progress.completedPackets >= old.completedPackets else { return }
                                let eta = progress.packetsPerSecond > 0
                                    ? Double(progress.totalPackets - progress.completedPackets) / progress.packetsPerSecond : nil
                                uploadProgress = progress
                                updateSyncItem(slot, .uploading(progress, etaSeconds: eta))
                            }
                        }
                        lastSynced = slot
                        didDisplaySlot(slot)
                        updateSyncItem(slot, .succeeded)
                    } catch is CancellationError {
                        updateSyncItem(slot, .cancelled)
                        throw CancellationError()
                    } catch {
                        StudioLogger.shared.log("oled.uploadFailed", ["slot": slot, "error": String(describing: error)])
                        updateSyncItem(slot, .failed(error.localizedDescription))
                    }
                }
                try Task.checkCancellation()
                if let lastSynced, selected == selection, !quitting {
                    // Upload itself can start playback. Restore a known prior display when opted out.
                    if showAfterSync {
                        try await slots.showSlot(lastSynced)
                        didDisplaySlot(lastSynced)
                        previewOledSlot(lastSynced)
                    } else if let previousPreset {
                        try await slots.showNativePreset(UInt8(previousPreset))
                    } else if let previousSlot, previousSlot != lastSynced {
                        try await slots.showSlot(previousSlot)
                    } else if let previousPage, previousSlot == nil {
                        try await slots.showOledPage(previousPage)
                    }
                }
            } catch is CancellationError {
                for item in next where syncState(item.id) == .pending { updateSyncItem(item.id, .cancelled) }
                message = "OLED 同步已取消"
            } catch {
                StudioLogger.shared.log("oled.syncFailed", ["error": String(describing: error)])
                for item in next where syncState(item.id) == .pending {
                    updateSyncItem(item.id, .failed(error.localizedDescription))
                }
                showBusy(error.localizedDescription)
            }
            uploadToken = UUID()
            await Task { await self.refreshStatus() }.value
            uploadTask = nil
            if selected == selection, !quitting { startStatusPolling(choice: selected) }
        }
    }

    private func syncState(_ slot: String) -> OledSlotSyncItem.State? {
        syncJob?.items.first { $0.slotID == slot }?.state
    }

    private func updateSyncItem(_ slot: String, _ state: OledSlotSyncItem.State) {
        if let index = syncJob?.items.firstIndex(where: { $0.slotID == slot }) { syncJob?.items[index].state = state }
    }

    func cancelUpload() { uploadTask?.cancel() }

    func refreshPermission() {
        guard !demo else { return }
        let pending = !axTrusted && hasPendingMacRules
        updateTap(prompt: false)
        if pending && axTrusted && tapRunning { reportMacStatus() }
    }

    func setL2Enabled(_ enabled: Bool) {
        var config = remapConfig
        config.l2Enabled = enabled
        if setRemap(config, prompt: enabled) { reportMacStatus() }
    }

    func setFunctionRow(_ enabled: Bool) {
        var config = remapConfig
        config.macFunctionRowEnabled = enabled
        if enabled { config.l2Enabled = true }
        if setRemap(config, prompt: enabled && !remapConfig.l2Enabled) { reportMacStatus() }
    }

    private func reportMacStatus() {
        if !remapConfig.l2Enabled { reportMapping(.savedButDisabled) }
        else if demo { reportMapping(.simulated) }
        else if !axTrusted { reportMapping(.savedAwaitingPermission) }
        else if !tapRunning { reportMapping(.failed("Mac 增强未启动")) }
        else if postingDenied && (remapConfig.macFunctionRowEnabled ||
            remapConfig.customRules.contains { $0.enabled && $0.action.needsPostAccess }) {
            reportMapping(.failed("macOS 拒绝发送替换事件"))
        }
        else { reportMapping(.activeOnMac) }
    }

    func readiness(for rule: HostRemapRule) -> MappingApplyResult {
        if !demo && postingDenied && tapRunning && rule.enabled && rule.action.needsPostAccess {
            return .failed("macOS 拒绝发送替换事件，请检查辅助功能权限")
        }
        return MappingResolver.readiness(for: rule, config: remapConfig, frontmostBundleID: frontmostBundleID,
                                  trusted: axTrusted, running: tapRunning, demo: demo)
    }

    func saveRule(input: KeyCombo, action: MacAction, scope: [String]?) {
        saveRule(HostRemapRule(input: input, action: action, appScope: scope))
    }

    func conflicts(for rule: HostRemapRule) -> [RuleConflict] {
        if let layout = template?.layout { return resolver(layout).conflicts(for: rule) }
        return RuleConflictChecker.check(candidate: rule, existing: remapConfig.customRules,
                                         macFunctionRowEnabled: remapConfig.macFunctionRowEnabled)
    }

    @discardableResult
    func saveRule(_ rule: HostRemapRule) -> MappingApplyResult {
        var config = remapConfig
        config.customRules.removeAll { $0.id == rule.id }
        let replaced = Set(conflicts(for: rule).compactMap {
            if case let .replacesExisting(existing) = $0 { return existing.id }
            return nil
        })
        config.customRules = config.customRules.compactMap { existing in
            guard replaced.contains(existing.id) else { return existing }
            guard let scope = existing.appScope, let newScope = rule.appScope else { return nil }
            var remaining = existing
            remaining.appScope = scope.filter { !newScope.contains($0) }
            return remaining.appScope?.isEmpty == false ? remaining : nil
        }
        config.customRules.append(rule)
        let enable = !config.l2Enabled && rule.enabled
        if enable { config.l2Enabled = true }
        guard setRemap(config, prompt: enable) else { return mappingResult ?? .failed("保存失败") }
        return reportMapping(readiness(for: rule))
    }

    func toggleRule(_ id: UUID) {
        var config = remapConfig
        guard let index = config.customRules.firstIndex(where: { $0.id == id }) else { return }
        config.customRules[index].enabled.toggle()
        if setRemap(config) { reportMapping(readiness(for: config.customRules[index])) }
    }

    func recordCombo(_ receive: @escaping @MainActor (KeyCombo?) -> Void) {
        cancelRecording()
        let token = UUID()
        recordingToken = token
        recording = true
        let handle: @Sendable (RecordingEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, recordingToken == token else { return }
                switch event {
                case let .modifiersChanged(flags): recordingModifiers = flags
                case let .captured(combo): cancelRecording(); receive(combo)
                case .cancelled: cancelRecording(); receive(nil)
                case let .unavailable(reason): cancelRecording(); message = reason; receive(nil)
                }
            }
        }
        if demo {
            var tracking = ModifierTrackingState()
            demoKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
                let flags = event.type == .flagsChanged
                let raw = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
                if flags { _ = tracking.physicalChange(event.keyCode, flags: raw) }
                let modifiers = tracking.effectiveMacModifiers(for: event.keyCode, flags: raw, hardwareFnHeld: false)
                if let value = RecordingEvent.input(keyCode: event.keyCode, modifiers: modifiers,
                                                     flagsChanged: flags, isRepeat: !flags && event.isARepeat) {
                    handle(value)
                }
                return flags ? event : nil
            }
            return
        }
        tap.setRecordingHandler(handle)
        updateTap(prompt: true)
        if !axTrusted { handle(.unavailable("录制需要辅助功能权限")) }
    }

    func cancelRecording() {
        recordingToken = UUID()
        recording = false
        recordingModifiers = []
        if let demoKeyMonitor { NSEvent.removeMonitor(demoKeyMonitor) }
        demoKeyMonitor = nil
        tap.setRecordingHandler(nil)
        if tapRunning && !remapConfig.l2Enabled { updateTap(prompt: false) }
    }

    @discardableResult
    func removeRule(_ id: UUID, undoManager: UndoManager? = nil) -> Bool {
        var config = remapConfig
        guard let index = config.customRules.firstIndex(where: { $0.id == id }) else { return false }
        let rule = config.customRules.remove(at: index)
        guard setRemap(config) else { return false }
        message = undoManager == nil ? "已删除规则" : "已删除规则 · ⌘Z 撤销"
        if let undoManager {
            let inDemo = demo
            undoManager.registerUndo(withTarget: self) { [weak undoManager] studio in
                MainActor.assumeIsolated {
                    guard studio.demo == inDemo else { return }
                    studio.restoreRule(rule, at: index, undoManager: undoManager)
                }
            }
            undoManager.setActionName("删除规则")
        }
        return true
    }

    private func restoreRule(_ rule: HostRemapRule, at index: Int, undoManager: UndoManager?) {
        var config = remapConfig
        guard !config.customRules.contains(where: { $0.id == rule.id }) else { return }
        guard !conflicts(for: rule).contains(where: { if case .replacesExisting = $0 { true } else { false } }) else {
            message = "已有同输入规则，无法恢复"
            return
        }
        config.customRules.insert(rule, at: min(index, config.customRules.count))
        guard setRemap(config) else { return }
        message = "已恢复规则 · ⇧⌘Z 重做删除"
        if let undoManager {
            let inDemo = demo
            undoManager.registerUndo(withTarget: self) { [weak undoManager] studio in
                MainActor.assumeIsolated {
                    guard studio.demo == inDemo else { return }
                    studio.removeRule(rule.id, undoManager: undoManager)
                }
            }
            undoManager.setActionName("删除规则")
        }
    }

    @discardableResult
    private func setRemap(_ config: MacRemapConfig, prompt: Bool = false) -> Bool {
        do {
            if !demo { try remapStore.save(config) }
            remapConfig = config
            updateTap(prompt: prompt)
            return true
        } catch {
            reportMapping(.failed(error.localizedDescription))
            present(error)
            return false
        }
    }

    func handleTap(_ event: TapRuntimeEvent) {
        switch event {
        case .disabled:
            tapRunning = false
            diagnostic?.status = "监听已暂停"
            reportMapping(.failed("Mac 键盘监听已暂停"))
        case .restarted:
            tapRunning = true
            message = "Mac 键盘监听已恢复"
        case .postAccessDenied:
            postingDenied = true
            if case let .perform(action) = diagnostic?.decision, action.needsPostAccess {
                diagnostic?.status = "macOS 拒绝派发"
            }
            reportMapping(.failed("macOS 拒绝发送替换事件，请检查辅助功能权限"))
        case .postAccessRestored:
            postingDenied = false
            message = "Mac 事件发送权限已恢复"
        case let .failed(reason, timestamp):
            if timestamp == nil || diagnostic?.inputTimestamp == timestamp { diagnostic?.status = reason }
            reportMapping(.failed(reason))
        case let .diagnostic(input, decision, rawFlags, timestamp):
            guard testingInput else { return }
            if diagnostic?.input != nil || diagnostic?.matches(input) != true {
                diagnostic = InputDiagnostic(status: "")
            }
            diagnostic?.input = input
            diagnostic?.decision = decision
            diagnostic?.rawFlags = rawFlags
            diagnostic?.inputTimestamp = timestamp
            switch decision {
            case .passThrough: diagnostic?.status = "系统透传"
            case let .perform(action):
                diagnostic?.status = postingDenied && action.needsPostAccess ? "macOS 拒绝派发" : "等待派发"
            }
        case let .submitted(action):
            if diagnostic?.decision == .perform(action) { diagnostic?.status = "已提交派发" }
        }
    }

    private func updateTap(prompt: Bool) {
        axTrusted = demo || trustCheck(prompt)
        if !quitting && !demo && !axTrusted && hasPendingMacRules {
            if permissionPoll == nil {
                permissionPoll = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        guard let self else { return }
                        refreshPermission()
                    }
                }
            }
        } else {
            permissionPoll?.cancel()
            permissionPoll = nil
        }
        if quitting || demo || (!remapConfig.l2Enabled && !recording) || !axTrusted {
            if !axTrusted && recording && !prompt {
                tapRunning = false
                cancelRecording()
            }
            tapSession = UUID()
            postingDenied = false
            tap.setEventCallback(nil)
            tap.stop()
            tapRunning = false
            return
        }
        tap.update(remapConfig)
        tap.setFrontmostBundleID(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if !tapRunning {
            let session = UUID()
            tapSession = session
            tap.setEventCallback { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, tapSession == session, !demo, !quitting else { return }
                    handleTap(event)
                }
            }
            do {
                try tap.start()
                tapRunning = true
            } catch { present(error) }
        }
    }

    var hidutilTarget: HidutilTarget? {
        guard let device, demo || (!device.identity.isBuiltIn && device.identity.link != .receiver &&
                                  device.identity.vid != 0 && device.identity.pid != 0) else { return nil }
        return HidutilTarget(identity: device.identity)
    }

    var hidutilMappings: [HidutilMapping] {
        demo ? storedSystemMappings : verifiedSystemMappings
    }

    var storedSystemMappings: [HidutilMapping] {
        guard let hidutilTarget else { return [] }
        return rules(in: remapConfig, for: hidutilTarget)
    }

    private func rules(in config: MacRemapConfig, for target: HidutilTarget) -> [HidutilMapping] {
        let candidates = config.hidutilRules.filter { $0.target.matchesDevice(target) }
        return (candidates.last { $0.target == target } ?? candidates.last)?.mappings ?? []
    }

    private func replaceRules(_ config: inout MacRemapConfig, target: HidutilTarget, mappings: [HidutilMapping]) {
        config.hidutilRules.removeAll { $0.target.matchesDevice(target) }
        if !mappings.isEmpty { config.hidutilRules.append(.init(target: target, mappings: mappings)) }
    }

    private func applySystem(_ mappings: [HidutilMapping], to target: HidutilTarget,
                             replacing old: [HidutilMapping]) async throws {
        guard !demo else { return }
        do {
            verifiedSystemMappings = try await hidutil.apply(mappings, to: target, replacing: old)
        } catch {
            let actual = try? await hidutil.readback(target)
            if let actual { verifiedSystemMappings = actual }
            let detail = actual == nil ? "回读失败，保留上次确认的状态" : "已重新读取当前系统映射"
            let failure = HidutilError.commandFailed("\(error.localizedDescription) · \(detail)")
            reportMapping(.failed(failure.localizedDescription))
            throw failure
        }
    }

    func setHidutil(source: UInt16, destination: UInt16?) {
        guard let target = hidutilTarget, canWriteHardware else {
            reportMapping(.failed("当前无法应用系统映射"))
            return
        }
        perform {
            var mappings = self.storedSystemMappings.filter { $0.sourceUsage != source }
            if let destination { mappings.append(HidutilMapping(sourceUsage: source, destinationUsage: destination)) }
            try await self.applySystem(mappings, to: target, replacing: self.storedSystemMappings)
            var config = self.remapConfig
            self.replaceRules(&config, target: target, mappings: mappings)
            guard self.setRemap(config) else {
                self.reportMapping(.failed("系统已应用，但本地配置保存失败"))
                return
            }
            if let layout = self.template?.layout, layout.keys.contains(where: { key in
                let result = self.resolver(layout).resolve(key)
                return result.effectiveHIDUsage == source && result.finalAction != nil
            }) {
                self.reportMapping(.shadowed("系统已应用，输出还会被 Mac 增强修改"))
            } else { self.reportMapping(self.demo ? .simulated : .appliedToSystem) }
        }
    }

    var boardEffect: LightingEffect? {
        guard statusError == nil, let lastAppliedEffect, lastAppliedEffect.kind == reportedEffect,
              template?.capabilities.profileCount == 0 || status.activeProfile != nil else { return nil }
        return correctingDirection(lastAppliedEffect)
    }
    var canAdjustBacklight: Bool { !effectReadPending && boardEffect != nil }

    var boardMappings: [FirmwareMapping] { mirror?.mappings(for: activeProfile) ?? [] }
    var boardProfileSettings: [String: UInt8] { mirror?.settings(for: activeProfile) ?? [:] }

    func setBacklight(enabled: Bool, brightness: UInt8? = nil, color: RGB? = nil) {
        guard admit([.idle]) else { return }
        guard canAdjustBacklight, var effect = boardEffect else {
            message = "请先在主窗口应用一次键盘灯效"
            return
        }
        if let color { effect.kind = .static; effect.color = color }
        if !enabled, effect.brightness > 0 { brightnessBeforeOff[activeProfile] = effect.brightness }
        effect.brightness = enabled ? brightness ?? (effect.brightness > 0 ? effect.brightness : restoreBrightness) : 0
        setEffect(effect)
    }

    func changeDeviceSettings(_ action: @escaping @Sendable (any DeviceSettings) async throws -> Void) {
        guard let settings = capability((any DeviceSettings).self) else { return }
        changeRAM { _ in try await action(settings) }
    }

    func changeOledSettings(_ action: @escaping @Sendable (any OledOverlays) async throws -> Void) {
        guard let overlays = capability((any OledOverlays).self) else { return }
        changeRAM { _ in try await action(overlays) }
    }

    func syncClock() {
        perform(allowed: Self.oledControls) {
            await self.syncClock(on: self.device, manual: true)
        }
    }

    private func syncClock(on device: (any KeyboardDevice)?, manual: Bool = false) async {
        guard let clock = device?.capability((any OledOverlays).self) else { return }
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                                            from: .now)
        guard let year = components.year, let month = components.month, let day = components.day,
              let hour = components.hour, let minute = components.minute, let second = components.second else { return }
        do {
            try await clock.setOledClock(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
            if manual { message = "OLED 时间已同步" }
        } catch is CancellationError {
            return
        } catch {
            StudioLogger.shared.log("oled.clockFailed", ["error": String(describing: error)])
            if manual { present(error) }
            else { appendEvent("OLED 自动对时：\(error.localizedDescription)") }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval {
                message = "在「系统设置 → 登录项」中允许开机自启"
            }
        } catch {
            message = "无法设置开机自启：\(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func saveClip(_ clip: KeyframeClip) {
        if let index = clips.firstIndex(where: { $0.id == clip.id }) { clips[index] = clip }
        else { clips.append(clip) }
        scheduleClipSave()
    }

    func deleteClip(_ id: UUID) {
        clips.removeAll { $0.id == id }
        scheduleClipSave()
    }

    private func scheduleClipSave() {
        clipSaveTask?.cancel()
        clipSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
                guard let self else { return }
                try await clipStore.save(clips)
            } catch is CancellationError { return }
            catch { self?.present(error) }
        }
    }

    func previewOledAsset(_ id: String) {
        guard assets.contains(where: { $0.id == id }) else { return }
        selectedOledAssetID = id
        oledPreviewSlot = nil
    }

    func previewOledSlot(_ slot: String) {
        guard let asset = assignedAsset(slot) else { message = "请先为该槽位分配素材"; return }
        oledPreviewSlot = slot
        selectedOledAssetID = asset.id
    }

    func cycleOledSlot() {
        guard let slots = template?.oled?.slots.filter({ assignedAsset($0.id) != nil }), !slots.isEmpty else { return }
        let current = oledPreviewSlot ?? activeOledSlot
        let index = slots.firstIndex { $0.id == current }.map { ($0 + 1) % slots.count } ?? 0
        let slot = slots[index].id
        previewOledSlot(slot)
    }

    func assignAsset(_ id: String, to slot: String) {
        guard !isUploading, let template, template.oled?.slots.contains(where: { $0.id == slot }) == true,
              assets.contains(where: { $0.id == id }) else { return }
        oledAssignments[template.id, default: [:]][slot] = id
        if oledPreviewSlot == slot { selectedOledAssetID = id }
    }

    func unassignOledSlot(_ slot: String) {
        guard !isUploading, let template, oledAssignments[template.id]?[slot] != nil else { return }
        var stop = activeOledSlot == slot
        if case let .dualSlot(active, idle, _, _, _) = oledMode {
            stop = stop || slot == active || slot == idle
        }
        if stop && oledMode != nil {
            guard !busy else { showBusy(); return }
            setInteraction(nil)
        }
        oledAssignments[template.id]?[slot] = nil
        if stop || oledPreviewSlot == slot { oledPreviewSlot = nil }
    }

    var actionableOledSlots: [String] {
        guard let spec = template?.oled else { return [] }
        return spec.slots.map(\.id).filter { id in
            guard assignedAsset(id) != nil else { return false }
            if case .uploading = syncState(id) { return false }
            if isUploading, syncState(id) == .succeeded { return false }
            return !isOledSynced(id)
        }
    }

    func assignedAsset(_ slot: String) -> OledAssetSummary? {
        guard let template, let id = oledAssignments[template.id]?[slot] else { return nil }
        return assets.first { $0.id == id }
    }

    func isOledSynced(_ slot: String) -> Bool {
        guard let asset = assignedAsset(slot), !interruptedSlots.contains(slot),
              recipeSaveTasks[asset.id] == nil else { return false }
        return mirror?.oledReceipts[slot] == asset.receipt
    }

    func editRecipe(_ recipe: OledRecipe, for id: String) {
        guard let index = assets.firstIndex(where: { $0.id == id }), assets[index].recipe != recipe else { return }
        let previous = recipeSaveTasks[id]
        guard assets[index].recipeRevision < .max else { present(OledMediaError.invalidAsset); return }
        assets[index].recipe = recipe
        assets[index].recipeRevision += 1
        let requested = assets[index].recipeRevision
        recipeSaveTasks[id] = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                let saved = try await library.saveRecipe(recipe, for: id)
                if let index = assets.firstIndex(where: { $0.id == id && $0.recipeRevision == requested }) {
                    assets[index] = saved
                    recipeSaveTasks[id] = nil
                }
            } catch {
                if let index = assets.firstIndex(where: { $0.id == id && $0.recipeRevision == requested }) {
                    if let saved = try? await library.summaries().first(where: { $0.id == id }),
                       assets.indices.contains(index), assets[index].id == id, assets[index].recipeRevision == requested {
                        assets[index] = saved
                        recipeSaveTasks[id] = nil
                    }
                }
                present(error)
            }
        }
    }

    func renameAsset(_ id: String, to name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await library.rename(id, to: title)
                if let index = assets.firstIndex(where: { $0.id == id }) { assets[index].name = title }
            } catch { present(error) }
        }
    }

    func deleteAsset(_ id: String) {
        let pending = recipeSaveTasks.removeValue(forKey: id)
        pending?.cancel()
        Task {
            await pending?.value
            do {
                try await library.delete(id: id)
                if selectedOledAssetID == id {
                    selectedOledAssetID = nil
                    oledPreviewSlot = nil
                }
                assets.removeAll { $0.id == id }
                oledAssignments = oledAssignments.mapValues { $0.filter { $0.value != id } }
            } catch { present(error) }
        }
    }

    func exportConfig() -> LocalStudioDocument {
        LocalStudioDocument(clips: clips, remap: remapConfig)
    }

    func importConfig(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let contents = try Data(contentsOf: url)
            let payload = try JSONDecoder().decode(LocalStudioDocument.Payload.self, from: contents)
            guard payload.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            var updated = clips
            for clip in payload.clips {
                if let index = updated.firstIndex(where: { $0.id == clip.id }) { updated[index] = clip }
                else { updated.append(clip) }
            }
            var config = payload.remap
            if let target = hidutilTarget {
                let old = storedSystemMappings
                let next = rules(in: config, for: target)
                replaceRules(&config, target: target, mappings: next)
                if next != old {
                    perform {
                        try await self.applySystem(next, to: target, replacing: old)
                        self.finishImport(config, clips: updated)
                    }
                    return
                }
            }
            finishImport(config, clips: updated)
        } catch { present(error) }
    }

    private func finishImport(_ config: MacRemapConfig, clips updated: [KeyframeClip]) {
        guard setRemap(config) else { return }
        clips = updated
        scheduleClipSave()
        message = "本机配置已导入"
    }

    func verifyPolicy() {
        guard let template else { return }
        do {
            let count = try registry.verifyPolicy(for: template)
            message = count.map { "\($0) 项策略校验通过" } ?? "当前驱动没有自定义 HID 写入"
        } catch { present(error) }
    }

    func recoverLighting() {
        guard let recovery = capability((any DirectLightingRecovery).self) else { return }
        perform(allowed: Self.switchable) {
            try await self.stopInteraction()
            if self.isDirect { try await self.returnLighting() }
            else { try await recovery.recoverDirectLighting() }
            self.playback = .onboard
            await self.refreshStatus()
            self.message = "已核对键盘灯效状态"
        }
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

    private func changeRAM(_ operation: @escaping @MainActor (any KeyboardDevice) async throws -> Void) {
        perform {
            guard let device = self.device else { return }
            try await operation(device)
            await self.refreshStatus()
        }
    }

    private func admit(_ allowed: [HardwareActivity]) -> Bool {
        guard !busy, allowed.contains(hardwareActivity) else { showBusy(); return false }
        return true
    }

    private func showBusy(_ detail: String? = nil) { message = detail ?? hardwareActivity.notice }

    private func perform(allowed: [HardwareActivity] = [.idle],
                         _ operation: @escaping @MainActor () async throws -> Void) {
        guard admit(allowed) else { return }
        operationTask = Task {
            defer { operationTask = nil }
            do { try await operation() }
            catch {
                present(error)
                await refreshMirror()
            }
        }
    }

    private func scheduleEffectRead() {
        effectReadTask?.cancel()
        lightingReadGeneration = UUID()
        effectReadPending = true
        effectReadTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
                while self?.isUploading == true || self?.busy == true {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard let self, !quitting, !sleeping else { return }
                await refreshBasicStatus()
                if !Task.isCancelled { effectReadPending = false }
            } catch { return }
        }
    }

    private func refreshBasicStatus() async {
        guard let device else { return }
        let id = selection
        do {
            let latest = try await device.readBasicStatus()
            guard !Task.isCancelled, id == selection else { return }
            status.effect = latest.effect
            status.activeProfile = latest.activeProfile
            statusError = nil
        } catch {
            guard !Task.isCancelled, id == selection else { return }
            statusError = String(describing: error)
        }
        await refreshMirror()
    }

    private func refreshStatus() async {
        guard let device else { return }
        let id = selection
        let readGeneration = lightingReadGeneration
        do {
            let latest = try await device.readStatus()
            guard !Task.isCancelled, id == selection else { return }
            status = latest
            if readGeneration == lightingReadGeneration { effectReadPending = false }
            statusError = nil
        } catch is CancellationError {
            return
        } catch {
            if id == selection { statusError = String(describing: error) }
        }
        await refreshMirror()
    }

    private func refreshMirror() async {
        guard let device else { return }
        let id = selection
        if demo, let simulator = device as? SimulatedDevice, let serial = device.identity.serial {
            let snapshot = await simulator.snapshot()
            guard id == selection else { return }
            var simulated = DeviceMirror(serial: serial)
            let profile = ProfileMirror(dirtyRAM: snapshot.dirtyRAM, lighting: snapshot.effect,
                                        mappings: snapshot.mappings, settings: snapshot.knobActions.reduce(into: [:]) { settings, pair in
                settings["knobBinding.\(pair.key).low"] = UInt8(truncatingIfNeeded: pair.value)
                settings["knobBinding.\(pair.key).high"] = UInt8(pair.value >> 8)
            })
            if let id = snapshot.status.activeProfile {
                simulated.profiles[id] = profile
                simulated.lastConfirmedProfile = id
            }
            simulated.dirtyRAM = snapshot.dirtyRAM
            simulated.mappings = snapshot.mappings
            simulated.lighting = snapshot.effect
            simulated.settings = snapshot.settings
            simulated.settings["oledBrightness"] = snapshot.oledBrightness
            simulated.settings["oledPower"] = snapshot.oledPower ? 1 : 0
            simulated.interruptedOledSlots = snapshot.interruptedOledSlots
            simulated.oledReceipts = snapshot.oledSlots.compactMapValues(\.receipt)
            simulated.oledFrameCounts = snapshot.oledSlots.mapValues { $0.frames.count }
            mirror = simulated
        } else if let serial = device.identity.serial, device.capability((any FlashCommit).self) != nil {
            let saved = try? await store.load(serial: serial)
            if id == selection { mirror = saved }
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
            tap.setHardwareFnHeld(layer == .fn && !pressed.isEmpty)
            summary = "按键报告 · \(layer == .fn ? "Fn" : "基础层") · \(pressed.count) 键"
        case let .profile(profile, effect):
            cancelEffectPreview()
            draftEffect = nil
            status.activeProfile = profile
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
            if let link { status.linkStatus = link }
            summary = "电池状态更新"
        case let .oledPage(page):
            status.oledPage = page
            summary = "OLED 页面 \(page)"
        default:
            summary = event.description
        }
        appendEvent(summary)
    }

    private func appendEvent(_ summary: String) {
        events.insert(EventRow(message: summary), at: 0)
        if events.count > 80 { events.removeLast(events.count - 80) }
    }

    func present(_ error: any Error) {
        if let device = error as? DeviceError { errorMessage = String(describing: device) }
        else { errorMessage = error.localizedDescription }
        if !(error is HidutilError) {
            StudioLogger.shared.log("studio.error", ["activity": String(describing: hardwareActivity),
                                                    "error": String(describing: error)])
        }
    }

    func prepareToQuit() async {
        quitting = true
        activationTask?.cancel()
        workspaceTask?.cancel()
        permissionPoll?.cancel()
        cancelRecording()
        scanTask?.cancel()
        monitorTask?.cancel()
        monitor = nil
        clipSaveTask?.cancel()
        do { try await clipStore.save(clips) }
        catch { present(error) }
        for task in recipeSaveTasks.values { await task.value }
        tap.stop()
        await stopForLifecycle().value
    }

    private func stopForLifecycle() -> Task<Void, Never> {
        if let liveCleanupTask { return liveCleanupTask }
        cancelEffectPreview()
        uploadTask?.cancel()
        let task = Task {
            defer { liveCleanupTask = nil }
            // A pending start must finish acquiring before its lease can be returned.
            await operationTask?.value
            do { try await stopLiveModes() }
            catch { present(error) }
        }
        liveCleanupTask = task
        return task
    }

    isolated deinit {
        eventTask?.cancel()
        statusTask?.cancel()
        workspaceTask?.cancel()
        sleepTask?.cancel()
        wakeTask?.cancel()
        monitorTask?.cancel()
        scanTask?.cancel()
        clipSaveTask?.cancel()
        for task in recipeSaveTasks.values { task.cancel() }
        if let demoKeyMonitor { NSEvent.removeMonitor(demoKeyMonitor) }
        effectReadTask?.cancel()
        effectPreviewTask?.cancel()
        uploadTask?.cancel()
        tap.stop()
        let lighting = self.lighting
        let interaction = self.interaction
        Task {
            try? await interaction.stop()
            try? await lighting.stopAndRelease()
        }
    }
}
