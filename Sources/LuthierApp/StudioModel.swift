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

enum HardwareActivity: Equatable {
    case idle, directLighting, oledInteraction, oledSpectrum, oledSyncing, restoringLighting

    var notice: String {
        switch self {
        case .idle: "正在处理键盘操作"
        case .directLighting: "Mac 动画正在播放"
        case .oledInteraction: "OLED 双槽播放正在运行"
        case .oledSpectrum: "OLED 实时频谱正在运行"
        case .oledSyncing: "OLED 正在同步中"
        case .restoringLighting: "正在恢复键盘灯效…"
        }
    }
}

@MainActor @Observable
final class StudioModel {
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

    let store: StateStore
    private let workspaceNotifications: NotificationCenter
    let defaults: UserDefaults
    let updater: AppUpdater
    let onboarding: OnboardingCoordinator
    var showingUpdateSheet = false
    var dockVisibility: DockVisibility {
        didSet { defaults.set(dockVisibility.rawValue, forKey: "luthier.dockVisibility") }
    }
    let demoKeymapDirectory: URL?
    let registry: DriverRegistry
    let library: OledAssetRepository
    let renderer: OledRenderCoordinator
    let posters: PosterCache
    let clipStore: KeyframeClipStore
    let lighting = LightingScheduler()
    let interaction = DualSlotInteractionEngine()
    let remapStore: MacRemapStore
    let tap = CGEventTapEngine()
    let hidutil = HidutilRemapper()

    private var startupTask: Task<Void, Never>?
    var eventTask: Task<Void, Never>?
    var statusTask: Task<Void, Never>?
    var permissionPoll: Task<Void, Never>?
    private var activationTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    var operationTask: Task<Void, Never>?
    private var liveCleanupTask: Task<Void, Never>?
    var lightingReadGeneration = UUID()
    var effectReadPending = false
    var effectReadTask: Task<Void, Never>?
    var playback: LightingPlayback = .onboard {
        didSet {
            if case let .failed(reason) = playback {
                StudioLogger.shared.log("lighting.failed", ["error": reason])
            }
        }
    }
    var brightnessBeforeOff: [UInt8?: UInt8] = [:]
    var lightingDraft: LightingDraft?
    private static let effectPresetsKey = "luthier.effectPresets.v1"
    var effectPresets: [String: DynamicEffectValue] {
        didSet {
            if let data = try? JSONEncoder().encode(effectPresets) {
                defaults.set(data, forKey: Self.effectPresetsKey)
            }
        }
    }
    var effectReadback: DynamicEffectValue?
    var pendingLiveEffect: DynamicEffectValue?
    var liveEffectTask: Task<Void, Never>?
    var saveAfterLiveEffect = false
    var effectPreviewTask: Task<Void, Never>?
    var uploadTask: Task<Void, Never>?
    var pendingEffect: LightingEffect?
    var starting = false
    var recovering = false
    var sleeping = false
    var quitting = false
    var simulatedKnobs: [String: SimulatedKnob] = [:]
    var settings = SettingsState()
    var storageKey: DeviceStorageKey?
    var demoLibrary = DevicePickerFilter(templates: [])
    var demoChoices: [DeviceChoice] = []
    var monitor: HIDDeviceMonitor?
    var monitorTask: Task<Void, Never>?
    var scanTask: Task<Void, Never>?
    var scanPending = false
    static let preferredDeviceKey = "luthier.preferredDevice.v1"
    var preferredDevice: DeviceKey? {
        didSet {
            guard preferredDevice != oldValue else { return }
            defaults.set(preferredDevice.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.preferredDeviceKey)
        }
    }
    typealias HardwareDiscovery = @Sendable (DeviceLink?) async throws -> DriverRegistry.Discovery
    let discoverHardware: HardwareDiscovery
    var clipSaveTask: Task<Void, Never>?
    var pixelLoadTask: Task<Void, Never>?
    var pixelEditor: PixelEditor?
    var pixelTool = PixelTool.brush
    var pixelColor = RGB(0, 229, 255)
    var pixelSaveTasks: [String: Task<Void, Never>] = [:]
    var unsavedPixels: [String: PixelEditor] = [:]
    var recipeSaveTasks: [String: Task<Void, Never>] = [:]
    var recipeSaveTokens: [String: UUID] = [:]
    var recordingToken = UUID()
    var localKeyMonitor: Any?
    var hardwareRemap = MacRemapConfig()
    var demoRemap = MacRemapConfig()
    var verifiedSystemMappings: [HidutilMapping] = []
    let trustCheck: (Bool) -> Bool
    let listenCheck: () -> Bool
    let tapHealthCheck: () -> TapHealth
    var recordingModifiers = MacModifiers()
    var mappingResult: MappingApplyResult?
    var shouldSwallowPreviewKeys = false
    var isFrameEditorActive = false
    var isKeymapWorkspaceActive = false
    var isAppActive = true
    var isWindowVisible = true
    var shouldAnimateUI: Bool { isAppActive && isWindowVisible }
    var testingInput = false {
        didSet {
            tap.setDiagnosticsEnabled(testingInput && !demo)
            if testingInput != oldValue {
                StudioLogger.shared.log("input.testing", ["enabled": String(testingInput), "demo": String(demo)])
            }
            diagnostic = nil
        }
    }
    var diagnostic: InputDiagnostic?

    var tapSession = UUID()
    var postingDenied = false
    var lightingToken = UUID()
    var interactionToken = UUID()
    var dualSlotRecoveryPending = false
    var receiverRetryTask: Task<Void, Never>?
    var receiverStatusFailed = false
    var uploadToken = UUID()

    var showingIconPicker = false
    private(set) var appIcon: AppIcon

    func selectAppIcon(_ icon: AppIcon) {
        guard let image = icon.image else {
            present(CocoaError(.fileReadCorruptFile))
            return
        }
        NSApp.applicationIconImage = image
        appIcon = icon
        defaults.set(icon.id, forKey: AppIcon.preference)
    }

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
    var directState: LightingScheduler.Status = .stopped {
        didSet {
            if oldValue == .running && directState != .running { stopLightingRotation() }
            if directState == .restoring {
                if oldValue != .restoring { restorationStartedAt = .now }
            } else {
                restorationStartedAt = nil
            }
        }
    }
    private(set) var restorationStartedAt: Date?
    var directBrightness = 1.0
    var lightingRotationDrafts: [String: MacLightingRotationSettings] {
        didSet { defaults.set(try? JSONEncoder().encode(lightingRotationDrafts), forKey: "luthier.lightingRotationDrafts") }
    }
    var lightingRotationSettings: MacLightingRotationSettings?
    var lightingRotationTask: Task<Void, Never>?
    var nextLightingRotationDate: Date?
    var lightingRotating: Bool { lightingRotationSettings != nil }
    var lightingRotationSpeed = 1.0
    var lightingRotationBrightness = 0.8
    var oledMode: DualSlotInteractionEngine.Mode?
    var uploadProgress: OledUploadProgress?
    var isUploading: Bool { uploadTask != nil }
    var isDirect: Bool { directState != .stopped }
    var hardwareActivity: HardwareActivity {
        if isUploading { return .oledSyncing }
        if directState == .restoring { return .restoringLighting }
        if isDirect { return .directLighting }
        switch oledMode {
        case .dualSlot, .rotation: return .oledInteraction
        case .spectrum: return .oledSpectrum
        case nil: return .idle
        }
    }
    var canWriteHardware: Bool { device != nil && !busy && !isUploading }
    var isBoardDirty: Bool { liveEffectTask != nil || mirror?.dirtyRAM(for: activeProfile) == true }
    var isDirty: Bool { isBoardDirty }
    var activeProfile: UInt8? { status.activeProfile ?? mirror?.lastConfirmedProfile }
    var interruptedSlots: Set<String> { mirror?.interruptedOledSlots ?? [] }
    var canSaveKeyboard: Bool {
        isBoardDirty && interruptedSlots.isEmpty && capability((any FlashCommit).self) != nil
    }
    var saveTitle: String {
        if !interruptedSlots.isEmpty { return isUploading ? "查看同步进度" : "恢复槽位 " + interruptedSlots.sorted().joined(separator: "、") }
        if isBoardDirty { return "保存到键盘" }
        return "无待保存更改"
    }
    var pendingProfile: UInt8?
    var pressedKeys: Set<String> = []
    var pressedLayer: KeyLayer = .base
    var syncJob: OledSyncJob?
    // A retry preserves older slot receipts, but the progress strip only describes this transfer.
    var currentOledSyncSlotIDs = [String]()
    var clips: [KeyframeClip] = []
    var oledAssignments: [String: [String: String]] {
        didSet { defaults.set(oledAssignments, forKey: "luthier.oledAssignments") }
    }
    var oledAssetPairs: [OledAssetPair] {
        didSet {
            if let data = try? JSONEncoder().encode(oledAssetPairs) {
                defaults.set(data, forKey: "luthier.oledAssetMatrix")
            }
            if pairRotationLocked, let key = displayPreferenceKey {
                let ids = oledPairQueues[key] ?? []
                let previous = OledPairQueue.resolve(ids, in: oldValue)
                if previous != OledPairQueue.resolve(ids, in: oledAssetPairs) {
                    stopMatrixRotation()
                    message = "轮换名单中的配对已变更，定时已停止。"
                }
            }
            let known = Set(oledAssetPairs.map(\.id))
            let pruned: [String: [UUID]] = oledPairQueues.compactMapValues { ids in
                let valid = OledPairQueue.validIDs(ids, known: known)
                return valid.isEmpty ? nil : valid
            }
            if pruned != oledPairQueues { oledPairQueues = pruned }
        }
    }
    /// Intentionally separate from definitions: pre-existing pairs do not opt in to rotation.
    var oledPairQueues: [String: [UUID]] {
        didSet { defaults.set(try? JSONEncoder().encode(oledPairQueues), forKey: "luthier.oledPairQueues") }
    }
    var matrixRotationDrafts: [String: OledMatrixRotationSettings] {
        didSet { defaults.set(try? JSONEncoder().encode(matrixRotationDrafts), forKey: "luthier.oledRotationDrafts") }
    }
    var matrixLastRow: [OledMatrixScope: UUID] = [:]
    var matrixRotationSettings: OledMatrixRotationSettings?
    var nextMatrixRotationDate: Date?
    var matrixRotating: Bool { matrixRotationSettings != nil }
    var matrixRotationTask: Task<Void, Never>?
    var oledPlaylists: [String: OledPlaylist] {
        didSet { defaults.set(try? JSONEncoder().encode(oledPlaylists), forKey: "luthier.oledPlaylists") }
    }
    var dualSlotPreferences: [String: Bool] {
        didSet { defaults.set(dualSlotPreferences, forKey: "luthier.dualSlotEnabled") }
    }
    var rotationPreferences: [String: SlotRotationSettings] {
        didSet { defaults.set(try? JSONEncoder().encode(rotationPreferences), forKey: "luthier.slotRotation") }
    }
    var dualSlotTrigger: DualSlotInteractionEngine.Trigger {
        didSet { defaults.set(dualSlotTrigger.rawValue, forKey: "luthier.dualSlotTrigger") }
    }
    private var storedDualSlotDuration: Double
    var dualSlotDurationSeconds: Double {
        get { storedDualSlotDuration }
        set {
            storedDualSlotDuration = Self.boundedDualSlotDuration(newValue)
            defaults.set(storedDualSlotDuration, forKey: "luthier.dualSlotDurationSeconds")
        }
    }
    var dualSlotSwapped: Bool {
        didSet {
            guard oldValue != dualSlotSwapped else { return }
            stopMatrixRotation()
            matrixLastRow.removeAll()
            defaults.set(dualSlotSwapped, forKey: "luthier.dualSlotSwapped")
        }
    }
    var dualSlotPlaybackMode: DualSlotPlaybackMode {
        didSet { defaults.set(dualSlotPlaybackMode.rawValue, forKey: "luthier.dualSlotPlaybackMode") }
    }
    var dualSlotFinishCycle: Bool {
        didSet { defaults.set(dualSlotFinishCycle, forKey: "luthier.dualSlotFinishCycle") }
    }
    var dualSlotOneShotRetrigger: OneShotRetriggerPolicy {
        didSet { defaults.set(dualSlotOneShotRetrigger.rawValue, forKey: "luthier.dualSlotOneShotRetrigger") }
    }
    var localSlotCalibrations: [String: [String: DisplaySlotCalibration]] {
        didSet {
            if let data = try? JSONEncoder().encode(localSlotCalibrations) {
                defaults.set(data, forKey: "luthier.localSlotCalibrations")
            }
        }
    }

    private static func boundedDualSlotDuration(_ value: Double) -> Double {
        let range = OledSpec.dualSlotDurationRange
        return value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : 5
    }

    var openOledWorkspace = false
    var openOledAssetManager = false
    var lastOledBoardDefault: (device: UUID, profile: UInt8, slot: String, name: String)?
    var showOledProEditor = false
    var oledEditorTab: OledEditorTab = .framing
    let oledPreview = OledPreviewPlayer()
    var selectedOledAssetID: String?
    var oledPreviewSlot: String?
    var oledSpectrumLevels: [UInt8] = []
    var lightPrimary = RGB(255, 46, 147)
    var lightSecondary = RGB(0, 229, 255)
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    enum RecordingTarget { case input, output }
    var recordingTarget: RecordingTarget?
    var recording: Bool { recordingTarget != nil }
    var reconnecting = false
    var localFileAction: LocalFileAction?
    var importMediaTask: Task<Void, Never>?
    var deletingAssetsTask: Task<Void, Never>?
    var importProgress: String?
    let folderImport = OledImportPrompt<OledFolderImport, [URL]>()
    let videoImport = OledImportPrompt<OledVideoImportBatch, (OledImportFPSChoice, DisplaySlotCalibration?)>()

    enum LocalFileAction { case importConfig, exportConfig }

    var assets: [OledAssetSummary] = []
    var axTrusted = false
    var inputMonitoringGranted = false
    var tapKeyEventsDegraded = false
    var tapRunning = false
    private var relaunching = false
    private(set) var frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

    init(workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
         defaults: UserDefaults = .standard, clipStore: KeyframeClipStore = KeyframeClipStore(),
         remapStore: MacRemapStore = MacRemapStore(), library: OledAssetRepository = .init(),
         demoKeymapDirectory: URL? = nil, trustCheck: @escaping (Bool) -> Bool = accessibilityTrusted,
         listenCheck: @escaping () -> Bool = inputMonitoringTrusted,
         tapHealthCheck: @escaping () -> TapHealth = { inspectProcessEventTapHealth() },
         updater: AppUpdater? = nil, discoverHardware: HardwareDiscovery? = nil) {
        let updates = updater ?? AppUpdater(defaults: defaults)
        self.updater = updates
        onboarding = OnboardingCoordinator(buildInfo: updates.buildInfo, defaults: defaults, trustCheck: trustCheck,
                                           listenCheck: listenCheck, tapHealthCheck: tapHealthCheck)
        self.demoKeymapDirectory = demoKeymapDirectory
        self.trustCheck = trustCheck
        self.listenCheck = listenCheck
        self.tapHealthCheck = tapHealthCheck
        self.library = library
        renderer = OledRenderCoordinator(repository: library)
        posters = PosterCache(repository: library)
        let store = StateStore()
        self.store = store
        self.workspaceNotifications = workspaceNotifications
        self.defaults = defaults
        dockVisibility = DockVisibility(rawValue: defaults.string(forKey: "luthier.dockVisibility") ?? "") ?? .window
        oledAssetPairs = defaults.data(forKey: "luthier.oledAssetMatrix").flatMap {
            try? JSONDecoder().decode([OledAssetPair].self, from: $0)
        } ?? []
        oledPairQueues = defaults.data(forKey: "luthier.oledPairQueues").flatMap {
            try? JSONDecoder().decode([String: [UUID]].self, from: $0)
        } ?? [:]
        lightingRotationDrafts = defaults.data(forKey: "luthier.lightingRotationDrafts").flatMap {
            try? JSONDecoder().decode([String: MacLightingRotationSettings].self, from: $0)
        } ?? [:]
        matrixRotationDrafts = defaults.data(forKey: "luthier.oledRotationDrafts").flatMap {
            try? JSONDecoder().decode([String: OledMatrixRotationSettings].self, from: $0)
        } ?? [:]
        oledPlaylists = defaults.data(forKey: "luthier.oledPlaylists").flatMap {
            try? JSONDecoder().decode([String: OledPlaylist].self, from: $0)
        } ?? [:]
        rotationPreferences = defaults.data(forKey: "luthier.slotRotation").flatMap {
            try? JSONDecoder().decode([String: SlotRotationSettings].self, from: $0)
        } ?? [:]
        effectPresets = defaults.data(forKey: Self.effectPresetsKey).flatMap {
            try? JSONDecoder().decode([String: DynamicEffectValue].self, from: $0)
        } ?? [:]
        self.clipStore = clipStore
        self.remapStore = remapStore
        appIcon = AppIcon.saved(in: defaults)
        theme = AppTheme(rawValue: defaults.string(forKey: "luthier.appearance") ?? "") ?? .obsidianPro
        oledAssignments = defaults.dictionary(forKey: "luthier.oledAssignments") as? [String: [String: String]] ?? [:]
        dualSlotPreferences = defaults.dictionary(forKey: "luthier.dualSlotEnabled") as? [String: Bool] ?? [:]
        dualSlotTrigger = DualSlotInteractionEngine.Trigger(rawValue: defaults.string(forKey: "luthier.dualSlotTrigger") ?? "") ?? .typing
        storedDualSlotDuration = Self.boundedDualSlotDuration(defaults.object(forKey: "luthier.dualSlotDurationSeconds") as? Double ?? 5)
        dualSlotSwapped = defaults.bool(forKey: "luthier.dualSlotSwapped")
        dualSlotPlaybackMode = DualSlotPlaybackMode(rawValue: defaults.string(forKey: "luthier.dualSlotPlaybackMode") ?? "") ?? .continuous
        dualSlotFinishCycle = defaults.object(forKey: "luthier.dualSlotFinishCycle") as? Bool ?? true
        dualSlotOneShotRetrigger = OneShotRetriggerPolicy(rawValue: defaults.string(forKey: "luthier.dualSlotOneShotRetrigger") ?? "") ?? .ignore
        localSlotCalibrations = defaults.data(forKey: "luthier.localSlotCalibrations").flatMap {
            try? JSONDecoder().decode([String: [String: DisplaySlotCalibration]].self, from: $0)
        } ?? [:]
        preferredDevice = defaults.data(forKey: Self.preferredDeviceKey).flatMap {
            try? JSONDecoder().decode(DeviceKey.self, from: $0)
        }
        registry = DriverRegistry(store: store)
        self.discoverHardware = discoverHardware ?? { [registry] link in
            try await registry.discover(link: link, includeGeneric: link == nil)
        }
        onboarding.onPermissionChanged = { [weak self] in self?.refreshPermission(manual: false) }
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
                refreshPermission(manual: false)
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
                refreshPermission(manual: false)
            }
        }
        sleepTask = Task { [weak self] in
            for await _ in willSleep {
                guard let self else { return }
                sleeping = true
                tap.setHardwareFnHeld(false)
                _ = stopForLifecycle()
            }
        }
        wakeTask = Task { [weak self] in
            for await _ in didWake {
                guard let self else { return }
                sleeping = false
                await liveCleanupTask?.value
                if demo {
                    await syncClock(on: device)
                    await restoreDualSlotIfReady()
                }
                else { requestRescan() }
            }
        }
        await loadDevices(demo: demo)
    }

    func capability<C>(_ type: C.Type) -> C? { device?.capability(type) }

    func stopLiveModesForBoardWrite() async throws {
        if isDirect { try await returnLighting() }
        if oledMode != nil { try await stopInteraction() }
    }

    func stopLiveModes() async throws {
        cancelEffectPreview()
        cancelLiveEffect()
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
                    perform(allowed: Self.switchable) {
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

    func changeRAM(_ operation: @escaping @MainActor (any KeyboardDevice) async throws -> Void) {
        perform(allowed: Self.switchable) {
            guard let device = self.device else { return }
            try await self.stopLiveModesForBoardWrite()
            try await operation(device)
            await self.refreshStatus()
        }
    }

    func admit(_ allowed: [HardwareActivity]) -> Bool {
        guard !busy, allowed.contains(hardwareActivity) else { showBusy(); return false }
        return true
    }

    func showBusy(_ detail: String? = nil) { message = detail ?? hardwareActivity.notice }

    func perform(allowed: [HardwareActivity] = [.idle],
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

    func present(_ error: any Error) {
        if let device = error as? DeviceError { errorMessage = String(describing: device) }
        else { errorMessage = error.localizedDescription }
        if !(error is HidutilError) {
            StudioLogger.shared.log("studio.error", ["activity": String(describing: hardwareActivity),
                                                    "error": String(describing: error)])
        }
    }

    func relaunchApp() {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else {
            message = "请手动重启 Luthier"
            return
        }
        guard !quitting, !relaunching else { return }
        relaunching = true
        let helper = Process()
        helper.executableURL = url.appendingPathComponent("Contents/MacOS/Luthier")
        helper.arguments = ["--relaunch", "--wait-pid", String(getpid()), "--target", url.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            StudioLifecycle.requestQuit()
        } catch {
            relaunching = false
            present(error)
        }
    }

    func prepareToQuit() async {
        quitting = true
        activationTask?.cancel()
        workspaceTask?.cancel()
        permissionPoll?.cancel()
        permissionPoll = nil
        cancelRecording()
        receiverRetryTask?.cancel()
        scanTask?.cancel()
        monitorTask?.cancel()
        monitor = nil
        clipSaveTask?.cancel()
        do { try await clipStore.save(clips) }
        catch { present(error) }
        await deletingAssetsTask?.value
        for task in recipeSaveTasks.values { await task.value }
        for task in pixelSaveTasks.values { await task.value }
        tap.stop()
        await stopForLifecycle().value
    }

    private func stopForLifecycle() -> Task<Void, Never> {
        stopMatrixRotation()
        stopLightingRotation()
        if let liveCleanupTask { return liveCleanupTask }
        cancelEffectPreview()
        cancelLiveEffect()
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
        lightingRotationTask?.cancel()
        eventTask?.cancel()
        statusTask?.cancel()
        permissionPoll?.cancel()
        activationTask?.cancel()
        workspaceTask?.cancel()
        sleepTask?.cancel()
        wakeTask?.cancel()
        monitorTask?.cancel()
        receiverRetryTask?.cancel()
        scanTask?.cancel()
        clipSaveTask?.cancel()
        pixelLoadTask?.cancel()
        for task in recipeSaveTasks.values { task.cancel() }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        effectReadTask?.cancel()
        liveEffectTask?.cancel()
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
