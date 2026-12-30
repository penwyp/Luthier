import AppKit

enum AppInstallLocation: Equatable, Sendable {
    case applications, diskImage, translocated, downloadsOrDesktop, developmentBuild, other

    var needsRelocation: Bool {
        self == .diskImage || self == .translocated || self == .downloadsOrDesktop
    }
}

enum AppRelocator {
    static func classify(bundleURL: URL, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> AppInstallLocation {
        let path = bundleURL.standardizedFileURL.path
        let home = homeDirectory.standardizedFileURL.path
        guard bundleURL.pathExtension == "app" else { return .developmentBuild }
        if path.contains("/AppTranslocation/") { return .translocated }
        if path.hasPrefix("/Volumes/") { return .diskImage }
        if path.contains("/.build/") || path.contains("/dist/") { return .developmentBuild }
        if path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/") { return .applications }
        if path.hasPrefix(home + "/Downloads/") || path.hasPrefix(home + "/Desktop/") { return .downloadsOrDesktop }
        return .other
    }

    static func userApplicationsDirectory() throws -> URL {
        let files = FileManager.default
        let directory = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor
    static func installCurrentAppToApplications(sourceURL: URL = Bundle.main.bundleURL,
                                               applicationsDir: URL? = nil) async throws -> URL {
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let directory = try applicationsDir ?? (FileManager.default.isWritableFile(atPath: system.path)
            ? system : userApplicationsDirectory())
        let target = directory.appendingPathComponent("Luthier.app")
        let staged = try await Task.detached {
            try StagedInstallation(source: sourceURL, target: target, operation: "install")
        }.value
        defer { staged.cleanup() }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: StagedInstallation.bundleID)
            .filter { $0.processIdentifier != getpid() }
        for app in others { app.terminate() }
        let deadline = ContinuousClock.now + .seconds(15)
        while others.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else { throw InstallError("请退出其他 Luthier 实例后重试。") }
            try await Task.sleep(for: .milliseconds(100))
        }
        try staged.install()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        return target
    }
}
