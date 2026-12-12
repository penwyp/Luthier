import DriverGenericMac
import DriverASUSRog
import DriverSimulated
import DriverVgn
import HIDTransport
import KeyboardKit
import Foundation
import StateStore

public enum DriverRegistryError: Error, CustomStringConvertible {
    case unknownTemplate(String)
    case noHardware([String])
    case noDemoTemplate

    public var description: String {
        switch self {
        case let .unknownTemplate(id): "Unknown template \(id)"
        case let .noHardware(failures):
            failures.isEmpty ? "No compatible keyboard connected" : failures.joined(separator: "\n")
        case .noDemoTemplate: "No templates available for demo"
        }
    }
}

/// A vendor plugin owns its endpoint restrictions, connection handshake and offline policy tests.
public protocol KeyboardDriverPlugin: Sendable {
    var driverID: String { get }
    var isProtocolVerificationPending: Bool { get }
    func makeSimulated(template: KeyboardTemplate) throws -> SimulatedDevice
    func makeSimulated(template: KeyboardTemplate, keymapFlashURL: URL) throws -> SimulatedDevice
    func discover(template: KeyboardTemplate, rule: DeviceMatchRule, store: StateStore) async throws -> DriverRegistry.Discovery
    func verifyPolicy(for template: KeyboardTemplate) throws -> Int?
    func validate(template: KeyboardTemplate) throws
}

public extension KeyboardDriverPlugin {
    var isProtocolVerificationPending: Bool { false }

    func makeSimulated(template: KeyboardTemplate) throws -> SimulatedDevice {
        try SimulatedDevice(template: template)
    }
    func makeSimulated(template: KeyboardTemplate, keymapFlashURL: URL) throws -> SimulatedDevice {
        try SimulatedDevice(template: template, keymapFlashURL: keymapFlashURL)
    }
    func validate(template: KeyboardTemplate) throws { try TemplateValidator.validate(template) }
}

public struct RogDriverPlugin: KeyboardDriverPlugin {
    public let driverID = RogDevice.driverID
    public init() {}

    public func makeSimulated(template: KeyboardTemplate) throws -> SimulatedDevice {
        try SimulatedDevice(template: template, directLightingProfile: RogDevice.lightingProfile)
    }

    public func makeSimulated(template: KeyboardTemplate, keymapFlashURL: URL) throws -> SimulatedDevice {
        try SimulatedDevice(template: template, directLightingProfile: RogDevice.lightingProfile, keymapFlashURL: keymapFlashURL)
    }

    public func validate(template: KeyboardTemplate) throws { try RogFramePolicy.validate(template: template) }

    public func verifyPolicy(for template: KeyboardTemplate) throws -> Int? {
        try RogFramePolicy.verify(template: template)
    }

    public func discover(template: KeyboardTemplate, rule: DeviceMatchRule,
                         store: StateStore) async throws -> DriverRegistry.Discovery {
        #if os(macOS)
        var result = DriverRegistry.Discovery()
        for transport in try IOKitTransport.discover(template: template, rule: rule,
                                                    policy: RogFramePolicy.make(template: template),
                                                    classifier: RogResponseClassifier(),
                                                    validateEndpoints: { RogFramePolicy.accepts(template: template, rule: $0) }) {
            do {
                let device = try await RogDevice.connect(template: template, rule: rule, transport: transport,
                                                         store: store, usbSerial: transport.usbSerial, hasEvents: transport.hasEvents,
                                                         locationID: transport.locationID)
                result.devices.append(device)
            } catch TransportError.missingEndpoint(.receiver) {
                // An Omni receiver may be paired with a different template.
                continue
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.failures.append("\(template.model) (\(rule.link.rawValue)): \(error)")
            }
        }
        return result
        #else
        return DriverRegistry.Discovery()
        #endif
    }
}

extension VgnDriverPlugin: KeyboardDriverPlugin {
    public var isProtocolVerificationPending: Bool {
        if case .pendingCapture = commandTable.verificationState { return true }
        return false
    }

    public func discover(template: KeyboardTemplate, rule: DeviceMatchRule,
                         store: StateStore) async throws -> DriverRegistry.Discovery {
        try validate(template: template)
        guard template.matches.contains(rule) else { throw TransportError.invalidTemplate }
        // All current VGN rules are sentinels. Even an injected fixture must
        // never enumerate, open or claim a physical HID interface.
        return .init()
    }
}

public struct DriverRegistry: Sendable {
    public struct Discovery: Sendable {
        public var devices: [any KeyboardDevice]
        public var failures: [String]

        public init(devices: [any KeyboardDevice] = [], failures: [String] = []) {
            self.devices = devices
            self.failures = failures
        }
    }

    public let templates: TemplateRegistry
    private let store: StateStore
    private let plugins: [String: any KeyboardDriverPlugin]

    public init(templates: TemplateRegistry = TemplateRegistry(), store: StateStore = StateStore(),
                plugins: [any KeyboardDriverPlugin] = [RogDriverPlugin(), VgnDriverPlugin()]) {
        self.templates = templates
        self.store = store
        self.plugins = Dictionary(plugins.map { ($0.driverID, $0) }, uniquingKeysWith: { _, last in last })
    }

    #if os(macOS)
    public func monitorDevices() -> HIDDeviceMonitor { HIDDeviceMonitor() }
    #endif

    public var driverIDs: [String] {
        Set(plugins.keys).union([SimulatedDevice.driverID, GenericMacDevice.driverID]).sorted()
    }

    public func demoTemplates() throws -> [KeyboardTemplate] {
        try demoTemplates(in: templates.load().templates)
    }

    package func demoTemplates(in templates: [KeyboardTemplate]) -> [KeyboardTemplate] {
        let all = templates.filter { $0.driver != GenericMacDevice.driverID }
        let flagship = all.first { $0.oled != nil && $0.capabilities.perKeyDirect }?.id
        return all.sorted {
            ($0.id == flagship ? 0 : 1, $0.vendor, $0.model, $0.id) <
                ($1.id == flagship ? 0 : 1, $1.vendor, $1.model, $1.id)
        }
    }

    public func verifyPolicy(for template: KeyboardTemplate) throws -> Int? {
        guard let plugin = plugins[template.driver] else { return nil }
        try plugin.validate(template: template)
        return try plugin.verifyPolicy(for: template)
    }

    public func verifyAllPolicies() throws -> [String: Int] {
        let snapshot = try templates.load()
        guard snapshot.issues.isEmpty else { throw TemplateError.invalid(snapshot.issues.joined(separator: "\n")) }
        var checks: [String: Int] = [:]
        for template in snapshot.templates {
            checks[template.id] = try verifyPolicy(for: template)
        }
        return checks
    }

    public func demo(templateID: String? = nil) throws -> any KeyboardDevice {
        let templates = try demoTemplates()
        if let templateID {
            guard let selected = templates.first(where: { $0.id == templateID }) else {
                throw DriverRegistryError.unknownTemplate(templateID)
            }
            return try demo(template: selected)
        }
        guard let first = templates.first else { throw DriverRegistryError.noDemoTemplate }
        return try demo(template: first)
    }

    /// Reuse the picker snapshot instead of rescanning the template tree for every choice.
    public func demo(template: KeyboardTemplate, keymapFlashURL: URL? = nil) throws -> any KeyboardDevice {
        guard template.driver != GenericMacDevice.driverID else { throw DriverRegistryError.noDemoTemplate }
        if let keymapFlashURL {
            return try plugins[template.driver]?.makeSimulated(template: template, keymapFlashURL: keymapFlashURL)
                ?? SimulatedDevice(template: template, keymapFlashURL: keymapFlashURL)
        }
        return try plugins[template.driver]?.makeSimulated(template: template) ?? SimulatedDevice(template: template)
    }

    package enum ProtocolSupport { case system, pending, supported, simulation }

    package func support(for template: KeyboardTemplate) -> ProtocolSupport {
        if template.driver == GenericMacDevice.driverID { return .system }
        guard let plugin = plugins[template.driver] else { return .simulation }
        return plugin.isProtocolVerificationPending ? .pending : .supported
    }

    /// Listing keyboards from demo mode must never open a vendor connection.
    package func systemKeyboards(in templates: [KeyboardTemplate]) throws -> [any KeyboardDevice] {
        guard let reference = templates.first(where: { $0.driver == GenericMacDevice.driverID }) else { return [] }
        return try GenericMacDevice.discover(template: reference, link: nil, knownRules: templates.flatMap(\.matches))
    }

    public func discover(link: DeviceLink? = nil, includeGeneric: Bool = true) async throws -> Discovery {
        let snapshot = try templates.load()
        var devices: [any KeyboardDevice] = []
        var failures = snapshot.issues
        var candidates: [(KeyboardTemplate, any KeyboardDriverPlugin)] = []
        for template in snapshot.templates {
            guard let plugin = plugins[template.driver] else { continue }
            do {
                try plugin.validate(template: template)
                candidates.append((template, plugin))
            } catch {
                failures.append("\(template.model): \(error)")
            }
        }
        for connection in [DeviceLink.wired, .receiver, .bluetooth] where link == nil || link == connection {
            for (template, plugin) in candidates {
                for rule in template.matches where rule.link == connection {
                    try Task.checkCancellation()
                    do {
                        let result = try await plugin.discover(template: template, rule: rule, store: store)
                        failures += result.failures
                        for device in result.devices {
                            guard !devices.contains(where: {
                                $0.identity.vid == device.identity.vid && $0.template.id == device.template.id &&
                                    device.identity.serial != nil && $0.identity.serial == device.identity.serial
                            }) else { continue }
                            devices.append(device)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failures.append("\(template.model) (\(connection.rawValue)): \(error)")
                    }
                }
            }
        }
        if includeGeneric, let reference = snapshot.templates.first(where: { $0.driver == GenericMacDevice.driverID }) {
            let known = devices.map(\.identity)
            let rules = candidates.flatMap { $0.0.matches }
            let generic = try GenericMacDevice.discover(template: reference, link: link, knownRules: rules)
            for keyboard in generic where !known.contains(where: {
                $0.vid == keyboard.identity.vid && ($0.transportProductID ?? $0.pid) == keyboard.identity.pid &&
                    ($0.locationID == nil || keyboard.identity.locationID == nil || $0.locationID == keyboard.identity.locationID)
            }) {
                devices.append(keyboard)
            }
        }
        return Discovery(devices: devices, failures: failures)
    }

    public func preferredHardware(link: DeviceLink? = nil) async throws -> any KeyboardDevice {
        var failures: [String] = []
        for connection in link.map({ [$0] }) ?? [.wired, .receiver, .bluetooth] {
            let result = try await discover(link: connection, includeGeneric: false)
            if let device = result.devices.first { return device }
            failures += result.failures
        }
        if let fallback = try await discover(link: link).devices.first { return fallback }
        throw DriverRegistryError.noHardware(failures)
    }
}
