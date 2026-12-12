import DriverSimulated
import Foundation
import KeyboardKit
import LightingEngine
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct EffectStatusSyncTests {
    @Test func connectionPhysicalChangesProfilesAndDraft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), library: .init(directory: directory))
        studio.demo = true
        await studio.start()
        let device = try #require(studio.device as? SimulatedDevice)
        #expect(studio.reportedEffect == .static)
        #expect(studio.lastAppliedEffect == nil)
        studio.setBacklight(enabled: true, brightness: 20)
        #expect(studio.message?.contains("主窗口") == true)
        #expect(await device.snapshot().effect == nil)

        let effect = LightingEffect(kind: .rainbow, speedLevel: .fast)
        try await device.setEffect(effect)
        try await device.emit(.lightingChanged)
        // Effect readback can update the editor before the same read refreshes the mirror.
        try await wait { studio.editingEffect == effect && !studio.effectReadPending }
        #expect(studio.lastAppliedEffect == effect)
        let draft = LightingEffect(kind: .current, brightness: 31)
        studio.draftEffect = draft
        try await device.setEffect(.init(kind: .breathing))
        try await wait { studio.reportedEffect == .breathing && !studio.effectReadPending }
        #expect(studio.editingEffect == draft)
        studio.switchProfile(2, saving: false)
        try await wait { studio.activeProfile == 2 && !studio.busy }
        #expect(studio.reportedEffect == .static)
        #expect(studio.boardEffect == nil)
        #expect(studio.draftEffect == nil)
        studio.draftEffect = draft
        try await device.selectProfile(1)
        try await wait { studio.activeProfile == 1 && studio.boardEffect?.kind == .breathing && !studio.effectReadPending }
        #expect(studio.draftEffect == nil)
        try await wait { studio.activeProfile == 1 && !studio.busy }
        #expect(studio.boardEffect?.kind == .breathing)
        studio.status.effect = 255
        #expect(studio.editingEffect == nil)
        studio.setBacklight(enabled: false)
        #expect(await device.snapshot().effect?.kind == .breathing)
    }

    @Test func unrelatedEditorCannotReplacePlayback() async throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        studio.demo = true
        let device = try studio.registry.demo()
        let id = UUID()
        studio.choices = [.init(id: id, device: device)]
        studio.selection = id
        let key = try #require(device.template.layout.keys.first { $0.ledId != nil })
        let color = RGB(100, 10, 55)
        studio.startLighting(.init(mode: .paint, primary: color, secondary: color, speed: 1, paint: [key.id: color]))
        try await wait { studio.liveColors[key.id] == color && !studio.busy }
        studio.updateLighting(.init(mode: .prismRainbow, primary: color, secondary: color, speed: 1))
        try await Task.sleep(for: .milliseconds(120))
        #expect(studio.playback == .playing(.shader(.paint)))
        #expect(studio.liveColors[key.id] == color)
        studio.stopLighting()
        try await wait { studio.playback == .onboard && !studio.busy }
    }

    private func wait(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}
