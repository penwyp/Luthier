import Foundation
import Testing
@testable import LuthierApp

@MainActor
struct AppUpdaterTests {
    private let suite = "UpdaterTests.\(UUID())"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private let zipName = "Luthier-v2.0-macos-arm64.zip"
    private let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private let current = AppBuildInfo(infoDictionary: ["CFBundleShortVersionString": "1.0"])

    private func release(_ tag: String = "v2.0", beta: Bool = false) -> String {
        """
        {"tag_name":"\(tag)","name":"Luthier","html_url":"https://github.com/penwyp/Luthier/releases",
         "body":"notes","published_at":"2026-12-30T00:00:00Z","draft":false,"prerelease":\(beta),"assets":[
          {"name":"Luthier-v2.0-macos-x64.zip","size":1,"browser_download_url":"https://github.com/x64"},
          {"name":"\(zipName)","size":3,"browser_download_url":"https://github.com/arm"},
          {"name":"SHA256SUMS.txt","size":92,"browser_download_url":"https://github.com/sums"}]}
        """
    }

    @Test func channelsSkipAndThrottle() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        var urls = [URL]()
        var time = Date(timeIntervalSince1970: 100_000)
        let updater = AppUpdater(buildInfo: current, defaults: defaults, dataLoader: { url in
            urls.append(url)
            return (Data((url.query == nil ? release() : "[\(release("v2.1-beta", beta: true))]").utf8), 200)
        }, now: { time })
        #expect(AppBuildInfo.isRunningTests)
        await updater.checkIfDue()
        await updater.checkIfDue(demo: true, isRunningTests: false)
        #expect(urls.isEmpty)
        await updater.checkIfDue(isRunningTests: false)
        #expect(urls.first?.path == "/repos/penwyp/Luthier/releases/latest")
        let update = try #require(updater.availableUpdate)
        #expect(update.zipAsset.name == zipName)
        #expect(update.checksumAsset.name == "SHA256SUMS.txt")
        #expect(update.publishedAt != nil && update.releaseNotes == "notes")
        updater.skipUpdate(update)
        time.addTimeInterval(86_399)
        await updater.checkIfDue(isRunningTests: false)
        #expect(urls.count == 1)
        time.addTimeInterval(1)
        await updater.checkIfDue(isRunningTests: false)
        #expect(urls.count == 2 && updater.availableUpdate == nil)
        await updater.checkForUpdates(manual: true)
        #expect(updater.state == .available(update))
        updater.includePrereleases = true
        await updater.checkForUpdates(manual: true)
        #expect(urls.last?.query == "per_page=20")
        #expect(updater.availableUpdate?.isPrerelease == true)
        updater.autoCheckEnabled = false
        let restored = AppUpdater(defaults: defaults)
        #expect(!restored.autoCheckEnabled && restored.includePrereleases)
        #expect(restored.lastCheckedAt == time && restored.skippedTag == update.tagName)
    }

    @Test func currentOrMissingStableRelease() async {
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        for status in [200, 404, 403, 429] {
            let updater = AppUpdater(buildInfo: current, defaults: defaults, dataLoader: { _ in
                (status == 200 ? Data(release("v1.0").utf8) : Data(), status)
            }, now: { now })
            await updater.checkForUpdates(manual: true)
            #expect(updater.availableUpdate == nil)
            if status == 403 || status == 429 {
                #expect(updater.state == .failed("GitHub API 请求过于频繁，请稍后再试。"))
            } else { #expect(updater.state == .upToDate(checkedAt: now)) }
        }
    }

    @Test func ignoresIncompleteAssetsAndOlderNightlies() async {
        defer { defaults.removePersistentDomain(forName: suite) }
        let incomplete = release("v2.2").replacingOccurrences(of: "SHA256SUMS.txt", with: "README.md")
        let nightly = release("nightly-2", beta: true)
        let old = release("nightly-1", beta: true)
        let payload = Data("[\(incomplete),\(nightly),\(old)]".utf8)
        let updater = AppUpdater(buildInfo: current, defaults: defaults, dataLoader: { _ in (payload, 200) })
        updater.includePrereleases = true
        await updater.checkForUpdates(manual: true)
        #expect(updater.availableUpdate == nil)
        let previous = AppBuildInfo(infoDictionary: ["LuthierGitTag": "nightly-1"])
        let custom = AppUpdater(buildInfo: previous, defaults: defaults, dataLoader: { _ in (payload, 200) })
        await custom.checkForUpdates(manual: true)
        #expect(custom.availableUpdate?.tagName == "nightly-2")
        let installed = AppBuildInfo(infoDictionary: ["LuthierGitTag": "nightly-2"])
        let next = AppUpdater(buildInfo: installed, defaults: defaults, dataLoader: { _ in (payload, 200) })
        await next.checkForUpdates(manual: true)
        #expect(next.availableUpdate == nil)
    }

    @Test func buildMetadataUsesSanitizedAssetNameForChecksums() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let safeName = "Luthier-v2.0.0-build.1-macos-arm64.zip"
        let json = release("v2.0.0+build.1", beta: true).replacingOccurrences(of: zipName, with: safeName)
        let updater = AppUpdater(buildInfo: current, defaults: defaults, dataLoader: { _ in (Data("[\(json)]".utf8), 200) })
        updater.includePrereleases = true
        await updater.checkForUpdates(manual: true)
        let update = try #require(updater.availableUpdate)
        #expect(update.tagName == "v2.0.0+build.1")
        #expect(update.zipAsset.name == safeName)
        let sums = parseSHA256Sums("\(digest)  \(safeName)")
        #expect(sums[update.zipAsset.name] == digest)
        #expect(sums["Luthier-v2.0.0+build.1-macos-arm64.zip"] == nil)
    }

    @Test func helperMustSignalBeforeQuit() async throws {
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: ready) }
        let failure = Process()
        failure.executableURL = URL(fileURLWithPath: "/usr/bin/false")
        do {
            try await AppUpdater.startHelper(failure, readyFile: ready)
            Issue.record("Helper exited without READY")
        } catch {
            #expect(error.localizedDescription == "更新准备失败，请查看更新日志或重试。")
        }
        let running = Process()
        running.executableURL = URL(fileURLWithPath: "/bin/sh")
        running.arguments = ["-c", "printf READY > \"$1\" && exec sleep 3", "helper", ready.path]
        defer { if running.isRunning { running.terminate() } }
        try await AppUpdater.startHelper(running, readyFile: ready)
        #expect(running.isRunning)
    }

    @Test func targetValidationReadsCurrentPlist() throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("Luthier-update-\(UUID())")
        let app = temp.appendingPathComponent("Luthier.app")
        let contents = app.appendingPathComponent("Contents")
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        func writeIdentifier(_ id: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id],
                                                          format: .binary, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
        }
        try writeIdentifier(StagedInstallation.bundleID)
        try StagedInstallation.validate(app)
        try writeIdentifier("example.other")
        #expect(throws: InstallError.self) { try StagedInstallation.validate(app) }
        SelfUpdateApplier.cleanupDownload(temp, source: app)
        #expect(!files.fileExists(atPath: temp.path))
    }

    @Test func trustAndChecksums() throws {
        for host in ["github.com", "api.github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"] {
            #expect(isTrustedGitHubURL(URL(string: "https://\(host)/asset")!))
        }
        for url in ["http://github.com", "https://github.com.invalid", "https://evilgithubusercontent.com", "https://example.org"] {
            #expect(!isTrustedGitHubURL(URL(string: url)!))
        }
        let sums = parseSHA256Sums("\(digest.uppercased())  ./a.zip\n\(digest) *./b.zip\nbad  c.zip")
        #expect(sums == ["a.zip": digest, "b.zip": digest])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(try sha256Hex(of: file) == digest)
    }

    @Test func invalidDownloadNeverInstalls() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        for scenario in ["mismatch", "missing", "untrusted", "cancel"] {
            var downloaded = false
            let updater = AppUpdater(buildInfo: current, defaults: defaults, dataLoader: { url in
                if url.path == "/sums" {
                    return (Data("\(digest)  \(scenario == "missing" ? "other.zip" : zipName)".utf8), 200)
                }
                let json = scenario == "untrusted" ? release().replacingOccurrences(of: "github.com/arm", with: "example.org/arm") : release()
                return (Data(json.utf8), 200)
            }, fileDownloader: { _, destination, progress in
                downloaded = true
                progress(0.5)
                if scenario == "cancel" { try await Task.sleep(for: .seconds(1)) }
                try Data("bad".utf8).write(to: destination)
            })
            await updater.checkForUpdates(manual: true)
            let update = try #require(updater.availableUpdate)
            if scenario == "cancel" {
                let task = Task { await updater.downloadAndInstall(update) }
                let deadline = ContinuousClock.now + .seconds(1)
                while !downloaded && ContinuousClock.now < deadline { await Task.yield() }
                #expect(downloaded)
                updater.cancelDownload()
                await task.value
                #expect(updater.state == .available(update))
            } else {
                await updater.downloadAndInstall(update)
                guard case let .failed(message) = updater.state else { Issue.record("Expected failure"); return }
                #expect(downloaded == (scenario == "mismatch"))
                if downloaded { #expect(message.contains("SHA-256")) }
            }
        }
    }
}
