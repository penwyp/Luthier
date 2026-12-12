import Foundation
@testable import KeyboardKit
import Testing

struct StudioLoggerTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func sharedLoggerIsDisabledDuringTests() {
        #expect(!StudioLogger.shared.enabled)
    }

    @Test func concurrentEventsProduceCompletePrivateJSONLines() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = StudioLogger(directory: directory)
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            logger.log("test.event", ["id": String(index), "detail": "line\nbreak"])
        }
        logger.flush()

        let attributes = try FileManager.default.attributesOfItem(atPath: logger.fileURL.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let lines = try Data(contentsOf: logger.fileURL).split(separator: 0x0A)
        let records = try lines.map { try JSONDecoder().decode([String: String].self, from: Data($0)) }
        #expect(records.count == 32)
        #expect(Set(records.compactMap { $0["id"] }) == Set((0..<32).map(String.init)))
        #expect(records.allSatisfy {
            $0["event"] == "test.event" && $0["detail"] == "line\nbreak" && $0["timestamp"] != nil
        })
    }

    @Test func rotationIncludesExistingBytesAndReplacesPreviousBackup() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let backup = directory.appendingPathComponent("luthier.old.log")
        let first = StudioLogger(directory: directory, maxBytes: 96)
        first.log("first")
        first.flush()
        let initial = try Data(contentsOf: first.fileURL)

        let reopened = StudioLogger(directory: directory, maxBytes: 96)
        reopened.log("second")
        reopened.flush()
        #expect(try Data(contentsOf: backup) == initial)
        let second = try Data(contentsOf: reopened.fileURL)
        reopened.log("third")
        reopened.flush()
        #expect(try Data(contentsOf: backup) == second)
        let latest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: reopened.fileURL))
        #expect(latest["event"] == "third")
    }
}
