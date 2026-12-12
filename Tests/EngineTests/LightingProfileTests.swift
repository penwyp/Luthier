import Foundation
import KeyboardKit
import LightingEngine
import os
import Testing

struct LightingProfileTests {
    private struct Fixture: KeyboardDevice, PerKeyLighting {
        let template: KeyboardTemplate
        let directLightingProfile: DirectLightingProfile
        let identity = DeviceIdentity(link: .receiver, vid: 1, pid: 1, serial: nil)
        let frames = OSAllocatedUnfairLock(initialState: [[String: RGB]]())

        func capability<C>(_ type: C.Type) -> C? { self as? C }
        func readStatus() async throws -> DeviceStatus { .init() }
        func acquireDirectLighting() async throws -> DirectLightingLease {
            DirectLightingLease(send: { colors in frames.withLock { $0.append(colors) } }, release: {})
        }
    }

    @Test func wirelessFrameLimitWideLEDsAndImmediateRelease() async throws {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var template = try #require(registry.load().templates.first)
        template.layout.keys = [.init(id: "lit", label: "A", x: 0, y: 0, ledIds: [256, 1024]),
                                .init(id: "dark", label: "B", x: 1, y: 0)]
        let device = Fixture(template: template, directLightingProfile: .init(wiredMaxFPS: 90, wirelessMaxFPS: 1))
        #expect(device.directLightingProfile.maxFPS(for: .wired) == 90)
        #expect(device.directLightingProfile.maxFPS(for: .bluetooth) == 1)
        let scheduler = LightingScheduler()
        let red = RGB(255, 0, 0)
        var settings = LightingScheduler.Settings(mode: .paint, primary: red, secondary: red, speed: 1, paint: ["lit": red])
        try await scheduler.start(device: device, settings: settings, fps: 120)
        let deadline = ContinuousClock.now + .seconds(1)
        while device.frames.withLock({ $0.isEmpty }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        settings.paint = [:]
        await scheduler.update(settings)
        try await Task.sleep(for: .milliseconds(120))
        #expect(device.frames.withLock { $0 } == [["lit": red]])
        let start = ContinuousClock.now
        try await scheduler.stopAndRelease()
        #expect(start.duration(to: .now) < .milliseconds(300))
    }
}
