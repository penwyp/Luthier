import AppKit
import MacRemap
import Observation

enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case installLocation, accessibility, inputMonitoring, ready
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .installLocation: "安装位置"
        case .accessibility: "辅助功能"
        case .inputMonitoring: "输入监控"
        case .ready: "准备就绪"
        }
    }
}

@MainActor @Observable
final class OnboardingCoordinator {
    private let defaults: UserDefaults
    private let buildInfo: AppBuildInfo
    let bundleURL: URL
    private let trustCheck: (Bool) -> Bool
    private let listenCheck: () -> Bool
    private let liveListenProbe: (@Sendable () async -> Bool)?
    private var probingLiveListen = false
    private let tapHealthCheck: () -> TapHealth
    private let skipKey = "luthier.onboardingSkippedSignature"
    private let progressKey = "luthier.onboardingInProgress"
    var onPermissionChanged: () -> Void = {}
    var isPresented = false
    var currentStep: OnboardingStep = .accessibility
    private(set) var installLocation: AppInstallLocation
    private(set) var relocationSkippedForSession = false
    private(set) var relocating = false
    private(set) var relocationError: String?
    private(set) var accessibilityGranted = false
    private(set) var inputMonitoringGranted = false
    private(set) var inputMonitoringGrantedPendingRestart = false
    private(set) var inputMonitoringDegraded = false
    private(set) var openedInputSettings = false
    private(set) var resettingPermissions = false
    private(set) var needsRelaunchAfterReset = false
    private(set) var statusNote: String?

    init(buildInfo: AppBuildInfo = AppBuildInfo(), defaults: UserDefaults = .standard,
         bundleURL: URL = Bundle.main.bundleURL, trustCheck: @escaping (Bool) -> Bool = accessibilityTrusted,
         listenCheck: @escaping () -> Bool = inputMonitoringTrusted,
         tapHealthCheck: @escaping () -> TapHealth = { inspectProcessEventTapHealth() },
         liveListenProbe: (@Sendable () async -> Bool)? = OnboardingCoordinator.probeLiveInputMonitoring) {
        self.buildInfo = buildInfo
        self.defaults = defaults
        self.bundleURL = bundleURL
        self.trustCheck = trustCheck
        self.listenCheck = listenCheck
        self.liveListenProbe = liveListenProbe
        self.tapHealthCheck = tapHealthCheck
        installLocation = AppRelocator.classify(bundleURL: bundleURL)
    }

    var activeSteps: [OnboardingStep] {
        OnboardingStep.allCases.filter { $0 != .installLocation || installLocation.needsRelocation }
    }
    var inputReady: Bool { inputMonitoringGranted && !inputMonitoringDegraded }
    var inputDetectedBySystem: Bool { inputReady || inputMonitoringGrantedPendingRestart }
    var locationReady: Bool { !installLocation.needsRelocation || relocationSkippedForSession }
    var isFullyReady: Bool { locationReady && accessibilityGranted && inputReady }
    var firstIncomplete: OnboardingStep {
        if !locationReady { return .installLocation }
        if !accessibilityGranted { return .accessibility }
        return inputReady ? .ready : .inputMonitoring
    }

    func isComplete(_ step: OnboardingStep) -> Bool {
        switch step {
        case .installLocation: !installLocation.needsRelocation
        case .accessibility: accessibilityGranted
        case .inputMonitoring: inputReady
        case .ready: isFullyReady
        }
    }

    func evaluateOnLaunch(demo: Bool, isRunningTests: Bool) {
        guard !demo, !isRunningTests else { return }
        refreshPermissions()
        let resume = defaults.bool(forKey: progressKey)
        if resume || (!isFullyReady && defaults.string(forKey: skipKey) != buildInfo.permissionSignature) {
            defaults.removeObject(forKey: progressKey)
            currentStep = firstIncomplete
            isPresented = true
        }
    }

    func presentWizard() {
        refreshPermissions()
        currentStep = firstIncomplete
        isPresented = true
    }

    func refreshPermissions() {
        let wasTrusted = accessibilityGranted
        let wasListening = inputMonitoringGranted
        let wasReady = inputReady
        // TCC can keep reporting the previous grants until this process exits.
        accessibilityGranted = !needsRelaunchAfterReset && trustCheck(false)
        inputMonitoringGranted = !needsRelaunchAfterReset && listenCheck()
        if inputMonitoringGranted { inputMonitoringGrantedPendingRestart = false }
        let health = tapHealthCheck()
        inputMonitoringDegraded = !needsRelaunchAfterReset && health.hasActiveTap && !health.receivesKeyEvents
        if wasTrusted != accessibilityGranted || wasListening != inputMonitoringGranted || wasReady != inputReady {
            onPermissionChanged()
        }
        guard isPresented else { return }
        if (!wasTrusted && accessibilityGranted) || (!wasReady && inputReady) {
            if !AppBuildInfo.isRunningTests { NSApp?.activate(ignoringOtherApps: true) }
        }
        if currentStep.rawValue > firstIncomplete.rawValue { currentStep = firstIncomplete }
    }

    // A fresh process can see a grant that this process still caches as denied.
    private nonisolated static func probeLiveInputMonitoring() async -> Bool {
        guard !AppBuildInfo.isRunningTests else { return false }
        return await Task.detached {
            let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
            guard bundle.pathExtension == "app", let executable = Bundle.main.executableURL,
                  executable.resolvingSymlinksInPath().path.hasPrefix(bundle.path + "/"),
                  FileManager.default.isExecutableFile(atPath: executable.path) else { return false }
            let process = Process()
            let output = Pipe()
            process.executableURL = executable
            process.arguments = ["--check-permissions"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return false }
            let deadline = ContinuousClock.now + .seconds(2)
            while process.isRunning {
                guard ContinuousClock.now < deadline else {
                    process.terminate()
                    return false
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard process.terminationStatus == 0,
                  let data = try? output.fileHandleForReading.readToEnd() else { return false }
            return String(decoding: data, as: UTF8.self).contains("ListenEvent=true")
        }.value
    }

    private var needsLiveListenProbe: Bool {
        isPresented && currentStep == .inputMonitoring && !inputMonitoringGranted
            && !resettingPermissions && !needsRelaunchAfterReset
    }

    func probeLivePermissionsIfNeeded() async {
        guard needsLiveListenProbe, !probingLiveListen, let liveListenProbe else { return }
        probingLiveListen = true
        defer { probingLiveListen = false }
        let granted = await liveListenProbe()
        guard !Task.isCancelled, needsLiveListenProbe, granted != inputMonitoringGrantedPendingRestart else { return }
        inputMonitoringGrantedPendingRestart = granted
        if granted {
            onPermissionChanged()
            if !AppBuildInfo.isRunningTests { NSApp?.activate(ignoringOtherApps: true) }
        }
    }

    func pollWhilePresented() async {
        var probeThisTick = false
        while isPresented && !Task.isCancelled {
            let nextTick = ContinuousClock.now + .milliseconds(500)
            refreshPermissions()
            if probeThisTick { await probeLivePermissionsIfNeeded() }
            probeThisTick.toggle()
            do { try await Task.sleep(until: nextTick, clock: .continuous) } catch { return }
        }
    }

    func skipRelocation() {
        relocationSkippedForSession = true
        currentStep = firstIncomplete
    }

    func relocate() async {
        guard !relocating else { return }
        relocating = true
        relocationError = nil
        defer { relocating = false }
        do {
            _ = try await AppRelocator.installCurrentAppToApplications(sourceURL: bundleURL)
            StudioLifecycle.requestQuit()
        } catch { relocationError = "安装未完成。\(error.localizedDescription) 可在 Finder 中手动拖入「应用程序」。" }
    }

    func requestAccessibility() {
        _ = trustCheck(true)
        openAccessibilitySettings()
    }

    func requestInputMonitoring() {
        // macOS can restart us directly from its permission prompt.
        defaults.set(true, forKey: progressKey)
        openedInputSettings = true
        MacRemap.requestInputMonitoring()
        openInputMonitoringSettings()
    }

    func resetPermissionsAndGuide(reset: @escaping @Sendable (String) throws -> Void = { service in
        try runUtility("/usr/bin/tccutil", ["reset", service, StagedInstallation.bundleID])
    }) async {
        guard !resettingPermissions, !needsRelaunchAfterReset else { return }
        resettingPermissions = true
        inputMonitoringGrantedPendingRestart = false
        defer { resettingPermissions = false }
        let failed = await Task.detached {
            ["Accessibility", "ListenEvent"].filter { service in
                do {
                    try reset(service)
                    return false
                } catch { return true }
            }
        }.value
        needsRelaunchAfterReset = true
        defaults.set(true, forKey: progressKey)
        statusNote = failed.isEmpty ? "旧授权记录已重置。请重启 Luthier 以清除系统缓存并重新开启两项权限。"
            : "部分授权记录重置失败。请重启 Luthier，在系统设置中移除旧记录，再重新开启两项权限。"
        refreshPermissions()
        currentStep = firstIncomplete
    }

    func relaunchToApplyPermissions(relaunch: () -> Void) {
        defaults.set(true, forKey: progressKey)
        relaunch()
    }

    func skipForCurrentVersion() {
        defaults.set(buildInfo.permissionSignature, forKey: skipKey)
        defaults.removeObject(forKey: progressKey)
        isPresented = false
    }

    func completeOnboarding() {
        defaults.removeObject(forKey: skipKey)
        defaults.removeObject(forKey: progressKey)
        statusNote = nil
        isPresented = false
    }
}
