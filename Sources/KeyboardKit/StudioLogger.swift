import Darwin
import Foundation

/// Best-effort JSON Lines diagnostics. Only the writer queue touches the filesystem.
public final class StudioLogger: Sendable {
    public static let debugEvents = ProcessInfo.processInfo.environment["LUTHIER_DEBUG_EVENTS"] == "1"
    public static let shared: StudioLogger = {
        let process = ProcessInfo.processInfo
        let testing = process.environment["XCTestConfigurationFilePath"] != nil
            || process.processName == "xctest" || process.processName == "swiftpm-testing-helper"
            || process.arguments.contains { $0.contains(".xctest") || $0 == "--testing-library" }
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Luthier", isDirectory: true)
        return StudioLogger(directory: directory, enabled: !testing)
    }()

    public let fileURL: URL
    let enabled: Bool
    private let maxBytes: UInt64
    private let queue = DispatchQueue(label: "app.luthier.log", qos: .utility)

    init(directory: URL, maxBytes: UInt64 = 2 * 1024 * 1024, enabled: Bool = true) {
        fileURL = directory.appendingPathComponent("luthier.log")
        self.maxBytes = maxBytes
        self.enabled = enabled
    }

    public func log(_ event: String, _ fields: [String: String] = [:]) {
        guard enabled else { return }
        let time = Date()
        queue.async {
            var record = fields
            record["event"] = event
            record["timestamp"] = time.ISO8601Format(.init(includingFractionalSeconds: true))
            guard var line = try? JSONEncoder().encode(record) else { return }
            line.append(0x0A)
            try? self.append(line)
        }
    }

    /// Wait for earlier writes to finish. Call at shutdown, never in an event tap.
    public func flush() {
        queue.sync {}
    }

    private func append(_ line: Data) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var file = try openLog()
        defer { try? file.close() }
        let size = try file.seekToEnd()
        if size > 0, size + UInt64(line.count) > maxBytes {
            let backup = directory.appendingPathComponent("luthier.old.log")
            guard rename(fileURL.path, backup.path) == 0 else { return }
            file = try openLog()
        }
        try file.write(contentsOf: line)
    }

    private func openLog() throws -> FileHandle {
        let mode = mode_t(S_IRUSR | S_IWUSR)
        let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        _ = fchmod(fd, mode)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
