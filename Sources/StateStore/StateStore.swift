import Darwin
import Foundation
import KeyboardKit

public enum FirmwareVerification: String, Codable, Sendable {
    case acknowledged, rejected, indeterminate
}

public struct ProfileMirror: Codable, Sendable, Equatable {
    public var dirtyRAM: Bool
    public var lighting: LightingEffect?
    public var mappings: [FirmwareMapping]
    public var settings: [String: UInt8]

    public init(dirtyRAM: Bool = false, lighting: LightingEffect? = nil,
                mappings: [FirmwareMapping] = [], settings: [String: UInt8] = [:]) {
        self.dirtyRAM = dirtyRAM
        self.lighting = lighting
        self.mappings = mappings
        self.settings = settings
    }
}

public struct DeviceMirror: Codable, Sendable, Equatable {
    public var serial: String
    public var dirtyRAM: Bool = false
    public var lighting: LightingEffect?
    public var mappings: [FirmwareMapping] = []
    public var settings: [String: UInt8] = [:]
    public var interruptedOledSlots: Set<String>?
    public var oledReceipts: [String: OledUploadReceipt] = [:]
    public var oledFrameCounts: [String: Int] = [:]
    public var verification: [String: [String: FirmwareVerification]] = [:]
    public var profiles: [UInt8: ProfileMirror] = [:]
    public var lastConfirmedProfile: UInt8?

    public init(serial: String) { self.serial = serial }

    public func dirtyRAM(for profile: UInt8?) -> Bool {
        guard let profile else { return dirtyRAM }
        return profiles[profile]?.dirtyRAM ?? false
    }

    public func mappings(for profile: UInt8?) -> [FirmwareMapping] {
        guard let profile else { return mappings }
        return profiles[profile]?.mappings ?? []
    }

    public func lighting(for profile: UInt8?) -> LightingEffect? {
        guard let profile else { return lighting }
        return profiles[profile]?.lighting
    }

    public func settings(for profile: UInt8?) -> [String: UInt8] {
        guard let profile else { return settings }
        return profiles[profile]?.settings ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case serial, dirtyRAM, lighting, mappings, settings, interruptedOledSlots, oledFrameCounts, oledReceipts
        case verification, profiles, lastConfirmedProfile
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        serial = try values.decode(String.self, forKey: .serial)
        dirtyRAM = try values.decodeIfPresent(Bool.self, forKey: .dirtyRAM) ?? false
        lighting = try values.decodeIfPresent(LightingEffect.self, forKey: .lighting)
        mappings = try values.decodeIfPresent([FirmwareMapping].self, forKey: .mappings) ?? []
        settings = try values.decodeIfPresent([String: UInt8].self, forKey: .settings) ?? [:]
        interruptedOledSlots = try values.decodeIfPresent(Set<String>.self, forKey: .interruptedOledSlots)
        oledReceipts = try values.decodeIfPresent([String: OledUploadReceipt].self, forKey: .oledReceipts) ?? [:]
        oledFrameCounts = try values.decodeIfPresent([String: Int].self, forKey: .oledFrameCounts) ?? [:]
        verification = try values.decodeIfPresent([String: [String: FirmwareVerification]].self, forKey: .verification) ?? [:]
        profiles = try values.decodeIfPresent([UInt8: ProfileMirror].self, forKey: .profiles) ?? [:]
        lastConfirmedProfile = try values.decodeIfPresent(UInt8.self, forKey: .lastConfirmedProfile)
    }
}

public enum StateError: Error, Equatable {
    case invalidSerial
    case invalidRecord
    case leaseInUse
    case fileSystem(Int32)
}

/// Holding this object owns the cross-process lock. The marker survives process termination.
public final class DirectLeaseClaim: Sendable {
    public let recovering: Bool
    fileprivate let marker: URL
    fileprivate let token: Data
    private let descriptor: Int32

    fileprivate init(recovering: Bool, marker: URL, token: Data, descriptor: Int32) {
        self.recovering = recovering
        self.marker = marker
        self.token = token
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }
}

public actor StateStore {
    public let directory: URL

    public init(directory: URL = TemplateRegistry.applicationSupport.appendingPathComponent("devices", isDirectory: true)) {
        self.directory = directory
    }

    public func load(serial: String) throws -> DeviceMirror {
        try read(serial, at: recordURL(serial))
    }

    @discardableResult
    public func update(serial: String, _ change: @Sendable (inout DeviceMirror) -> Void) throws -> DeviceMirror {
        let record = try recordURL(serial)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = try lockedFile(record.deletingPathExtension().appendingPathExtension("guard"), nonblocking: false)
        defer { close(fd) }
        var mirror = try read(serial, at: record)
        change(&mirror)
        guard mirror.serial == serial else { throw StateError.invalidRecord }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(mirror).write(to: record, options: .atomic)
        return mirror
    }

    public func recordVerification(serial: String, firmware: String, operation: String,
                                   result: FirmwareVerification) throws {
        try update(serial: serial) { $0.verification[firmware, default: [:]][operation] = result }
    }

    /// The marker is written before entering direct mode. The guard remains held until the claim dies.
    public func claimDirectLease(serial: String, onlyIfStale: Bool = false) throws -> DirectLeaseClaim? {
        let name = try safeName(serial)
        let leaseDirectory = directory.appendingPathComponent("direct", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: leaseDirectory, withIntermediateDirectories: true)
        let marker = leaseDirectory.appendingPathComponent("direct-lease.lock")
        let fd = try lockedFile(leaseDirectory.appendingPathComponent("direct-lease.guard"), nonblocking: true)
        do {
            let recovering: Bool
            do {
                _ = try Data(contentsOf: marker)
                recovering = true
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                recovering = false
            }
            if onlyIfStale && !recovering {
                close(fd)
                return nil
            }
            let token = Data(UUID().uuidString.utf8)
            try token.write(to: marker, options: .atomic)
            return DirectLeaseClaim(recovering: recovering, marker: marker, token: token, descriptor: fd)
        } catch {
            close(fd)
            throw error
        }
    }

    public func confirmDirectRelease(_ claim: DirectLeaseClaim) throws {
        do {
            guard try Data(contentsOf: claim.marker) == claim.token else { throw StateError.invalidRecord }
            try FileManager.default.removeItem(at: claim.marker)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        }
    }

    private func read(_ serial: String, at url: URL) throws -> DeviceMirror {
        do {
            let mirror = try JSONDecoder().decode(DeviceMirror.self, from: Data(contentsOf: url))
            guard mirror.serial == serial else { throw StateError.invalidRecord }
            return mirror
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return DeviceMirror(serial: serial)
        }
    }

    private func recordURL(_ serial: String) throws -> URL {
        try directory.appendingPathComponent(safeName(serial), isDirectory: false).appendingPathExtension("json")
    }

    private func safeName(_ serial: String) throws -> String {
        guard !serial.isEmpty, serial.utf8.count <= 80 else { throw StateError.invalidSerial }
        let safe = serial.utf8.map { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 45, 95: String(UnicodeScalar(byte))
            default: String(format: "%%%02X", byte)
            }
        }.joined()
        return safe
    }

    private func lockedFile(_ url: URL, nonblocking: Bool) throws -> Int32 {
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw StateError.fileSystem(errno) }
        while flock(fd, LOCK_EX | (nonblocking ? LOCK_NB : 0)) != 0 {
            let failure = errno
            if failure == EINTR { continue }
            close(fd)
            if failure == EWOULDBLOCK && nonblocking { throw StateError.leaseInUse }
            throw StateError.fileSystem(failure)
        }
        return fd
    }
}
