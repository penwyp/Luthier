import Testing
@testable import LuthierApp

struct ReleaseVersionTests {
    @Test func parsingAndPrecedence() throws {
        #expect(ReleaseVersion("v1.0") == ReleaseVersion("1.0.0+build.03"))
        #expect(ReleaseVersion("1.0-beta.2+1") == ReleaseVersion("v1.0.0-beta.2+2"))
        let tags = ["0.9.9", "1.0.0-1", "1.0-alpha", "1.0-alpha.1", "1.0-alpha.b", "1.0-beta.1",
                    "1.0-beta.2", "1.0-beta.10", "1.0.0-rc.1", "v1.0", "1.0.1", "1.10", "2.0"]
        let versions = try tags.map { tag in try #require(ReleaseVersion(tag)) }
        for (a, b) in zip(versions, versions.dropFirst()) { #expect(a < b) }
        for tag in ["01.2", "v1", "1.2.3-01", "1.0-", "1.0-rc..1", "1.0+", "nightly-20261230"] {
            #expect(ReleaseVersion(tag) == nil)
        }
    }

    @Test func comparisonAndBuildMetadata() {
        let info = AppBuildInfo(infoDictionary: ["CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "42",
                                                 "LuthierGitTag": "v1.2.0", "LuthierGitSHA": "abc"])
        #expect(info.displayVersion == "v1.2.0")
        #expect(info.permissionSignature.contains("abc"))
        #expect(info.githubRepo == "penwyp/Luthier")
        func newer(_ tag: String, beta: Bool = false, include: Bool = false) -> Bool {
            ReleaseComparison.isNewer(remoteTag: tag, remotePrerelease: beta, current: info, includePrereleases: include)
        }
        #expect(!newer("v1.2.0", include: true))
        #expect(!newer("1.2+new"))
        #expect(!newer("v1.1.9"))
        #expect(newer("v1.2.1"))
        #expect(!newer("v1.3-beta.1", beta: true))
        #expect(newer("v1.3-beta.1", beta: true, include: true))
        #expect(!newer("nightly-20261230"))
        #expect(!newer("nightly-20261230", include: true))
        #expect(!newer("nightly-20261230", beta: true, include: true))
        let nightly = AppBuildInfo(infoDictionary: ["LuthierGitTag": "nightly-123"])
        #expect(!ReleaseComparison.isNewer(remoteTag: "nightly-123", remotePrerelease: true,
                                           current: nightly, includePrereleases: true))
        #expect(ReleaseComparison.isNewer(remoteTag: "nightly-124", remotePrerelease: true,
                                          current: nightly, includePrereleases: true))
        #expect(!ReleaseComparison.isNewer(remoteTag: "v2.0-rc.1", remotePrerelease: true,
                                           current: nightly, includePrereleases: true))
        #expect(ReleaseComparison.isNewer(remoteTag: "v2.0", remotePrerelease: false,
                                          current: nightly, includePrereleases: false))
        let dev = AppBuildInfo(infoDictionary: ["CFBundleShortVersionString": "local"])
        #expect(ReleaseComparison.isNewer(remoteTag: "v2.0-rc.1", remotePrerelease: true,
                                          current: dev, includePrereleases: true))
        #expect(!ReleaseComparison.isNewer(remoteTag: "local", remotePrerelease: true,
                                           current: dev, includePrereleases: true))
    }
}
