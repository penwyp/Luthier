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

    public static func mappingsJSON(_ mappings: [HidutilMapping]) throws -> String {
        let keyboardPage = UInt64(7) << 32
        guard Set(mappings.map(\.sourceUsage)).count == mappings.count,
              mappings.allSatisfy({ $0.sourceUsage > 0 && $0.destinationUsage > 0 }) else {
            throw HidutilError.invalidMappings
        }
        return try json(["UserKeyMapping": mappings.map {
            ["HIDKeyboardModifierMappingSrc": keyboardPage | UInt64($0.sourceUsage),
             "HIDKeyboardModifierMappingDst": keyboardPage | UInt64($0.destinationUsage)]
        }])
    }

    public func apply(_ mappings: [HidutilMapping], to target: HidutilTarget) async throws {
        _ = try Self.matchingJSON(for: target)
        let payload = try Self.mappingsJSON(mappings)
        try await Task.detached {
            // Refuse a match shared with an internal keyboard or another physical keyboard.
            let verified = try Self.verifyExternal(target)
            let match = try Self.matchingJSON(for: verified)
            _ = try Self.property(match, "--set", payload)
            let data = try Self.property(match, "--get", "UserKeyMapping")
            guard try Self.verifyExternal(verified) == verified, Self.matchesReadback(data, mappings: mappings) else {
                throw HidutilError.commandFailed("当前键盘的映射回读不一致")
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
        let data = output.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else {
            throw HidutilError.commandFailed(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }

    // hidutil prints an OpenStep property list, sometimes prefixed by a service ID.
    static func matchesReadback(_ data: Data, mappings: [HidutilMapping]) -> Bool {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let page = UInt64(7) << 32
        let expected = Dictionary(uniqueKeysWithValues: mappings.map {
            (page | UInt64($0.sourceUsage), page | UInt64($0.destinationUsage))
        })
        func number(_ value: Any?) -> UInt64? {
            if let n = value as? NSNumber { return n.uint64Value }
            guard let s = value as? String else { return nil }
            return s.lowercased().hasPrefix("0x") ? UInt64(s.dropFirst(2), radix: 16) : UInt64(s)
        }
        func matches(_ rows: [[String: Any]]) -> Bool {
            var actual: [UInt64: UInt64] = [:]
            for row in rows {
                guard let source = number(row["HIDKeyboardModifierMappingSrc"]),
                      let target = number(row["HIDKeyboardModifierMappingDst"]),
                      actual.updateValue(target, forKey: source) == nil else { return false }
            }
            return actual == expected
        }
        if let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] { return matches(rows) }
        var remaining = text[...]
        var found = false
        while let start = remaining.firstIndex(of: "("), let end = remaining[start...].firstIndex(of: ")") {
            let value = remaining[start...end]
            if value == "(null)" {
                guard expected.isEmpty else { return false }
            } else {
                guard let rows = try? PropertyListSerialization.propertyList(from: Data(value.utf8), format: nil)
                        as? [[String: Any]], matches(rows) else { return false }
            }
            found = true
            remaining = remaining[remaining.index(after: end)...]
        }
        return found && remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func verifyExternal(_ target: HidutilTarget) throws -> HidutilTarget {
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
            } else if devices.count != 1 {
                throw HidutilError.unsafeTarget
            }
        }
        // A composite USB keyboard may expose multiple standard keyboard interfaces at one location.
        guard locations.count <= 1 else { throw HidutilError.unsafeTarget }
        return HidutilTarget(vendorID: target.vendorID, productID: target.productID,
                             locationID: target.locationID ?? locations.first)
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
