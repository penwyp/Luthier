import Foundation
import MacRemap
import Testing
@testable import LuthierApp

@MainActor
struct OnboardingCoordinatorTests {
    private let suite = "Onboarding.\(UUID())"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private let installed = URL(fileURLWithPath: "/Applications/Luthier.app")

    @Test func locations() {
        let cases: [(String, AppInstallLocation)] = [
            ("/Applications/Luthier.app", .applications), ("/Users/test/Applications/Luthier.app", .applications),
            ("/Volumes/Luthier/Luthier.app", .diskImage),
            ("/private/var/folders/tmp/AppTranslocation/X/d/Luthier.app", .translocated),
            ("/Users/test/Downloads/Luthier.app", .downloadsOrDesktop), ("/Users/test/Desktop/Luthier.app", .downloadsOrDesktop),
            ("/repo/.build/debug/LuthierApp", .developmentBuild), ("/repo/dist/Luthier.app", .developmentBuild),
            ("/Users/test/Documents/Luthier.app", .other)
        ]
        for (path, location) in cases {
            let result = AppRelocator.classify(bundleURL: URL(fileURLWithPath: path), homeDirectory: URL(fileURLWithPath: "/Users/test"))
            #expect(result == location)
            #expect(result.needsRelocation == [.diskImage, .translocated, .downloadsOrDesktop].contains(location))
        }
    }

    @Test func stepsAndLiveTapHealth() {
        defer { defaults.removePersistentDomain(forName: suite) }
        var trusted = false
        var listening = false
        var healthy = false
        var changed = 0
        let wizard = OnboardingCoordinator(defaults: defaults, bundleURL: URL(fileURLWithPath: "/Volumes/Luthier/Luthier.app"),
            trustCheck: { _ in trusted }, listenCheck: { listening }, tapHealthCheck: {
                TapHealth(hasActiveTap: true, receivesKeyEvents: healthy, eventsOfInterest: 0, tapEnabled: true)
            })
        wizard.onPermissionChanged = { changed += 1 }
        wizard.evaluateOnLaunch(demo: true, isRunningTests: false)
        wizard.evaluateOnLaunch(demo: false, isRunningTests: true)
        #expect(!wizard.isPresented)
        wizard.evaluateOnLaunch(demo: false, isRunningTests: false)
        #expect(wizard.isPresented && wizard.currentStep == .installLocation)
        wizard.skipRelocation()
        #expect(wizard.currentStep == .accessibility)
        trusted = true
        wizard.refreshPermissions()
        #expect(wizard.firstIncomplete == .inputMonitoring && changed == 1)
        wizard.currentStep = .inputMonitoring
        listening = true
        wizard.refreshPermissions()
        #expect(wizard.inputMonitoringDegraded && !wizard.inputReady)
        #expect(wizard.firstIncomplete == .inputMonitoring && changed == 2)
        healthy = true
        wizard.refreshPermissions()
        wizard.refreshPermissions()
        #expect(wizard.isFullyReady && wizard.firstIncomplete == .ready && changed == 3)
        trusted = false
        wizard.refreshPermissions()
        #expect(wizard.currentStep == .accessibility && changed == 4)
        listening = false
        wizard.refreshPermissions()
        #expect(!wizard.inputReady && changed == 5)
        wizard.completeOnboarding()
        #expect(!wizard.isPresented)
    }

    @Test func liveGrantRequiresRestartWhileProcessStillReportsDenied() async {
        defer { defaults.removePersistentDomain(forName: suite) }
        var listening = false
        let wizard = OnboardingCoordinator(defaults: defaults, bundleURL: installed, trustCheck: { _ in true },
            listenCheck: { listening }, tapHealthCheck: { .healthy }, liveListenProbe: { true })
        wizard.presentWizard()
        var changes = 0
        wizard.onPermissionChanged = { changes += 1 }
        await wizard.probeLivePermissionsIfNeeded()
        wizard.refreshPermissions()
        await wizard.probeLivePermissionsIfNeeded()
        #expect(wizard.inputMonitoringGrantedPendingRestart && wizard.inputDetectedBySystem)
        #expect(!wizard.inputMonitoringGranted && !wizard.inputReady && !wizard.isFullyReady)
        #expect(wizard.currentStep == .inputMonitoring && wizard.firstIncomplete == .inputMonitoring)
        #expect(changes == 1)

        listening = true
        wizard.refreshPermissions()
        #expect(!wizard.inputMonitoringGrantedPendingRestart && wizard.inputReady && wizard.isFullyReady)
        #expect(changes == 2)
    }

    @Test func resetClearsAndBlocksLiveGrantUntilRelaunch() async {
        defer { defaults.removePersistentDomain(forName: suite) }
        let wizard = OnboardingCoordinator(defaults: defaults, bundleURL: installed, trustCheck: { _ in true },
            listenCheck: { false }, tapHealthCheck: { .healthy }, liveListenProbe: { true })
        wizard.presentWizard()
        await wizard.probeLivePermissionsIfNeeded()
        #expect(wizard.inputMonitoringGrantedPendingRestart)
        await wizard.resetPermissionsAndGuide { _ in }
        #expect(!wizard.inputMonitoringGrantedPendingRestart)
        wizard.currentStep = .inputMonitoring
        await wizard.probeLivePermissionsIfNeeded()
        #expect(wizard.needsRelaunchAfterReset && !wizard.inputDetectedBySystem)
        #expect(wizard.firstIncomplete == .accessibility)
    }

    @Test func relaunchRejectsMissingOrInvalidArguments() {
        let missingApp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).app")
        for arguments in [[], ["--wait-pid", "1"], ["--target", installed.path, "--wait-pid"],
                          ["--target", installed.path, "--wait-pid", "0"],
                          ["--target", installed.path, "--wait-pid", "-1"],
                          ["--target", installed.path, "--wait-pid", "invalid"],
                          ["--target", missingApp.path, "--wait-pid", String(getpid())]] {
            #expect(SelfUpdateApplier.runRelaunch(arguments: ["Luthier", "--relaunch"] + arguments) == 1)
        }
    }

    @Test func resetIgnoresCachedGrantsUntilRelaunch() async {
        defer { defaults.removePersistentDomain(forName: suite) }
        func coordinator() -> OnboardingCoordinator {
            OnboardingCoordinator(defaults: defaults, bundleURL: installed, trustCheck: { _ in true },
                                  listenCheck: { true }, tapHealthCheck: { .healthy })
        }
        let wizard = coordinator()
        wizard.presentWizard()
        #expect(wizard.isFullyReady)
        await wizard.resetPermissionsAndGuide { _ in }
        wizard.refreshPermissions()
        #expect(wizard.needsRelaunchAfterReset && !wizard.isFullyReady)
        #expect(!wizard.isComplete(.accessibility) && !wizard.isComplete(.inputMonitoring))
        #expect(wizard.firstIncomplete == .accessibility)
        #expect(wizard.statusNote?.contains("重启 Luthier") == true)
        #expect(defaults.bool(forKey: "luthier.onboardingInProgress"))
        let resumed = coordinator()
        resumed.evaluateOnLaunch(demo: false, isRunningTests: false)
        #expect(!resumed.needsRelaunchAfterReset && resumed.isFullyReady)
        #expect(resumed.isPresented && resumed.currentStep == .ready)
    }

    @Test func skipSignatureAndRelaunch() {
        defer { defaults.removePersistentDomain(forName: suite) }
        func launch(_ sha: String, granted: Bool = false) -> OnboardingCoordinator {
            let version = AppBuildInfo(infoDictionary: ["CFBundleVersion": "1", "LuthierGitSHA": sha])
            let wizard = OnboardingCoordinator(buildInfo: version, defaults: defaults, bundleURL: installed,
                trustCheck: { _ in granted }, listenCheck: { granted }, tapHealthCheck: { .healthy })
            wizard.evaluateOnLaunch(demo: false, isRunningTests: false)
            return wizard
        }
        let first = launch("a")
        #expect(first.activeSteps == [.accessibility, .inputMonitoring, .ready])
        #expect(first.isPresented)
        first.skipForCurrentVersion()
        #expect(!launch("a").isPresented)
        let upgraded = launch("b")
        #expect(upgraded.isPresented)
        var restarted = false
        upgraded.relaunchToApplyPermissions {
            #expect(defaults.bool(forKey: "luthier.onboardingInProgress"))
            restarted = true
        }
        let resumed = launch("b", granted: true)
        #expect(restarted && resumed.isPresented && resumed.currentStep == .ready)
        resumed.completeOnboarding()
        #expect(!launch("b", granted: true).isPresented)
    }
}
