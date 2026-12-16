import Foundation
import XCTest
@testable import LuthierApp

/// Every request uses the injected in-memory transport and key lookup, never the system Keychain.
final class TypingProviderTests: XCTestCase, @unchecked Sendable {
    private static let now = Date(timeIntervalSince1970: 1_797_436_799)
    private static let config = TypingProvider.Config(
        modelURL: "https://model.example.org/v1/", model: "test-chat",
        searchURL: "https://search.example.org/news", prompt: "测试偏好")
    private static let request = Data("""
        {"version":1,"day":"2026-12-16","requestID":"EDDD45D7-7D14-46D0-9D3A-36C7E12177E3",
         "timeZone":"Asia/Shanghai","topics":["AI"],"language":"en","limit":2,"privateExtra":"never-forward"}
        """.utf8)
    private static let article = """
        The engineering team released a new benchmark for testing local inference. It compares “small” and large \
        batches at the same input length. The results include processing time, memory usage and hardware details. \
        The engineers also published the scripts used for each test.
        """

    private static func evidence(_ date: String = "2026-12-16T13:00:00Z") -> Data {
        Data("""
            {"results":[{"title":"AI benchmark","url":"https://example.org/news?id=3","source":"Journal",
             "publishedAt":"\(date)","text":"The researchers published reproducible results."}]}
            """.utf8)
    }

    private static func chat(sourceID: Int = 1, body: String = article) throws -> Data {
        let pick: [String: Any] = [
            "sourceID": sourceID, "title": "New benchmark", "topic": "AI",
            "url": "https://invented.example.org/never-use", "text": body, "relevance": 0.95,
            "publishedAt": "1999-01-01T00:00:00Z"
        ]
        let items = try JSONSerialization.data(withJSONObject: ["items": [pick]])
        let content = "```json\n" + String(decoding: items, as: UTF8.self) + "\n```"
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
    }

    private static func provider(_ transport: @escaping TypingProvider.Transport) -> TypingProvider {
        TypingProvider(transport: transport, keys: { role, _ in
            role == .search ? "mock-search-token" : "mock-model-token"
        }, clock: { now })
    }

    func testConfigurationAndKeyBoundaries() throws {
        XCTAssertEqual(try TypingProvider.normalizeURL(" HTTPS://EXAMPLE.ORG:443/v1/ ", role: .model),
                       "https://example.org/v1")
        XCTAssertEqual(try TypingProvider.normalizeURL("http://127.0.0.1:11434/v1/", role: .model),
                       "http://127.0.0.1:11434/v1")
        XCTAssertEqual(try TypingProvider.normalizeURL("https://example.org/search/", role: .search),
                       "https://example.org/search/")
        for value in ["file:///etc/hosts", "http://example.org", "http://localhost.evil.example.org",
                      "https://name@example.org", "https://example.org/v1?secret=demo",
                      "https://example.org/#secret", "https://example.org/v1/../v2",
                      "https://example.org/v1/models", "https://example.org/v1/chat/completions"] {
            XCTAssertThrowsError(try TypingProvider.normalizeURL(value, role: .model))
        }
        XCTAssertThrowsError(try TypingProvider.validatedKey("string\nsecond"))
        XCTAssertThrowsError(try TypingProvider.validatedKey("Bearer abc"))
        var draft = Self.config
        draft.prompt = " "
        XCTAssertEqual(try TypingProvider.validate(draft).prompt, TypingProvider.defaultPrompt)
        draft.model = ""
        XCTAssertThrowsError(try TypingProvider.validate(draft))
    }

    func testModelDiscoveryUsesOnlyTheTypedCredential() async throws {
        let provider = Self.provider { request in
            XCTAssertEqual(request.url?.absoluteString, "https://model.example.org/v1/models")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer temporary-test")
            return Data(#"{"data":[{"id":"z"},{"id":"a"},{"id":"a"},{"id":""}]}"#.utf8)
        }
        let models = try await provider.models(modelURL: Self.config.modelURL, key: "temporary-test")
        XCTAssertEqual(models, ["a", "z"])
    }

    func testAnonymousLocalDiscovery() async throws {
        let provider = TypingProvider(transport: { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return Data(#"{"data":[{"id":"on-device"}]}"#.utf8)
        }, keys: { _, _ in nil }, clock: { Self.now })
        let models = try await provider.models(modelURL: "http://localhost:11434/v1")
        XCTAssertEqual(models, ["on-device"])
    }

    func testSearchThenGenerateUsesSeparateCredentialsAndVerifiedSource() async throws {
        let provider = Self.provider { request in
            let raw = try XCTUnwrap(request.httpBody)
            let body = String(decoding: raw, as: UTF8.self)
            XCTAssertFalse(body.contains("mock-"))
            XCTAssertFalse(body.contains("never-forward"))
            XCTAssertEqual(request.httpMethod, "POST")
            if request.url?.host == "search.example.org" {
                XCTAssertEqual(request.url?.absoluteString, Self.config.searchURL)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mock-search-token")
                XCTAssertFalse(body.contains("测试偏好"))
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
                XCTAssertEqual(payload["lookbackHours"] as? Int, 48)
                XCTAssertEqual(payload["maxResults"] as? Int, 12)
                return Self.evidence()
            }
            XCTAssertEqual(request.url?.absoluteString, "https://model.example.org/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mock-model-token")
            XCTAssertTrue(body.contains("测试偏好"))
            XCTAssertTrue(body.contains("sourceID"))
            XCTAssertTrue(body.contains("test-chat"))
            XCTAssertFalse(body.contains("news?id=3"))
            return try Self.chat()
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mailbox = DailyBrief(directory: root)
        let settings = DailyBrief.Settings(enabled: true, topics: ["AI"])
        let pending = try mailbox.poll(settings, now: Self.now)
        let path = root.appendingPathComponent(pending.day)
        let query = try Data(contentsOf: path.appendingPathComponent("request.json"))
        let data = try await provider.process(request: query, config: Self.config)
        try data.write(to: path.appendingPathComponent("response.json"), options: .atomic)
        let result = try mailbox.poll(settings, now: Self.now)
        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items.first?.url, "https://example.org/news?id=3")
        XCTAssertEqual(result.items.first?.source, "Journal")
        XCTAssertEqual(result.items.first?.publishedAt, "2026-12-16T13:00:00Z")
        XCTAssertTrue(result.items.first?.text.contains("\"small\"") == true)
    }

    func testStaleSourcesSkipModelWithoutForwardingUnknownFields() async throws {
        let provider = Self.provider { request in
            XCTAssertEqual(request.url?.host, "search.example.org")
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("never-forward"))
            return Self.evidence("2026-12-12T00:00:00Z")
        }
        let data = try await provider.process(request: Self.request, config: Self.config)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((payload["items"] as? [Any])?.count, 0)
    }

    func testInventedSourceAndShortTextCannotBecomeNews() async throws {
        for reply in [try Self.chat(sourceID: 99), try Self.chat(body: "Not enough words.")] {
            let provider = Self.provider { request in
                request.url?.host == "search.example.org" ? Self.evidence() : reply
            }
            do {
                _ = try await provider.process(request: Self.request, config: Self.config)
                XCTFail("Invalid candidate accepted.")
            } catch {
                XCTAssertTrue(error is TypingProvider.Failure)
            }
        }
    }

    func testErrorsDoNotReflectServiceDataOrAuthorization() async throws {
        let provider = Self.provider { _ in
            throw NSError(domain: "mock-private-service", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "mock-model-token"])
        }
        do {
            _ = try await provider.models(modelURL: Self.config.modelURL)
            XCTFail("Expected error.")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("mock-model-token"))
            XCTAssertFalse(error.localizedDescription.contains("mock-private-service"))
        }
    }
}
