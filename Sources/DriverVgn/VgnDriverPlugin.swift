import HIDTransport
import KeyboardKit
import StateStore

/// DriverRegistry supplies the KeyboardDriverPlugin conformance so this target
/// has no dependency on the registry or the demo driver.
public struct VgnDriverPlugin: Sendable {
    public let driverID = VgnDevice.driverID
    public let commandTable: VgnCommandTable

    public init(commandTable: VgnCommandTable = VgnWireProfile.v98ProV4) {
        self.commandTable = commandTable
    }

    public func validate(template: KeyboardTemplate) throws {
        try VgnFramePolicy.validate(template: template)
    }

    public func verifyPolicy(for template: KeyboardTemplate) throws -> Int? {
        try VgnFramePolicy.verify(template: template, commandTable: commandTable)
    }

    public func connect(template: KeyboardTemplate, rule: DeviceMatchRule, transport: any HIDTransport,
                        store: StateStore = StateStore(), usbSerial: String? = nil,
                        locationID: UInt32? = nil, storageKey: DeviceStorageKey? = nil) throws -> VgnDevice {
        try VgnDevice(template: template, rule: rule, transport: transport, commandTable: commandTable,
                      store: store, usbSerial: usbSerial, locationID: locationID, storageKey: storageKey)
    }
}
