import Foundation
import IOKit.hid
import KeyboardKit

public struct HidutilMapping: Codable, Sendable, Equatable {
    public let sourceUsage: UInt16
    public let destinationUsage: UInt16

    public init(sourceUsage: UInt16, destinationUsage: UInt16) {
        self.sourceUsage = sourceUsage
        self.destinationUsage = destinationUsage
    }
}

public struct HidutilTarget: Codable, Sendable, Equatable {
    public let vendorID: UInt16
    public let productID: UInt16
    public let locationID: UInt32?

    public init(vendorID: UInt16, productID: UInt16, locationID: UInt32? = nil) {
        self.vendorID = vendorID
        self.productID = productID
        self.locationID = locationID == 0 ? nil : locationID
    }

    public func matchesDevice(_ other: HidutilTarget) -> Bool {
        vendorID == other.vendorID && productID == other.productID
    }

    public init(identity: DeviceIdentity) {
        self.init(vendorID: identity.vid, productID: identity.transportProductID ?? identity.pid,
                  locationID: identity.locationID)
    }
}

public struct DeviceHidutilRules: Codable, Sendable, Equatable {
    public var target: HidutilTarget
    public var mappings: [HidutilMapping]

    public init(target: HidutilTarget, mappings: [HidutilMapping]) {
        self.target = target
        self.mappings = mappings
    }
}

public enum HidutilError: Error, LocalizedError {
    case invalidTarget, unsafeTarget, invalidMappings, commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidTarget: "键盘缺少有效的设备标识"
        case .unsafeTarget: "无法唯一确认外接键盘，未应用改键"
        case .invalidMappings: "HID 改键包含无效或重复的按键"
        case let .commandFailed(reason): "hidutil 执行失败 · \(reason)"
        }
    }
}

public struct HidutilRemapper: Sendable {
    public init() {}

    public static func matchingJSON(for target: HidutilTarget) throws -> String {
        guard target.vendorID != 0, target.productID != 0 else { throw HidutilError.invalidTarget }
        var match: [String: UInt32] = ["VendorID": UInt32(target.vendorID), "ProductID": UInt32(target.productID),
                                       "PrimaryUsagePage": 1, "PrimaryUsage": 6]
        if let location = target.locationID { match["LocationID"] = location }
        return try json(match)
    }

    // Preserve consumer-page and vendor-defined usages owned by other tools verbatim.
    typealias Table = [UInt64: UInt64]
    private static let page = UInt64(7) << 32
    private static let src = "HIDKeyboardModifierMappingSrc"
    private static let dst = "HIDKeyboardModifierMappingDst"

    static func merged(_ current: Table, replacing managed: [HidutilMapping], with mappings: [HidutilMapping]) throws -> Table {
        guard Set(mappings.map(\.sourceUsage)).count == mappings.count,
              mappings.allSatisfy({ $0.sourceUsage > 0 && $0.destinationUsage > 0 }) else {
            throw HidutilError.invalidMappings
        }
        var result = current
        for item in managed {
            let source = page | UInt64(item.sourceUsage)
            // Another tool may have reassigned this source since our last write.
            if result[source] == page | UInt64(item.destinationUsage) { result[source] = nil }
        }
        for item in mappings { result[page | UInt64(item.sourceUsage)] = page | UInt64(item.destinationUsage) }
        return result
    }

    private static func payload(_ table: Table) throws -> String {
        try json(["UserKeyMapping": table.sorted { $0.key < $1.key }.map { [src: $0.key, dst: $0.value] }])
    }

    public static func mappingsJSON(_ mappings: [HidutilMapping]) throws -> String {
        try payload(merged([:], replacing: [], with: mappings))
    }

    private static func keyboardMappings(_ table: Table) -> [HidutilMapping] {
        table.compactMap { key, value in
            guard key >> 32 == 7, value >> 32 == 7,
                  let source = UInt16(exactly: key - page), let destination = UInt16(exactly: value - page) else { return nil }
            return HidutilMapping(sourceUsage: source, destinationUsage: destination)
        }.sorted { $0.sourceUsage < $1.sourceUsage }
    }

    private static func read(_ match: String) throws -> Table {
        guard let table = parse(try property(match, "--get", "UserKeyMapping")) else {
            throw HidutilError.commandFailed("无法确认当前系统映射")
        }
        return table
    }

    public func readback(_ target: HidutilTarget) async throws -> [HidutilMapping] {
        try await Self.perform("hidutil.readback", target: target) { verified in
            let table = try Self.read(Self.matchingJSON(for: verified))
            guard try Self.verifyExternal(verified) == verified else { throw HidutilError.unsafeTarget }
            return Self.keyboardMappings(table)
        }
    }

    @discardableResult
    public func apply(_ mappings: [HidutilMapping], to target: HidutilTarget,
                      replacing managed: [HidutilMapping] = []) async throws -> [HidutilMapping] {
        try await Self.perform("hidutil.apply", target: target, requested: mappings.count) { verified in
            let match = try Self.matchingJSON(for: verified)
            let current = try Self.read(match)
            let expected = try Self.merged(current, replacing: managed, with: mappings)
            if expected != current {
                guard try Self.verifyExternal(verified) == verified else { throw HidutilError.unsafeTarget }
                _ = try Self.property(match, "--set", Self.payload(expected))
            }
            guard try Self.read(match) == expected, try Self.verifyExternal(verified) == verified else {
                throw HidutilError.commandFailed("当前键盘的映射回读不一致")
            }
            return Self.keyboardMappings(expected)
        }
    }

    private static func perform(
        _ event: String, target: HidutilTarget, requested: Int? = nil,
        operation: @escaping @Sendable (HidutilTarget) throws -> [HidutilMapping]
    ) async throws -> [HidutilMapping] {
        try await Task.detached {
            var fields = ["vid": String(target.vendorID), "pid": String(target.productID)]
            fields["locationID"] = target.locationID.map { String($0) }
            fields["requestedCount"] = requested.map { String($0) }
            do {
                let verified = try Self.verifyExternal(target)
                fields["locationID"] = verified.locationID.map { String($0) }
                let mappings = try operation(verified)
                fields["mappingCount"] = String(mappings.count)
                StudioLogger.shared.log(event, fields)
                return mappings
            } catch {
                // Command output may contain device details or individual mappings.
                fields["error"] = switch error {
                case HidutilError.invalidTarget: "invalidTarget"
                case HidutilError.unsafeTarget: "unsafeTarget"
                case HidutilError.invalidMappings: "invalidMappings"
                case HidutilError.commandFailed: "commandFailed"
                default: String(describing: type(of: error))
                }
                StudioLogger.shared.log(event + "Failed", fields)
                throw error
            }
        }.value
    }

    private static func property(_ match: String, _ operation: String, _ value: String) throws -> Data {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        command.arguments = ["property", "--matching", match, operation, value]
        let output = Pipe()
        command.standardOutput = output
        command.standardError = output
        try command.run()
        let timeout = DispatchWorkItem {
            if command.isRunning { kill(command.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        if command.terminationReason == .uncaughtSignal {
            throw HidutilError.commandFailed("操作超时或进程被终止")
        }
        guard command.terminationStatus == 0 else {
            throw HidutilError.commandFailed(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }

    // hidutil prints an OpenStep property list, sometimes prefixed by a service ID.
    static func matchesReadback(_ data: Data, mappings: [HidutilMapping]) -> Bool {
        guard let expected = try? merged([:], replacing: [], with: mappings) else { return false }
        return parse(data) == expected
    }

    static func parse(_ data: Data) -> Table? {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if ["", "(null)", "()", "{}", "[]"].contains(text) { return [:] }
        func number(_ value: Any?) -> UInt64? {
            if let n = value as? NSNumber { return n.uint64Value }
            guard let s = value as? String else { return nil }
            return s.lowercased().hasPrefix("0x") ? UInt64(s.dropFirst(2), radix: 16) : UInt64(s)
        }
        func table(_ rows: [[String: Any]]) -> Table? {
            var actual: Table = [:]
            for row in rows {
                guard let source = number(row[src]), let target = number(row[dst]),
                      actual.updateValue(target, forKey: source) == nil else { return nil }
            }
            return actual
        }
        if let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] { return table(rows) }
        var remaining = text[...]
        var result: Table?
        while let start = remaining.firstIndex(of: "("), let end = remaining[start...].firstIndex(of: ")") {
            let value = remaining[start...end]
            let parsed: Table
            if value == "(null)" { parsed = [:] }
            else {
                guard let rows = try? PropertyListSerialization.propertyList(from: Data(value.utf8), format: nil)
                        as? [[String: Any]], let entries = table(rows) else { return nil }
                parsed = entries
            }
            guard result == nil || result == parsed else { return nil }
            result = parsed
            remaining = remaining[remaining.index(after: end)...]
        }
        return remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result : nil
    }

    private static func verifyExternal(_ target: HidutilTarget) throws -> HidutilTarget {
        _ = try matchingJSON(for: target)
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        var match = [kIOHIDVendorIDKey as String: Int(target.vendorID), kIOHIDProductIDKey as String: Int(target.productID),
                     kIOHIDPrimaryUsagePageKey as String: 1, kIOHIDPrimaryUsageKey as String: 6]
        if let locationID = target.locationID { match[kIOHIDLocationIDKey as String] = Int(locationID) }
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        guard !devices.isEmpty else { throw HidutilError.unsafeTarget }
        var locations = Set<UInt32>()
        for device in devices {
            let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String
            let builtIn = IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? NSNumber
            guard builtIn?.boolValue != true, let transport,
                  ["USB", "Bluetooth", "Bluetooth Low Energy"].contains(transport) else { throw HidutilError.unsafeTarget }
            if let location = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber,
               location.uint32Value != 0 {
                locations.insert(location.uint32Value)
            } else {
                throw HidutilError.unsafeTarget
            }
        }
        // A composite USB keyboard may expose multiple standard keyboard interfaces at one location.
        guard locations.count == 1, let location = locations.first,
              target.locationID == nil || target.locationID == location else { throw HidutilError.unsafeTarget }
        return HidutilTarget(vendorID: target.vendorID, productID: target.productID,
                             locationID: location)
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
