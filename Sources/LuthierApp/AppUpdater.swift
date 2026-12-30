import CryptoKit
import Foundation
import Observation

struct GitHubReleaseAsset: Codable, Sendable, Equatable {
    let name: String
    let browserDownloadURL: URL
    let size: Int64
    enum CodingKeys: String, CodingKey {
        case name, size
        case browserDownloadURL = "browser_download_url"
    }
}

struct GitHubRelease: Codable, Sendable, Equatable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let prerelease: Bool
    let draft: Bool
    let publishedAt: Date?
    let assets: [GitHubReleaseAsset]
    enum CodingKeys: String, CodingKey {
        case name, body, prerelease, draft, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case publishedAt = "published_at"
    }
}

struct AvailableUpdate: Sendable, Equatable {
    let tagName: String
    let title: String
    let releaseNotes: String
    let htmlURL: URL
    let zipAsset: GitHubReleaseAsset
    let checksumAsset: GitHubReleaseAsset
    let isPrerelease: Bool
    let publishedAt: Date?

    init?(_ release: GitHubRelease) {
        guard !release.draft, isTrustedGitHubURL(release.htmlURL),
              let zip = release.assets.first(where: {
                  $0.name.hasPrefix("Luthier-") && $0.name.hasSuffix("-macos-arm64.zip") && !$0.name.contains("/")
              }), let sums = release.assets.first(where: { $0.name == "SHA256SUMS.txt" }) else { return nil }
        tagName = release.tagName
        title = release.name ?? release.tagName
        releaseNotes = release.body ?? ""
        htmlURL = release.htmlURL
        zipAsset = zip
        checksumAsset = sums
        isPrerelease = release.prerelease
        publishedAt = release.publishedAt
    }
}

enum UpdateState: Equatable, Sendable {
    case idle, checking, upToDate(checkedAt: Date), available(AvailableUpdate)
    case downloading(AvailableUpdate, progress: Double), verifying(AvailableUpdate), installing(AvailableUpdate)
    case failed(String)
}

func isTrustedGitHubURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
          url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
    return host == "github.com" || host == "api.github.com" || host.hasSuffix(".githubusercontent.com")
}

func parseSHA256Sums(_ text: String) -> [String: String] {
    var sums: [String: String] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
        guard let match = line.wholeMatch(of: /([a-fA-F0-9]{64})[ \t]+\*?(?:\.\/)?(.+)/) else { continue }
        let name = String(match.2)
        guard sums[name] == nil else { return [:] }
        sums[name] = match.1.lowercased()
    }
    return sums
}

func sha256Hex(of fileURL: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hash = SHA256()
    while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
        try Task.checkCancellation()
        hash.update(data: data)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

private final class GitHubTransfer: NSObject, URLSessionDownloadDelegate {
    let progress: @Sendable (Double) -> Void
    init(progress: @escaping @Sendable (Double) -> Void = { _ in }) { self.progress = progress }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, isTrustedGitHubURL(url) else { return nil }
        return request
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    static func checkRateLimit(_ status: Int, remaining: String? = nil) throws {
        if status == 403 || status == 429 || remaining == "0" {
            throw InstallError("GitHub API 请求过于频繁，请稍后再试。")
        }
    }

    static func load(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("Luthier", forHTTPHeaderField: "User-Agent")
        }
        let (data, response) = try await URLSession.shared.data(for: request, delegate: GitHubTransfer())
        guard let finalURL = response.url, isTrustedGitHubURL(finalURL) else { throw InstallError("更新来源不受信任") }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        try checkRateLimit(status, remaining: http?.value(forHTTPHeaderField: "X-RateLimit-Remaining"))
        return (data, status)
    }

    static func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (file, response) = try await URLSession.shared.download(from: url, delegate: GitHubTransfer(progress: progress))
        defer { try? FileManager.default.removeItem(at: file) }
        if let http = response as? HTTPURLResponse {
            try checkRateLimit(http.statusCode, remaining: http.value(forHTTPHeaderField: "X-RateLimit-Remaining"))
        }
        guard let finalURL = response.url, isTrustedGitHubURL(finalURL),
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError("更新包下载失败") }
        try FileManager.default.moveItem(at: file, to: destination)
    }
}

@MainActor @Observable
final class AppUpdater {
    typealias DataLoader = @MainActor (URL) async throws -> (Data, Int)
    typealias FileDownloader = @MainActor (URL, URL, @escaping @Sendable (Double) -> Void) async throws -> Void

    let buildInfo: AppBuildInfo
    private let defaults: UserDefaults
    private let dataLoader: DataLoader
    private let fileDownloader: FileDownloader
    private let now: () -> Date
    private var download: Task<Void, Never>?
    private(set) var state: UpdateState = .idle
    private(set) var availableUpdate: AvailableUpdate? {
        didSet { if availableUpdate != oldValue { discardStagedApp() } }
    }
    private(set) var stagedAppURL: URL?
    private(set) var lastCheckedAt: Date?
    private(set) var skippedTag: String?
    var autoCheckEnabled: Bool { didSet { defaults.set(autoCheckEnabled, forKey: "luthier.autoCheckUpdates") } }
    var includePrereleases: Bool {
        didSet {
            defaults.set(includePrereleases, forKey: "luthier.includePrereleases")
            if !isBusy && !includePrereleases, let update = availableUpdate,
               update.isPrerelease || ReleaseVersion(update.tagName) == nil {
                availableUpdate = nil
                state = .idle
            }
        }
    }
    var isBusy: Bool {
        if case .installing = state { return true }
        return state == .checking || download != nil
    }

    init(buildInfo: AppBuildInfo = AppBuildInfo(), defaults: UserDefaults = .standard,
         dataLoader: @escaping DataLoader = GitHubTransfer.load,
         fileDownloader: @escaping FileDownloader = GitHubTransfer.download, now: @escaping () -> Date = Date.init) {
        self.buildInfo = buildInfo
        self.defaults = defaults
        self.dataLoader = dataLoader
        self.fileDownloader = fileDownloader
        self.now = now
        autoCheckEnabled = defaults.object(forKey: "luthier.autoCheckUpdates") as? Bool ?? true
        includePrereleases = defaults.bool(forKey: "luthier.includePrereleases")
        lastCheckedAt = defaults.object(forKey: "luthier.lastUpdateCheckDate") as? Date
        skippedTag = defaults.string(forKey: "luthier.skippedUpdateTag")
    }

    func checkIfDue(demo: Bool = CommandLine.arguments.contains("--demo"),
                    isRunningTests: Bool = AppBuildInfo.isRunningTests) async {
        guard !demo, !isRunningTests, autoCheckEnabled,
              lastCheckedAt.map({ now().timeIntervalSince($0) >= 86_400 }) ?? true else { return }
        await checkForUpdates(manual: false)
    }

    func checkForUpdates(manual: Bool) async {
        guard !isBusy else { return }
        state = .checking
        do {
            let channel = includePrereleases ? "?per_page=20" : "/latest"
            guard let url = URL(string: "https://api.github.com/repos/\(buildInfo.githubRepo)/releases\(channel)"),
                  isTrustedGitHubURL(url) else { throw InstallError("GitHub 仓库地址无效") }
            let (data, status) = try await dataLoader(url)
            try GitHubTransfer.checkRateLimit(status)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let releases: [GitHubRelease]
            if status == 404 && !includePrereleases {
                releases = []
            } else if status == 200 {
                releases = try includePrereleases ? decoder.decode([GitHubRelease].self, from: data)
                    : [decoder.decode(GitHubRelease.self, from: data)]
            } else { throw InstallError("GitHub 检查失败（HTTP \(status)）") }
            let date = now()
            lastCheckedAt = date
            defaults.set(date, forKey: "luthier.lastUpdateCheckDate")
            // Arbitrary tags have no ordering. Never walk back past the installed tag to an older nightly.
            let recent = releases.prefix { $0.tagName != buildInfo.gitTag && $0.tagName != buildInfo.shortVersion }
            let candidate = recent.lazy.compactMap(AvailableUpdate.init).first { release in
                ReleaseComparison.isNewer(remoteTag: release.tagName, remotePrerelease: release.isPrerelease,
                                          current: buildInfo, includePrereleases: includePrereleases)
            }
            if let candidate, manual || candidate.tagName != skippedTag {
                availableUpdate = candidate
                state = .available(candidate)
            } else {
                availableUpdate = nil
                state = .upToDate(checkedAt: date)
            }
        } catch { state = .failed(error.localizedDescription) }
    }

    func skipUpdate(_ update: AvailableUpdate) {
        guard !isBusy else { return }
        skippedTag = update.tagName
        defaults.set(update.tagName, forKey: "luthier.skippedUpdateTag")
        availableUpdate = nil
        state = .idle
    }

    private func discardStagedApp() {
        guard let app = stagedAppURL else { return }
        SelfUpdateApplier.cleanupDownload(app.deletingLastPathComponent(), source: app)
        stagedAppURL = nil
    }

    func cancelDownload() { download?.cancel() }

    func downloadAndInstall(_ update: AvailableUpdate) async {
        guard !isBusy else { return }
        discardStagedApp()
        availableUpdate = update
        state = .downloading(update, progress: 0)
        let task = Task {
            do { try await install(update) }
            catch { state = Task.isCancelled ? .available(update) : .failed(error.localizedDescription) }
        }
        download = task
        await task.value
        download = nil
    }

    private func install(_ update: AvailableUpdate) async throws {
        try Task.checkCancellation()
        let zip = update.zipAsset
        let sums = update.checksumAsset
        guard isTrustedGitHubURL(zip.browserDownloadURL), isTrustedGitHubURL(sums.browserDownloadURL),
              sums.name == "SHA256SUMS.txt" else { throw InstallError("更新来源不受信任") }
        let files = FileManager.default
        let target = Self.installTarget()
        if let target, files.fileExists(atPath: target.path) { try StagedInstallation.validate(target) }
        let (data, status) = try await dataLoader(sums.browserDownloadURL)
        try Task.checkCancellation()
        try GitHubTransfer.checkRateLimit(status)
        guard status == 200, let expected = parseSHA256Sums(String(decoding: data, as: UTF8.self))[zip.name] else {
            throw InstallError("未找到更新包的 SHA-256 校验值")
        }
        let temp = files.temporaryDirectory.appendingPathComponent("Luthier-update-\(UUID())")
        try files.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 448])
        var preserve = false
        defer { if !preserve { try? files.removeItem(at: temp) } }
        let archive = temp.appendingPathComponent("update.zip")
        try await fileDownloader(zip.browserDownloadURL, archive) { [weak self] value in
            Task { @MainActor in
                guard let self, case let .downloading(current, previous) = self.state, current == update else { return }
                self.state = .downloading(update, progress: min(1, max(previous, value)))
            }
        }
        try Task.checkCancellation()
        state = .verifying(update)
        let app = temp.appendingPathComponent("Luthier.app")
        try await Self.verifyAndExtract(archive, expected: expected, app: app)
        try Task.checkCancellation()
        guard let target else {
            preserve = true
            stagedAppURL = app
            throw InstallError("没有写入应用目录的权限，请在 Finder 中手动移动新版本。")
        }
        if files.fileExists(atPath: target.path) { try StagedInstallation.validate(target) }
        state = .installing(update)
        let readyFile = temp.appendingPathComponent("ready-\(UUID())")
        let helper = Process()
        helper.executableURL = app.appendingPathComponent("Contents/MacOS/Luthier")
        helper.arguments = ["--apply-update", "--source", app.path, "--target", target.path,
                            "--wait-pid", String(getpid()), "--cleanup-dir", temp.path, "--ready-file", readyFile.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try await Self.startHelper(helper, readyFile: readyFile)
        preserve = true
        StudioLifecycle.requestQuit()
    }

    static func startHelper(_ helper: Process, readyFile: URL) async throws {
        let failure = InstallError("更新准备失败，请查看更新日志或重试。")
        do { try helper.run() } catch { throw failure }
        let deadline = ContinuousClock.now + .seconds(20)
        while helper.isRunning && ContinuousClock.now < deadline {
            if (try? Data(contentsOf: readyFile)) == Data("READY".utf8), helper.isRunning { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        // Removing the private download directory also cancels a helper still staging its copy.
        throw failure
    }

    nonisolated static func verifyAndExtract(_ archive: URL, expected: String, app: URL) async throws {
        guard try sha256Hex(of: archive) == expected else { throw InstallError("更新包 SHA-256 校验失败") }
        try Task.checkCancellation()
        try runUtility("/usr/bin/ditto", ["-x", "-k", archive.path, app.deletingLastPathComponent().path])
        try Task.checkCancellation()
        try StagedInstallation.validate(app)
        try runUtility("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        StagedInstallation.removeQuarantine(app)
        try? FileManager.default.removeItem(at: archive)
    }

    private static func installTarget() -> URL? {
        let files = FileManager.default
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath()
        func writable(_ url: URL) -> Bool {
            files.isWritableFile(atPath: url.deletingLastPathComponent().path) &&
                (!files.fileExists(atPath: url.path) || files.isWritableFile(atPath: url.path))
        }
        if current.pathExtension == "app", !current.path.hasPrefix("/Volumes/"),
           !current.path.contains("/AppTranslocation/"), writable(current) { return current }
        let fallback = URL(fileURLWithPath: "/Applications/Luthier.app")
        if writable(fallback) { return fallback }
        guard let directory = try? AppRelocator.userApplicationsDirectory() else { return nil }
        let personal = directory.appendingPathComponent("Luthier.app")
        return writable(personal) ? personal : nil
    }
}
