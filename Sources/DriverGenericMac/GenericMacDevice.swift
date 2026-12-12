import IOKit.hid
import Foundation
import KeyboardKit

/// An ordinary macOS keyboard. System remapping uses its identity and layout.
public struct GenericMacDevice: KeyboardDevice {
    public static let driverID = "generic.mac.v1"
    public let template: KeyboardTemplate
    public let identity: DeviceIdentity

    public init(template: KeyboardTemplate, identity: DeviceIdentity) throws {
        try TemplateValidator.validate(template)
        guard template.driver == Self.driverID, template.capabilities.enabledNames.isEmpty,
              template.capabilities.profileCount == 0, template.oled == nil, template.layout.resolvedKnobs.isEmpty else {
            throw TemplateError.invalid("Generic Mac keyboards cannot advertise vendor capabilities")
        }
        self.template = template
        self.identity = identity
    }

    public func readStatus() async throws -> DeviceStatus { DeviceStatus() }
    public func capability<C>(_ type: C.Type) -> C? { nil }

    // A failed vendor handshake must not turn a known shared receiver into an
    // ordinary wired keyboard eligible for system remapping.
    package static func connection(transport: String, vid: UInt16, pid: UInt16, rules: [DeviceMatchRule]) -> DeviceLink {
        if transport.hasPrefix("Bluetooth") { return .bluetooth }
        let shared = transport == "USB" && rules.contains {
            $0.vid == vid && $0.pid == pid && $0.resolvedReceiverTopology == .sharedMultiDevice
        }
        return shared ? .receiver : .wired
    }

    public static func discover(template: KeyboardTemplate, link: DeviceLink?,
                                knownRules: [DeviceMatchRule] = []) throws -> [GenericMacDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching = [
            kIOHIDDeviceUsagePageKey as String: 1,
            kIOHIDDeviceUsageKey as String: 6,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        // Discovery reads registry properties, so it does not open input-report access.
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        var result: [GenericMacDevice] = []
        for device in devices {
            func number(_ key: String) -> UInt16 {
                (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.uint16Value ?? 0
            }
            func string(_ key: String) -> String? {
                IOHIDDeviceGetProperty(device, key as CFString) as? String
            }
            let transport = string(kIOHIDTransportKey) ?? ""
            // Virtual keyboards must never act as a fallback for a physical keyboard.
            guard ["USB", "Bluetooth", "Bluetooth Low Energy", "SPI", "I2C", "FIFO", "Serial"].contains(transport) else { continue }
            let vid = number(kIOHIDVendorIDKey)
            let pid = number(kIOHIDProductIDKey)
            let connection = Self.connection(transport: transport, vid: vid, pid: pid, rules: knownRules)
            let shared = connection == .receiver
            guard link == nil || link == connection else { continue }
            let serial = string(kIOHIDSerialNumberKey)
            let location = (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber)?.uint32Value
            let builtIn = number(kIOHIDBuiltInKey) != 0 || !["USB", "Bluetooth", "Bluetooth Low Energy"].contains(transport)
            let identity = DeviceIdentity(link: connection, vid: vid, pid: pid, serial: shared ? nil : serial,
                                          transportSerial: shared ? serial : nil, transportProductID: shared ? pid : nil,
                                          locationID: location == 0 ? nil : location, isBuiltIn: builtIn,
                                          receiverTopology: shared ? .sharedMultiDevice : nil)
            guard !result.contains(where: { $0.identity == identity }) else { continue }
            var resolved = template
            if let name = string(kIOHIDProductKey), !name.isEmpty { resolved.model = name }
            result.append(try GenericMacDevice(template: resolved, identity: identity))
        }
        return result.sorted { ($0.template.model, $0.identity.locationID ?? 0) < ($1.template.model, $1.identity.locationID ?? 0) }
    }
}
