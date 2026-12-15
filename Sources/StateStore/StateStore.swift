import CryptoKit
import Darwin
import Foundation
import KeyboardKit

public enum IdentityConfidence: String, Codable, Sendable {
    case hardwareSerial, driverHardwareID, userAssigned, readOnlyUnidentified
}

/// Identity chosen by a driver, including explicitly bound devices without a serial.
package protocol DeviceStorageKeyProviding {
    var storageKey: DeviceStorageKey? { get }
}

public struct DeviceStorageKey: Codable, Sendable, Hashable {
    public let canonicalID: String
    public let confidence: IdentityConfidence
    public let displayLabel: String
    public let locationHint: UInt32?

    public init(canonicalID: String, confidence: IdentityConfidence, displayLabel: String, locationHint: UInt32? = nil) {
        self.canonicalID = canonicalID
        self.confidence = confidence
        self.displayLabel = displayLabel
        self.locationHint = locationHint
    }

    public static func hardwareSerial(_ serial: String) -> Self {
        .init(canonicalID: serial, confidence: .hardwareSerial, displayLabel: serial)
    }

    public static func driverHardwareID(driver: String, id: String) -> Self {
        let canonical = driver.isEmpty || id.isEmpty ? "" : "driver:\(driver.utf8.count):\(driver):\(id)"
        return .init(canonicalID: canonical, confidence: .driverHardwareID, displayLabel: id)
    }

    public static func userAssigned(_ id: UUID) -> Self {
        .init(canonicalID: "assigned:\(id.uuidString)", confidence: .userAssigned,
              displayLabel: "本地档案 \(id.uuidString.prefix(8))")
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.confidence == rhs.confidence && lhs.canonicalID == rhs.canonicalID
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(confidence)
        hasher.combine(canonicalID)
    }
}

public enum FirmwareVerification: String, Codable, Sendable {
    case acknowledged, rejected, indeterminate
}

public struct ProfileMirror: Codable, Sendable, Equatable {
    public var dirtyRAM: Bool
    public var lighting: LightingEffect?
    public var mappings: [FirmwareMapping]
    public var settings: [String: UInt8]
    public var dynamicSettings: [String: SettingValue]
    public var macros: [MacroDefinition]
    public var socdPairs: [SOCDPair]

    public var resolvedSettings: [String: SettingValue] {
        settings.mapValues(SettingValue.uint8).merging(dynamicSettings) { _, value in value }
    }

    public init(dirtyRAM: Bool = false, lighting: LightingEffect? = nil,
                mappings: [FirmwareMapping] = [], settings: [String: UInt8] = [:],
                dynamicSettings: [String: SettingValue] = [:], macros: [MacroDefinition] = [], socdPairs: [SOCDPair] = []) {
        self.dirtyRAM = dirtyRAM
        self.lighting = lighting
        self.mappings = mappings
        self.settings = settings
        self.dynamicSettings = dynamicSettings
        self.macros = macros
        self.socdPairs = socdPairs
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        dirtyRAM = try values.decodeIfPresent(Bool.self, forKey: .dirtyRAM) ?? false
        lighting = try values.decodeIfPresent(LightingEffect.self, forKey: .lighting)
        mappings = try values.decodeIfPresent([FirmwareMapping].self, forKey: .mappings) ?? []
        settings = try values.decodeIfPresent([String: UInt8].self, forKey: .settings) ?? [:]
        dynamicSettings = try values.decodeIfPresent([String: SettingValue].self, forKey: .dynamicSettings) ?? [:]
        macros = try values.decodeIfPresent([MacroDefinition].self, forKey: .macros) ?? []
        socdPairs = try values.decodeIfPresent([SOCDPair].self, forKey: .socdPairs) ?? []
    }
}

public struct DeviceMirror: Codable, Sendable, Equatable {
    public var serial: String
    public var dirtyRAM: Bool = false
    public var lighting: LightingEffect?
    public var mappings: [FirmwareMapping] = []
    public var settings: [String: UInt8] = [:]
    public var dynamicSettings: [String: SettingValue] = [:]
    public var macros: [MacroDefinition] = []
    public var socdPairs: [SOCDPair] = []
    public var interruptedOledSlots: Set<String>?
    // Intended content of an unfinished write. Never a successful upload receipt.
    public var interruptedOledReceipts: [String: OledUploadReceipt] = [:]
    public var oledReceipts: [String: OledUploadReceipt] = [:]
    public var oledFrameCounts: [String: Int] = [:]
    public var oledSlotTimings: [String: OledSlotUploadTiming] = [:]
    public var oledSlotCalibrations: [String: DisplaySlotCalibration] = [:]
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

    /// Merge at read time so later writes by a v1 driver remain visible.
    public func resolvedSettings(for profile: UInt8? = nil) -> [String: SettingValue] {
        if let profile { return profiles[profile]?.resolvedSettings ?? [:] }
        return settings.mapValues(SettingValue.uint8).merging(dynamicSettings) { _, value in value }
    }

    private enum CodingKeys: String, CodingKey {
        case serial, dirtyRAM, lighting, mappings, settings, interruptedOledSlots, oledFrameCounts, oledReceipts
        case oledSlotTimings, oledSlotCalibrations, interruptedOledReceipts
        case verification, profiles, lastConfirmedProfile, dynamicSettings, macros, socdPairs
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        serial = try values.decode(String.self, forKey: .serial)
        dirtyRAM = try values.decodeIfPresent(Bool.self, forKey: .dirtyRAM) ?? false
        lighting = try values.decodeIfPresent(LightingEffect.self, forKey: .lighting)
        mappings = try values.decodeIfPresent([FirmwareMapping].self, forKey: .mappings) ?? []
        settings = try values.decodeIfPresent([String: UInt8].self, forKey: .settings) ?? [:]
        dynamicSettings = try values.decodeIfPresent([String: SettingValue].self, forKey: .dynamicSettings) ?? [:]
        macros = try values.decodeIfPresent([MacroDefinition].self, forKey: .macros) ?? []
        socdPairs = try values.decodeIfPresent([SOCDPair].self, forKey: .socdPairs) ?? []
        interruptedOledSlots = try values.decodeIfPresent(Set<String>.self, forKey: .interruptedOledSlots)
        interruptedOledReceipts = try values.decodeIfPresent([String: OledUploadReceipt].self, forKey: .interruptedOledReceipts) ?? [:]
        oledReceipts = try values.decodeIfPresent([String: OledUploadReceipt].self, forKey: .oledReceipts) ?? [:]
        oledFrameCounts = try values.decodeIfPresent([String: Int].self, forKey: .oledFrameCounts) ?? [:]
        oledSlotTimings = try values.decodeIfPresent([String: OledSlotUploadTiming].self, forKey: .oledSlotTimings) ?? [:]
        oledSlotCalibrations = try values.decodeIfPresent([String: DisplaySlotCalibration].self, forKey: .oledSlotCalibrations) ?? [:]
        verification = try values.decodeIfPresent([String: [String: FirmwareVerification]].self, forKey: .verification) ?? [:]
        profiles = try values.decodeIfPresent([UInt8: ProfileMirror].self, forKey: .profiles) ?? [:]
        lastConfirmedProfile = try values.decodeIfPresent(UInt8.self, forKey: .lastConfirmedProfile)
    }
}

public enum StateError: Error, Equatable {
    case invalidSerial
    case invalidRecord
    case leaseInUse
    case unidentifiedDevice
    case profileConflict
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
    private struct Assignment: Codable {
        let templateID: String
        let vid: UInt16
        let pid: UInt16
        let id: UUID
        var locationHint: UInt32?

        var key: DeviceStorageKey {
            let profile = DeviceStorageKey.userAssigned(id)
            return .init(canonicalID: profile.canonicalID, confidence: .userAssigned,
                         displayLabel: profile.displayLabel, locationHint: locationHint)
        }

        func matches(_ template: String, _ vendor: UInt16, _ product: UInt16) -> Bool {
            templateID == template && vid == vendor && pid == product
        }
    }

    public let directory: URL

    public init(directory: URL = TemplateRegistry.applicationSupport.appendingPathComponent("devices", isDirectory: true)) {
        self.directory = directory
    }

    // A v1 serial may itself be "assigned-devices". Keep the index outside the serial namespace.
    private var assignmentsURL: URL {
        directory.appendingPathComponent("bindings", isDirectory: true).appendingPathComponent("assigned-devices.json")
    }

    private func assignments() throws -> [Assignment] {
        do {
            return try JSONDecoder().decode([Assignment].self, from: Data(contentsOf: assignmentsURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    /// Candidates for an explicit user choice when a keyboard has moved to another port.
    public func localProfiles(templateID: String, vid: UInt16, pid: UInt16) throws -> [DeviceStorageKey] {
        try assignments().filter { $0.matches(templateID, vid, pid) }.map(\.key)
    }

    /// Only called after a user confirms a binding. Use localProfiles for read-only discovery.
    /// A new device at a previously bound port can explicitly start a separate profile.
    public func assignLocalProfile(templateID: String, vid: UInt16, pid: UInt16, locationID: UInt32?,
                                   reusing selected: DeviceStorageKey? = nil, createNew: Bool = false) throws -> DeviceStorageKey {
        guard !templateID.isEmpty, selected == nil || !createNew else { throw StateError.invalidRecord }
        try FileManager.default.createDirectory(at: assignmentsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = try lockedFile(assignmentsURL.deletingPathExtension().appendingPathExtension("guard"), nonblocking: false)
        defer { close(fd) }
        var records = try assignments()
        let hint = locationID == 0 ? nil : locationID
        let matching = records.indices.filter { records[$0].matches(templateID, vid, pid) }
        let atPort = matching.filter { hint != nil && records[$0].locationHint == hint }
        guard atPort.count <= 1 else { throw StateError.profileConflict }
        let index: Int
        if let selected {
            guard let found = matching.first(where: { records[$0].key == selected }),
                  atPort.isEmpty || atPort.first == found else { throw StateError.profileConflict }
            index = found
            records[index].locationHint = hint
        } else if let existing = atPort.first, !createNew {
            // Two identical keyboards may have traded ports. Require an explicit profile in that case.
            guard matching.count == 1 else { throw StateError.profileConflict }
            return records[existing].key
        } else {
            if let existing = atPort.first { records[existing].locationHint = nil }
            index = records.count
            records.append(Assignment(templateID: templateID, vid: vid, pid: pid, id: UUID(), locationHint: hint))
        }
        try JSONEncoder().encode(records).write(to: assignmentsURL, options: .atomic)
        return records[index].key
    }

    public func load(serial: String) throws -> DeviceMirror {
        try load(key: .hardwareSerial(serial))
    }

    public func load(key: DeviceStorageKey) throws -> DeviceMirror {
        if key.confidence == .readOnlyUnidentified { return DeviceMirror(serial: key.canonicalID) }
        return try read(key.canonicalID, at: recordURL(key))
    }

    @discardableResult
    public func update(serial: String, _ change: @Sendable (inout DeviceMirror) -> Void) throws -> DeviceMirror {
        try update(key: .hardwareSerial(serial), change)
    }

    @discardableResult
    public func update(key: DeviceStorageKey, _ change: @Sendable (inout DeviceMirror) -> Void) throws -> DeviceMirror {
        let serial = key.canonicalID
        let record = try recordURL(key)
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
        try recordVerification(key: .hardwareSerial(serial), firmware: firmware, operation: operation, result: result)
    }

    public func recordVerification(key: DeviceStorageKey, firmware: String, operation: String,
                                   result: FirmwareVerification) throws {
        try update(key: key) { $0.verification[firmware, default: [:]][operation] = result }
    }

    /// The marker is written before entering direct mode. The guard remains held until the claim dies.
    public func claimDirectLease(serial: String, onlyIfStale: Bool = false) throws -> DirectLeaseClaim? {
        try claimDirectLease(key: .hardwareSerial(serial), onlyIfStale: onlyIfStale)
    }

    public func claimDirectLease(key: DeviceStorageKey, onlyIfStale: Bool = false) throws -> DirectLeaseClaim? {
        let name = try safeName(key)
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

    private func recordURL(_ key: DeviceStorageKey) throws -> URL {
        try directory.appendingPathComponent(safeName(key), isDirectory: false).appendingPathExtension("json")
    }

    private func safeName(_ key: DeviceStorageKey) throws -> String {
        guard key.confidence != .readOnlyUnidentified else { throw StateError.unidentifiedDevice }
        let serial = key.canonicalID
        guard !serial.isEmpty else { throw StateError.invalidSerial }
        if key.confidence != .hardwareSerial {
            // '@' is escaped by the legacy serial codec. Hashing also preserves case on APFS.
            let digest = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
            return "@\(key.confidence.rawValue)-\(digest)"
        }
        guard serial.utf8.count <= 80 else { throw StateError.invalidSerial }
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
