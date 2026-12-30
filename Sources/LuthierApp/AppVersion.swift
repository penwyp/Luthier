import Foundation

struct AppBuildInfo: Sendable {
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
            CommandLine.arguments.contains { $0.contains(".xctest") || $0.hasSuffix("swiftpm-testing-helper") } ||
            NSClassFromString("XCTestCase") != nil
    }

    let shortVersion: String
    let buildNumber: String
    let gitTag: String?
    let gitSHA: String?
    let githubRepo: String

    init(infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        func value(_ key: String) -> String? {
            guard let string = infoDictionary[key] as? String, !string.isEmpty else { return nil }
            return string
        }
        shortVersion = value("CFBundleShortVersionString") ?? "0.0.0-dev"
        buildNumber = value("CFBundleVersion") ?? "1"
        gitTag = value("LuthierGitTag")
        gitSHA = value("LuthierGitSHA")
        githubRepo = value("LuthierGitHubRepo") ?? "penwyp/Luthier"
    }

    var displayVersion: String { gitTag ?? "\(shortVersion) (build \(buildNumber))" }
    var permissionSignature: String { "\(shortVersion)|\(buildNumber)|\(gitSHA ?? "unknown")" }
}

struct ReleaseVersion: Comparable, Sendable {
    // Decimal strings avoid an integer size limit on SemVer identifiers.
    private let core: [Substring]
    private let prerelease: [Substring]

    init?(_ tag: String) {
        guard let match = tag.wholeMatch(of: /v?([0-9]+)\.([0-9]+)(?:\.([0-9]+))?(?:-([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*))?(?:\+[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)?/) else { return nil }
        core = [match.1, match.2, match.3 ?? "0"]
        prerelease = match.4?.split(separator: ".") ?? []
        guard !(core + prerelease).contains(where: {
            $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber)
        }) else { return nil }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        func precedes(_ a: Substring, _ b: Substring) -> Bool {
            let numeric = a.allSatisfy(\.isNumber)
            if numeric != b.allSatisfy(\.isNumber) { return numeric }
            if numeric && a.count != b.count { return a.count < b.count }
            return a < b
        }
        if lhs.core != rhs.core { return lhs.core.lexicographicallyPrecedes(rhs.core, by: precedes) }
        if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty { return rhs.prerelease.isEmpty }
        return lhs.prerelease.lexicographicallyPrecedes(rhs.prerelease, by: precedes)
    }
}

enum ReleaseComparison {
    static func isNewer(remoteTag: String, remotePrerelease: Bool, current: AppBuildInfo,
                        includePrereleases: Bool) -> Bool {
        guard remoteTag != current.gitTag, remoteTag != current.shortVersion,
              includePrereleases || !remotePrerelease else { return false }
        let local = ReleaseVersion(current.gitTag ?? current.shortVersion)
        guard let remote = ReleaseVersion(remoteTag) else { return includePrereleases && local == nil }
        guard let local else { return current.gitTag == nil || !remotePrerelease }
        return remote > local
    }
}
