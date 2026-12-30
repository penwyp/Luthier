import Darwin
import Foundation

struct InstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Called off the main thread, or in the standalone helper before the app starts.
func runUtility(_ path: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw InstallError("\(process.executableURL!.lastPathComponent) 执行失败（\(process.terminationStatus)）")
    }
}

struct StagedInstallation: Sendable {
    static let bundleID = "com.penwyp.luthier"
    let directory: URL
    let app: URL
    let target: URL
    private let replacing: Bool

    static func validate(_ url: URL) throws {
        guard url.pathExtension == "app", (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
              let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == bundleID else {
            throw InstallError("无法确认这是 Luthier，已停止安装：\(url.path)")
        }
    }

    init(source: URL, target: URL, operation: String) throws {
        try Self.validate(source)
        self.target = target
        let files = FileManager.default
        replacing = files.fileExists(atPath: target.path)
        if replacing { try Self.validate(target) }
        directory = target.deletingLastPathComponent().appendingPathComponent(".luthier-\(operation)-\(UUID())")
        app = directory.appendingPathComponent("Luthier.app")
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 448])
        do {
            try runUtility("/usr/bin/ditto", [source.path, app.path])
            try Self.validate(app)
            try runUtility("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            Self.removeQuarantine(app)
        } catch {
            cleanup()
            throw error
        }
    }

    static func removeQuarantine(_ url: URL) {
        try? runUtility("/usr/bin/xattr", ["-dr", "com.apple.quarantine", url.path])
    }

    func install() throws {
        try Self.validate(app)
        if replacing { try Self.validate(target) }
        let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(app.path, target.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func restorePreviousVersion() throws {
        // After a successful swap, the old bundle is at the staging path.
        if replacing { try install() }
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}

enum SelfUpdateApplier {
    private static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Luthier/updater.log")

    static func run(arguments: [String]) -> Int32 {
        do {
            try apply(arguments)
            return 0
        } catch {
            log("安装失败：\(error.localizedDescription)")
            return 1
        }
    }

    static func runRelaunch(arguments: [String]) -> Int32 {
        do {
            guard let path = value("--target", in: arguments), !path.isEmpty,
                  let pid = value("--wait-pid", in: arguments).flatMap(pid_t.init), pid > 0 else {
                throw InstallError("重启参数无效")
            }
            let target = URL(fileURLWithPath: path)
            try StagedInstallation.validate(target)
            try waitForExit(pid, timeout: .seconds(20))
            try runUtility("/usr/bin/open", ["-n", target.path])
            return 0
        } catch {
            log("重启失败：\(error.localizedDescription)")
            return 1
        }
    }

    private static func value(_ name: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    private static func waitForExit(_ pid: pid_t, timeout: Duration, readyFile: URL? = nil) throws {
        log("等待进程 \(pid) 退出")
        let deadline = ContinuousClock.now + timeout
        while !(kill(pid, 0) != 0 && errno == ESRCH) {
            if let readyFile, !FileManager.default.fileExists(atPath: readyFile.path) {
                throw InstallError("更新已取消")
            }
            guard ContinuousClock.now < deadline else { throw InstallError("等待旧版本退出超时") }
            usleep(100_000)
        }
    }

    private static func apply(_ arguments: [String]) throws {
        guard let sourcePath = value("--source", in: arguments), let targetPath = value("--target", in: arguments),
              let pid = value("--wait-pid", in: arguments).flatMap(pid_t.init), pid > 0 else {
            throw InstallError("更新参数不完整")
        }
        let source = URL(fileURLWithPath: sourcePath)
        let target = URL(fileURLWithPath: targetPath)
        guard target.pathExtension == "app", source.standardizedFileURL != target.standardizedFileURL else {
            throw InstallError("更新路径无效")
        }
        log("准备安装到 \(target.path)")
        let staged = try StagedInstallation(source: source, target: target, operation: "update")
        defer { staged.cleanup() }
        let readyFile = value("--ready-file", in: arguments).map { URL(fileURLWithPath: $0) }
        if let readyFile {
            let folder = source.deletingLastPathComponent().standardizedFileURL.path
            guard readyFile.deletingLastPathComponent().standardizedFileURL.path == folder,
                  !FileManager.default.fileExists(atPath: readyFile.path) else { throw InstallError("更新就绪文件路径无效") }
            try Data("READY".utf8).write(to: readyFile, options: .atomic)
        }
        defer {
            if let path = value("--cleanup-dir", in: arguments) { cleanupDownload(URL(fileURLWithPath: path), source: source) }
        }
        try waitForExit(pid, timeout: .seconds(30), readyFile: readyFile)
        var installed = false
        do {
            try staged.install()
            installed = true
            StagedInstallation.removeQuarantine(target)
            log("替换成功，重新打开 Luthier")
            try runUtility("/usr/bin/open", ["-n", target.path])
        } catch {
            log("更新未完成，尝试重新打开应用：\(error.localizedDescription)")
            do {
                if installed { try staged.restorePreviousVersion() }
                try StagedInstallation.validate(target)
                try runUtility("/usr/bin/open", ["-n", target.path])
            } catch {
                log("重新打开应用失败：\(error.localizedDescription)")
                try? runUtility("/usr/bin/open", [logURL.path])
            }
            throw error
        }
    }

    static func cleanupDownload(_ directory: URL, source: URL) {
        // Only remove a private update directory created by this app, never an arbitrary CLI path.
        let cleanup = directory.resolvingSymlinksInPath()
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        if cleanup.deletingLastPathComponent().path == temp.path,
           cleanup.lastPathComponent.hasPrefix("Luthier-update-"),
           source.resolvingSymlinksInPath().deletingLastPathComponent().path == cleanup.path {
            try? FileManager.default.removeItem(at: cleanup)
        }
    }

    private static func log(_ message: String) {
        let folder = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = logURL
        let line = Data("\(Date()) \(message)\n".utf8)
        guard let handle = try? FileHandle(forWritingTo: file) else {
            try? line.write(to: file, options: .withoutOverwriting)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
