import Darwin
import DriverASUSRog
import DriverRegistry
import DriverSimulated
import Foundation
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
      kbctl verify-policy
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
            guard args.count == 1 else { throw CLIError.usage(usage) }
            let templates = try TemplateRegistry().load().templates.filter { $0.driver == RogDevice.driverID }
            guard !templates.isEmpty else { throw CLIError.usage("No ROG templates to verify") }
            for template in templates {
                let count = try RogFramePolicy.verify(template: template)
                print("\(template.id): \(count) policy checks passed")
            }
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
        print("Onboard effect: \(number(status.effect))")
        print("Link state: \(number(status.linkStatus))")
        print("Layout code: \(number(status.layoutCode))")
        let rates = [1_000, 2_000, 4_000, 8_000]
        if let index = status.pollingCode.map(Int.init), rates.indices.contains(index) {
            print("Polling: \(rates[index]) Hz")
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
        if device.template.oled != nil {
            print("OLED firmware: \(status.oledFirmware ?? "unavailable")")
            print("OLED controller: \(status.oledController ?? "unavailable")")
            print("OLED page: \(number(status.oledPage)) · slot: \(number(status.oledSlot))")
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
