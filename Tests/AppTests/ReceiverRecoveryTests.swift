import Foundation
import HIDTransport
import KeyboardKit
import Testing
@testable import LuthierApp

@MainActor
struct ReceiverRecoveryTests {
    private struct Device: KeyboardDevice {
        let template: KeyboardTemplate
        let identity: DeviceIdentity
        var failure: TransportError?
        func readStatus() throws -> DeviceStatus {
            if let failure { throw failure }
            return DeviceStatus()
        }
        func capability<C>(_ type: C.Type) -> C? { nil }
    }

    private actor Radio {
        var devices: [Device]
        init(_ devices: [Device]) { self.devices = devices }
        func replace(with devices: [Device]) { self.devices = devices }
        func discover(_ link: DeviceLink?) -> [Device] {
            devices.filter { link == nil || ($0.identity.link == link && $0.identity.serial != nil) }
        }
    }

    private let suite = "ReceiverRecovery.\(UUID().uuidString)"
    private let builtin: Device
    private let receiver: Device
    private let keyboard: Device

    init() throws {
        let templates = try TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)).load().templates
        let system = try #require(templates.first { $0.id == "generic.mac.ansi" })
        let vendor = try #require(templates.first { $0.id == "asus.rog.azoth-extreme-se.ansi" })
        let rule = try #require(vendor.matches.first { $0.link == .receiver })
        builtin = Device(template: system, identity: .init(link: .wired, vid: 0, pid: 0, serial: nil, isBuiltIn: true))
        receiver = Device(template: system, identity: .init(link: .receiver, vid: rule.vid, pid: rule.pid,
            serial: nil, transportSerial: "USB", transportProductID: rule.pid, locationID: 2))
        keyboard = Device(template: vendor, identity: .init(link: .receiver, vid: rule.vid, pid: try #require(rule.pairedPid),
            serial: "BOARD", transportSerial: "VENDOR", transportProductID: rule.pid, locationID: 1))
    }

    private func model(_ radio: Radio) throws -> StudioModel {
        StudioModel(workspaceNotifications: NotificationCenter(), defaults: try #require(UserDefaults(suiteName: suite)),
                    trustCheck: { _ in false }, listenCheck: { false },
                    discoverHardware: { link in .init(devices: await radio.discover(link)) })
    }

    @Test func coldStartWaitsAndManualChoiceSurvivesRestart() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let radio = Radio([builtin, receiver])
        let studio = try model(radio)
        await studio.loadDevices(demo: false)
        #expect(studio.waitingForReceiver && studio.device == nil && studio.preferredDevice == nil)
        let retry = try #require(studio.receiverRetryTask)
        studio.selectDevice(try #require(studio.choices.first?.id))
        await studio.operationTask?.value
        #expect(retry.isCancelled && !studio.waitingForReceiver)
        await radio.replace(with: [keyboard, builtin])
        let restarted = try model(radio)
        await restarted.loadDevices(demo: false)
        #expect(restarted.device?.identity == builtin.identity)
        #expect(!restarted.waitingForReceiver)
    }

    @Test func reconnectsWithoutHotplugOrDualSlotAfterRestart() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let radio = Radio([keyboard, builtin])
        let studio = try model(radio)
        await studio.loadDevices(demo: false)
        studio.dualSlotPreferences[keyboard.template.id + ".BOARD"] = false
        await radio.replace(with: [builtin, receiver])
        let restarted = try model(radio)
        await restarted.loadDevices(demo: false)
        #expect(restarted.waitingKeyboardName == keyboard.template.model)
        #expect(restarted.device == nil && !restarted.canWriteHardware)
        let other = Device(template: keyboard.template, identity: .init(link: .receiver,
            vid: keyboard.identity.vid, pid: keyboard.identity.pid, serial: "OTHER"))
        let moved = Device(template: keyboard.template, identity: .init(link: .receiver,
            vid: keyboard.identity.vid, pid: keyboard.identity.pid, serial: "BOARD", transportSerial: "VENDOR",
            transportProductID: receiver.identity.pid, locationID: 2))
        await radio.replace(with: [other, moved, builtin])
        let deadline = ContinuousClock.now + .seconds(12)
        while restarted.device == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(restarted.device?.identity == moved.identity)
        #expect(!restarted.waitingForReceiver)
    }

    @Test func brokenSessionNeedsTwoFailedReadsBeforeRediscovery() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var offline = keyboard
        offline.failure = .timeout
        let radio = Radio([offline, builtin])
        let studio = try model(radio)
        await studio.loadDevices(demo: false)
        #expect(studio.statusError != nil && studio.scanTask == nil)
        await radio.replace(with: [builtin, receiver])
        await studio.refreshStatus()
        await studio.scanTask?.value
        #expect(studio.waitingForReceiver && studio.device == nil)
        await radio.replace(with: [keyboard, builtin])
        await studio.loadDevices(demo: false)
        #expect(!studio.receiverStatusFailed && studio.device?.identity == keyboard.identity)
    }
}
