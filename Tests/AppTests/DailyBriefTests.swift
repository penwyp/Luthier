import Foundation
import XCTest
@testable import LuthierApp

final class DailyBriefTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_797_436_799) // Dec 16, 23:59:59 in Shanghai
    private let settings = DailyBrief.Settings(enabled: true, topics: ["Storage"], language: "en", limit: 2)
    private var mailbox: DailyBrief { DailyBrief(directory: root) }
    private var today: URL { root.appendingPathComponent("2026-12-16") }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func requestID() throws -> String {
        let data = try Data(contentsOf: today.appendingPathComponent("request.json"))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(request["requestID"] as? String)
    }

    private func respond(_ items: [[String: Any]], for id: String) throws {
        let payload: [String: Any] = ["version": 1, "requestID": id, "day": "2026-12-16", "items": items]
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: today.appendingPathComponent("response.json"), options: .atomic)
    }

    private func article(_ changes: [String: Any] = [:]) -> [String: Any] {
        let item: [String: Any] = [
            "title": "Cache benchmarks", "language": "en", "topic": "Storage",
            "source": "Engineering journal", "url": "https://example.org/cache",
            "publishedAt": "2026-12-16T13:00:00Z", "relevance": 0.99,
            "text": """
            The storage team published the results of a month of tests on its new cache. Read times fell
            during the morning rush. The engineers plan to repeat the tests with larger datasets before
            deciding whether to add more memory to each node.
            """.replacingOccurrences(of: "\n", with: " ")
        ]
        return item.merging(changes) { _, new in new }
    }

    func testDefaultOffAndShanghaiMidnight() throws {
        XCTAssertEqual(try mailbox.poll(.init(), now: now).status, "disabled")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(try mailbox.poll(settings, now: now).status, "waiting")
        let id = try requestID()
        _ = try mailbox.poll(settings, now: now)
        XCTAssertEqual(try requestID(), id)
        let tomorrow = try mailbox.poll(settings, now: now.addingTimeInterval(1))
        XCTAssertEqual(tomorrow.day, "2026-12-17")
        XCTAssertEqual(tomorrow.status, "waiting")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("2026-12-17/request.json").path))
    }

    func testLegacySubscriptionsStayOfflineAndSettingsExcludeCredentialFields() throws {
        let legacy = try JSONEncoder().encode(settings)
        var old = try JSONDecoder().decode(TypingDailySettings.self, from: legacy)
        try old.validate(manual: false)
        XCTAssertEqual(old.mode, .folder)
        XCTAssertEqual(old.topics, ["Storage"])

        let payload = Data("""
            {"enabled":false,"mode":"api","topics":[" AI ","AI"],"language":"en","limit":2,
             "credentials":{"model":"never-persist"},
             "provider":{"model":"","modelURL":"https://model.example.org/v1/","searchURL":"",
                         "prompt":"edit","searchKey":"never-persist"}}
            """.utf8)
        var draft = try JSONDecoder().decode(TypingDailySettings.self, from: payload)
        try draft.validate(manual: false)
        XCTAssertEqual(draft.topics, ["AI"])
        XCTAssertEqual(draft.provider.modelURL, "https://model.example.org/v1")
        XCTAssertThrowsError(try draft.validate(manual: true))
        draft.provider.model = "example-chat"
        draft.provider.searchURL = "https://search.example.org/news"
        try draft.validate(manual: true)
        XCTAssertFalse(draft.enabled)
        let encoded = try JSONEncoder().encode(draft)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("never-persist"))
        draft.provider.searchURL += "?token=not-allowed"
        XCTAssertThrowsError(try draft.validate(manual: false))
    }

    func testOnlineCheckIgnoresDiskRepliesAndSendsOnlyTheValidatedBatchToWebKit() throws {
        let pending = try mailbox.poll(settings, now: now, input: .provider(nil))
        let data = try XCTUnwrap(pending.pendingRequest)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let id = try requestID()
        XCTAssertEqual(request["requestID"] as? String, id)
        XCTAssertEqual(request["topics"] as? [String], ["Storage"])
        let ui = try JSONEncoder().encode(pending)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: ui) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["day", "items", "status"]))

        try respond([], for: id)
        let next = try mailbox.poll(settings, now: now, input: .provider(nil))
        XCTAssertEqual(next.status, "waiting")
        let payload: [String: Any] = ["version": 1, "requestID": id, "day": pending.day, "items": [article()]]
        let reply = try JSONSerialization.data(withJSONObject: payload)
        let result = try mailbox.poll(settings, now: now, input: .provider(reply))
        XCTAssertEqual(result.items.first?.title, "Cache benchmarks")
        let replay = try mailbox.poll(settings, now: now, input: .provider(nil))
        XCTAssertEqual(replay.status, "ready")
        XCTAssertNil(replay.pendingRequest)
        XCTAssertEqual(result.items.first?.id, replay.items.first?.id)
    }

    func testOnlineCheckRejectsStaleAndMalformedReplies() throws {
        let pending = try mailbox.poll(settings, now: now, input: .provider(nil))
        let payload: [String: Any] = ["version": 1, "requestID": try requestID(), "day": pending.day,
                                      "items": [article()]]
        let reply = try JSONSerialization.data(withJSONObject: payload)
        var revised = settings
        revised.limit = 1
        _ = try mailbox.poll(revised, now: now, input: .provider(nil))
        XCTAssertEqual(try mailbox.poll(revised, now: now, input: .provider(reply)).status, "waiting")
        XCTAssertThrowsError(try mailbox.poll(revised, now: now, input: .provider(Data())))
        let tomorrow = try mailbox.poll(revised, now: now.addingTimeInterval(1), input: .provider(reply))
        XCTAssertEqual(tomorrow.status, "waiting")
        XCTAssertFalse(FileManager.default.fileExists(atPath: today.appendingPathComponent("accepted.json").path))
    }

    func testChangeBeforeAcceptanceIgnoresStaleReplyAndAllowsEmptyDay() throws {
        _ = try mailbox.poll(settings, now: now)
        let old = try requestID()
        let revised = DailyBrief.Settings(enabled: true, topics: ["Storage"], language: "en", limit: 1)
        _ = try mailbox.poll(revised, now: now)
        let id = try requestID()
        XCTAssertNotEqual(id, old)
        try respond([article()], for: old)
        XCTAssertEqual(try mailbox.poll(revised, now: now).status, "waiting")
        try respond([], for: id)
        XCTAssertEqual(try mailbox.poll(revised, now: now).status, "empty")
        try respond([article()], for: id)
        XCTAssertEqual(try mailbox.poll(revised, now: now).status, "empty")
    }

    func testRejectedResponsesDoNotConsumeDailyBatch() throws {
        _ = try mailbox.poll(settings, now: now)
        let id = try requestID()
        let body = try XCTUnwrap(article()["text"] as? String)
        let invalid: [[String: Any]] = [
            ["url": "http://example.org/unsafe"], ["publishedAt": "2026-12-14T10:00:00Z"],
            ["publishedAt": "2026-12-17T14:00:00Z"], ["relevance": 0.7], ["topic": "Music"],
            ["language": "zh"], ["text": "Too short."], ["text": body + " https://example.org"],
            ["text": "<b>" + body + "</b>"]
        ]
        for change in invalid {
            try respond([article(change)], for: id)
            XCTAssertThrowsError(try mailbox.poll(settings, now: now), "Unexpected acceptance: \(change)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: today.appendingPathComponent("accepted.json").path))
        }
        try respond([article()], for: id)
        XCTAssertEqual(try mailbox.poll(settings, now: now).status, "ready")
    }

    func testSortThenDeduplicateThenLimitAndReplayStableIDs() throws {
        _ = try mailbox.poll(settings, now: now)
        let id = try requestID()
        let backup = "A database team has released a new guide to planning storage upgrades. The guide shows how to check a backup, restore an isolated copy, and measure the time needed for recovery. It explains where a test can miss problems in a busy cluster."
        let disk = "Disk makers have published a set of open tests for storage devices. Each device must run a mix of short reads and long writes for two days. The team will publish a second set of results once a larger sample is available."
        try respond([
            article(["title": "Older", "url": "https://example.org/old", "text": disk, "relevance": 0.91]),
            article(["title": "Same source", "url": "https://example.org/cache?utm_source=mail#top",
                     "text": disk, "relevance": 0.97]),
            article(["title": "Same text", "url": "https://example.org/mirror", "relevance": 0.96]),
            article(["title": "Backups", "url": "https://example.org/new", "text": backup,
                     "publishedAt": "2026-12-16T14:00:00Z", "relevance": 0.91]),
            article()
        ], for: id)
        let result = try mailbox.poll(settings, now: now)
        XCTAssertEqual(result.items.map(\.title), ["Cache benchmarks", "Backups"])
        try respond([], for: id)
        let replay = try mailbox.poll(settings, now: now)
        XCTAssertEqual(replay.items.map(\.id), result.items.map(\.id))
    }

    func testChineseBodyRoundTrip() throws {
        let chinese = DailyBrief.Settings(enabled: true, topics: ["Storage"], language: "zh", limit: 1)
        _ = try mailbox.poll(chinese, now: now)
        let body = "存储团队公布了一个月的缓存压力测试结果。测试覆盖工作日早高峰和深夜批量写入时段。研究人员计划增加数据量，并在独立环境中重复试验，确认不同负载下的读取时延，再决定是否为每个节点增加内存。"
        try respond([article(["language": "zh", "title": "缓存测试结果", "text": body])], for: requestID())
        XCTAssertEqual(try mailbox.poll(chinese, now: now).items.first?.text, body)
    }

    func testNewDaySuppressesPreviousSourceAndRejectsOversizedResponse() throws {
        _ = try mailbox.poll(settings, now: now)
        try respond([article()], for: requestID())
        XCTAssertEqual(try mailbox.poll(settings, now: now).status, "ready")
        let next = now.addingTimeInterval(1)
        let pending = try mailbox.poll(settings, now: next)
        let folder = root.appendingPathComponent(pending.day)
        let file = folder.appendingPathComponent("response.json")
        try Data(repeating: 65, count: 131_073).write(to: file)
        XCTAssertThrowsError(try mailbox.poll(settings, now: next))
        let request = try Data(contentsOf: folder.appendingPathComponent("request.json"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        let id = try XCTUnwrap(parsed["requestID"] as? String)
        let response: [String: Any] = [
            "version": 1, "requestID": id, "day": pending.day, "items": [article()]
        ]
        try JSONSerialization.data(withJSONObject: response).write(to: file, options: .atomic)
        XCTAssertEqual(try mailbox.poll(settings, now: next).status, "empty")
    }
}
