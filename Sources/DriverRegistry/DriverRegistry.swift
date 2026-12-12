import DriverGenericMac
import DriverASUSRog
import DriverSimulated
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

public struct DriverRegistry: Sendable {
    private struct Factory: Sendable {
        let discover: (@Sendable (KeyboardTemplate, DeviceMatchRule, StateStore) async throws -> Discovery)?
        let demo: (@Sendable (KeyboardTemplate) throws -> any KeyboardDevice)?
    }

    private static let factories: [String: Factory] = [
        RogDevice.driverID: Factory(discover: discoverRog, demo: nil),
        SimulatedDevice.driverID: Factory(discover: nil, demo: { try SimulatedDevice(template: $0) }),
    ]

    public struct Discovery: Sendable {
        public var devices: [any KeyboardDevice]
        public var failures: [String]
    }

    public let templates: TemplateRegistry
    private let store: StateStore

    public init(templates: TemplateRegistry = TemplateRegistry(), store: StateStore = StateStore()) {
        self.templates = templates
        self.store = store
    }

    #if os(macOS)
    public func monitorDevices() -> HIDDeviceMonitor { HIDDeviceMonitor() }
    #endif

    public var driverIDs: [String] { (Array(Self.factories.keys) + [GenericMacDevice.driverID]).sorted() }

    public func demoTemplates() throws -> [KeyboardTemplate] {
        let all = try templates.load().templates
        let flagship = all.first { $0.oled != nil && $0.capabilities.perKeyDirect }
        return (flagship.map { [$0] } ?? []) + all.filter { $0.driver == SimulatedDevice.driverID }
    }

    public func verifyPolicy(for template: KeyboardTemplate) throws -> Int? {
        guard template.driver == RogDevice.driverID else { return nil }
        return try RogFramePolicy.verify(template: template)
    }

    public func demo(templateID: String? = nil) throws -> any KeyboardDevice {
        let templates = try templates.load().templates.filter { $0.driver != GenericMacDevice.driverID }
        let template: KeyboardTemplate
        if let templateID {
            guard let selected = templates.first(where: { $0.id == templateID }) else {
                throw DriverRegistryError.unknownTemplate(templateID)
            }
            template = selected
        } else {
            guard let selected = templates.first(where: { $0.oled != nil }) ?? templates.first else {
                throw DriverRegistryError.noDemoTemplate
            }
            template = selected
        }
        guard let create = Self.factories[SimulatedDevice.driverID]?.demo else { throw DriverRegistryError.noDemoTemplate }
        return try create(template)
    }

    public func discover(link: DeviceLink? = nil, includeGeneric: Bool = true) async throws -> Discovery {
        let snapshot = try templates.load()
        var devices: [any KeyboardDevice] = []
        var failures = snapshot.issues
        for connection in [DeviceLink.wired, .receiver, .bluetooth] where link == nil || link == connection {
            for template in snapshot.templates {
                guard let discover = Self.factories[template.driver]?.discover else { continue }
                for rule in template.matches where rule.link == connection {
                    try Task.checkCancellation()
                    do {
                        let result = try await discover(template, rule, store)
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
            for keyboard in try GenericMacDevice.discover(template: reference, link: link) where !known.contains(where: {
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

    private static func discoverRog(_ template: KeyboardTemplate, _ rule: DeviceMatchRule,
                                    _ store: StateStore) async throws -> Discovery {
        #if os(macOS)
        var result = Discovery(devices: [], failures: [])
        for transport in try IOKitTransport.discover(template: template, rule: rule,
                                                    policy: RogFramePolicy.make(template: template),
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
        return Discovery(devices: [], failures: [])
        #endif
    }
}
