import Darwin
import DriverRegistry
import DriverSimulated
import Foundation
import HIDTransport
import KeyboardKit

private enum CLIError: Error, CustomStringConvertible {
    case usage(String)

    var description: String {
        switch self { case let .usage(reason): reason }
    }
}

@main
struct KBControl {
    private static let usage = """
    Usage
      kbctl templates
      kbctl info [--demo [--template ID] | --link wired|receiver|bluetooth]
      kbctl events [--demo [--template ID] | --link wired|receiver|bluetooth] [--seconds N]
      kbctl verify-policy [--all | --template ID]
      kbctl probe [--json] [--emit-match-json]
    """

    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("kbctl: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func run(_ args: [String]) async throws {
        let registry = DriverRegistry()
        guard let command = args.first, !["--help", "-h", "help"].contains(command) else {
            print(usage)
            return
        }

        switch command {
        case "templates":
            guard args.count == 1 else { throw CLIError.usage(usage) }
            let snapshot = try registry.templates.load()
            for template in snapshot.templates {
                print("\(template.id)  \(template.model)  \(template.layout.keys.count) keys  \(template.driver)  valid")
            }
            if !snapshot.issues.isEmpty { throw CLIError.usage(snapshot.issues.joined(separator: "\n")) }
        case "verify-policy":
            let checks: [String: Int]
            if args.count == 1 || args == ["verify-policy", "--all"] {
                checks = try registry.verifyAllPolicies()
            } else if args.count == 3, args[1] == "--template" {
                let id = args[2]
                guard let template = try registry.templates.load().templates.first(where: { $0.id == id }) else {
                    throw DriverRegistryError.unknownTemplate(id)
                }
                guard let count = try registry.verifyPolicy(for: template) else {
                    throw CLIError.usage("No registered policy for \(id)")
                }
                checks = [id: count]
            } else { throw CLIError.usage(usage) }
            guard !checks.isEmpty else { throw CLIError.usage("No driver policies to verify") }
            let ordered = checks.sorted(by: { $0.key < $1.key })
            if let (id, count) = ordered.first(where: { $0.value <= 0 }) {
                throw CLIError.usage("\(id): expected at least one policy check, got \(count)")
            }
            for (id, count) in ordered {
                print("\(id): \(count) policy checks passed")
            }
        case "probe":
            let flags = Set(args.dropFirst())
            guard flags.count == args.count - 1, flags.isSubset(of: ["--json", "--emit-match-json"]) else {
                throw CLIError.usage(usage)
            }
            try probe(registry: registry, json: flags.contains("--json"), emitRules: flags.contains("--emit-match-json"))
        case "info", "events":
            let options = try Options(Array(args.dropFirst()), forEvents: command == "events")
            let device = try await options.demo
                ? registry.demo(templateID: options.template)
                : registry.preferredHardware(link: options.link)
            if command == "info" {
                try await printStatus(device, demo: options.demo)
            } else {
                try await streamEvents(device, duration: options.duration)
            }
        default:
            throw CLIError.usage(usage)
        }
    }

    private static func printStatus(_ device: any KeyboardDevice, demo: Bool) async throws {
        let status = try await device.readStatus()
        let identity = device.identity
        print("\(device.template.model) [\(device.template.id)]")
        print("Connection: \(demo ? "simulated" : identity.link.rawValue) " +
              String(format: "%04X:%04X", identity.vid, identity.pid))
        print("Serial: \(identity.serial ?? "unavailable")")
        if let serial = identity.transportSerial { print("Receiver serial: \(serial)") }
        print("Firmware: \(status.firmware ?? "unavailable")")
        if identity.link == .receiver { print("Receiver firmware: \(status.receiverFirmware ?? "unavailable")") }
        print("Active profile: \(number(status.activeProfile))/\(number(status.profileCount))")
        if let catalog = device.template.dynamicEffects,
           let effects = device.capability((any OnboardEffects).self),
           let value = try? await effects.readDynamicEffect() {
            let title = catalog.first { $0.id == value.effectID }?.title ?? value.effectID
            print("Onboard effect: \(title)")
        } else {
            print("Onboard effect: \(number(status.effect))")
        }
        print("Link state: \(number(status.linkStatus))")
        print("Layout code: \(number(status.layoutCode))")
        if let code = status.pollingCode {
            let rate = device.template.capabilities.pollingRates?.first { $0.code == code && $0.supports(identity.link) }
            print("Polling: " + (rate.map { "\($0.hz) Hz" } ?? "unknown (code \(code))"))
        }
        if let rates = device.template.capabilities.pollingRates?.filter({ $0.supports(identity.link) }), !rates.isEmpty {
            print("Supported polling rates: " + rates.map { String($0.hz) }.joined(separator: ", ") + " Hz")
        }
        if device.template.capabilities.battery {
            if let battery = status.battery {
                print("Battery: \(battery.percent)% · \(battery.millivolts.map { "\($0) mV" } ?? "voltage unavailable")" +
                      " · charging=\(battery.charging) · idle=\(battery.idle) · powerSaving=\(battery.powerSaving)" +
                      " · lowBattery=\(battery.lowBattery)")
            } else {
                print("Battery: unavailable")
            }
        }
        if let display = device.template.oled {
            let name = display.kind == .oled ? "OLED" : display.kind.rawValue
            print("Display: \(name) \(display.width)×\(display.height) \(display.pixelFormat.rawValue)")
            print("\(name) firmware: \(status.oledFirmware ?? "unavailable")")
            print("\(name) controller: \(status.oledController ?? "unavailable")")
            print("\(name) page: \(number(status.oledPage)) · slot: \(number(status.oledSlot))")
        }
        if let layers = device.template.firmwareLayers { print("Firmware layers: \(layers.count)") }
        if let advanced = device.template.advancedKeys {
            print("Advanced keys: " + advanced.supportedModes.map(\.rawValue).joined(separator: ", "))
        }
        if device.template.capabilities.knob { print("Knob mode: \(number(status.knobMode))") }
        if device.template.capabilities.perKeyDirect {
            print("Direct lighting: \(status.directLighting.map { $0 ? "enabled" : "disabled" } ?? "unavailable")")
        }
        var enabled = device.template.capabilities.enabledNames
        if device.capability((any KeyEventSource).self) != nil { enabled.append("events") }
        print("Capabilities: \(enabled.joined(separator: ", "))")
        if !status.unavailable.isEmpty { print("Unavailable telemetry: \(status.unavailable.joined(separator: ", "))") }
    }

    private static func number(_ value: UInt8?) -> String {
        value.map(String.init) ?? "unavailable"
    }

    private static func streamEvents(_ device: any KeyboardDevice, duration: Duration?) async throws {
        guard let source = device.capability((any KeyEventSource).self) else {
            throw CLIError.usage("No event endpoint for \(device.template.model)")
        }
        let stream = await source.events()
        print("Listening to \(device.template.model) events")
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in stream { print(event) }
            }
            if let duration {
                group.addTask { try await Task.sleep(for: duration) }
            }
            if let simulated = device as? SimulatedDevice {
                group.addTask {
                    var events: [KeyboardEvent] = []
                    if let key = simulated.template.layout.keys.first {
                        events += [.keys(layer: .base, pressed: [key.id]), .keys(layer: .base, pressed: [])]
                    }
                    if simulated.template.oled != nil { events += [.oledDoubleTap, .oledSwipe(1), .oledPage(4)] }
                    if simulated.template.capabilities.knob { events.append(.knob(1)) }
                    if simulated.template.capabilities.battery { events.append(.battery(percent: 78, charging: false, link: 0)) }
                    if events.isEmpty { return }
                    while !Task.isCancelled {
                        for event in events {
                            try await simulated.emit(event)
                            try await Task.sleep(for: .milliseconds(350))
                        }
                    }
                }
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private struct Options {
        var demo = false
        var template: String?
        var link: DeviceLink?
        var duration: Duration?

        init(_ arguments: [String], forEvents: Bool) throws {
            var args = arguments.makeIterator()
            while let arg = args.next() {
                switch arg {
                case "--demo" where !demo: demo = true
                case "--template" where template == nil:
                    guard let value = args.next(), !value.hasPrefix("--") else { throw CLIError.usage(usage) }
                    template = value
                case "--link" where link == nil:
                    guard let value = args.next(), let parsed = DeviceLink(rawValue: value) else { throw CLIError.usage(usage) }
                    link = parsed
                case "--seconds" where forEvents && duration == nil:
                    guard let value = args.next(), let seconds = Int(value), (1...86_400).contains(seconds) else {
                        throw CLIError.usage("--seconds must be an integer from 1 to 86400")
                    }
                    duration = .seconds(seconds)
                default: throw CLIError.usage(usage)
                }
            }
            guard (demo || template == nil), (!demo || link == nil) else { throw CLIError.usage(usage) }
        }
    }
}

private extension KBControl {
    struct ProbedInterface: Encodable {
        let entry: HIDProbeEntry
        let matchingTemplateIDs: [String]

        private enum CodingKeys: CodingKey { case matchingTemplateIDs }

        func encode(to encoder: any Encoder) throws {
            try entry.encode(to: encoder)
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(matchingTemplateIDs, forKey: .matchingTemplateIDs)
        }
    }

    struct ProbeResult: Encodable {
        var devices: [ProbedInterface]
        var matches: [DeviceMatchRule]
    }

    static func probe(registry: DriverRegistry, json: Bool, emitRules: Bool) throws {
        let devices = IOKitTransport.probeAllDevices()
        let templates = try registry.templates.load().templates
        let entries = devices.map { entry in
            let matching = templates.filter { template in
                template.matches.contains { rule in
                    rule.endpoints.contains { entry.matches(rule: rule, endpoint: $0, schema: template.schema) }
                }
            }
            return ProbedInterface(entry: entry, matchingTemplateIDs: matching.map(\.id))
        }
        if emitRules {
            let rules = draftRules(devices, templates: templates)
            if json { try printJSON(ProbeResult(devices: entries, matches: rules)) }
            else { try printJSON(rules) }
        } else if json {
            try printJSON(entries)
        } else {
            for item in entries {
                print(item.entry.probeLine(matchingTemplateIDs: item.matchingTemplateIDs))
            }
        }
    }

    /// Only templates establish pairing topology and report IDs. Preserve all matching
    /// receiver variants without claiming which peripheral is actually paired.
    static func draftRules(_ devices: [HIDProbeEntry], templates: [KeyboardTemplate]) -> [DeviceMatchRule] {
        struct Product: Hashable {
            let link: DeviceLink
            let vid: UInt16
            let pid: UInt16
            let name: String?
        }
        var known: [DeviceMatchRule] = []
        for template in templates {
            for var rule in template.matches {
                guard let command = rule.endpoints.first(where: { $0.role == .command }),
                      devices.contains(where: { $0.matches(rule: rule, endpoint: command, schema: template.schema) })
                else { continue }
                if template.schema == 1 {
                    for index in rule.endpoints.indices where rule.endpoints[index].role == .events {
                        rule.endpoints[index].reportType = .input
                    }
                }
                if !known.contains(rule) { known.append(rule) }
            }
        }
        // For unknown products prefer a vendor collection, then a Feature interface.
        var best: [Product: (priority: Int, rule: DeviceMatchRule)] = [:]
        for entry in devices {
            let link: DeviceLink
            switch entry.transport {
            case "USB": link = .wired
            case "Bluetooth", "Bluetooth Low Energy": link = .bluetooth
            default: continue
            }
            guard entry.vid != 0, entry.pid != 0, entry.primaryUsagePage != 0, entry.primaryUsage != 0 else { continue }
            guard !known.contains(where: { $0.vid == entry.vid && $0.pid == entry.pid &&
                ($0.link == link || ($0.link == .receiver && link == .wired)) }) else { continue }
            let valid = 2...4096
            let type: HIDReportType
            let size: Int
            if valid.contains(entry.maxFeatureReportSize) {
                type = .feature
                size = entry.maxFeatureReportSize
            } else if valid.contains(entry.maxOutputReportSize) {
                type = .output
                size = entry.maxOutputReportSize
            } else { continue }
            let name = entry.productName.flatMap { $0.isEmpty ? nil : $0 }
            let product = Product(link: link, vid: entry.vid, pid: entry.pid, name: name)
            let priority = (entry.primaryUsagePage >= 0xff00 ? 2 : 0) + (type == .feature ? 1 : 0)
            if let previous = best[product], previous.priority >= priority { continue }
            let endpoint = EndpointDescriptor(role: .command, usagePage: entry.primaryUsagePage, usage: entry.primaryUsage,
                                              reportId: nil, reportSize: size, reportType: type,
                                              inputReportSize: (1...4096).contains(entry.maxInputReportSize) ? entry.maxInputReportSize : nil,
                                              interfaceNumber: entry.interfaceNumber)
            let rule = DeviceMatchRule(link: link, vid: entry.vid, pid: entry.pid, endpoints: [endpoint],
                                       productNameContains: name.map { [$0] })
            best[product] = (priority, rule)
        }
        return (known + best.values.map(\.rule)).sorted {
            ($0.vid, $0.pid, $0.link.rawValue, $0.productNameContains?.first ?? "") <
                ($1.vid, $1.pid, $1.link.rawValue, $1.productNameContains?.first ?? "")
        }
    }

    static func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }
}
