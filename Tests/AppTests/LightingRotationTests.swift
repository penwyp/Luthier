import DriverSimulated
import Foundation
import KeyboardKit
import LightingEngine
import Testing
@testable import LuthierApp

@MainActor
struct LightingRotationTests {
    @Test func settingsAndDraws() throws {
        let defaults = try JSONDecoder().decode(MacLightingRotationSettings.self, from: Data("{}".utf8))
        #expect(defaults == .init() && defaults.seconds == 60)
        let items: [PlaybackSource] = [.shader(.auroraWave), .clip(UUID())]
        let plan = MacLightingRotationSettings(items: items, random: true, seconds: 1).normalized
        #expect(plan.seconds == 10)
        #expect(try JSONDecoder().decode(MacLightingRotationSettings.self, from: JSONEncoder().encode(plan)) == plan)
        var rng = FixedRotationRNG(value: .max)
        func draw(random: Bool, manual: Bool) -> PlaybackSource? {
            MacLightingRotationSettings.choose(items, current: items.last, random: random, avoidCurrent: manual, using: &rng)
        }
        #expect(draw(random: false, manual: false) == items.first)
        #expect(draw(random: true, manual: false) == items.last)
        #expect(draw(random: true, manual: true) == items.first)
    }

    @Test func rotationKeepsDirectSessionAndStopsOnDeletionAndDeviceChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "LightingRotation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = KeyframeClipStore(url: root.appendingPathComponent("clips.json"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, clipStore: store)
        let device = try #require(try studio.registry.demo() as? SimulatedDevice)
        studio.demo = true
        studio.choices = [.init(id: UUID(), device: device)]
        studio.selection = studio.choices.first?.id
        defer { studio.stopLightingRotation(); studio.statusTask?.cancel(); studio.clipSaveTask?.cancel() }
        let clip = KeyframeClip(name: "test", templateID: device.template.id)
        studio.clips = [clip, KeyframeClip(name: "other", templateID: "other")]
        let shader = PlaybackSource.shader(.auroraWave)
        let custom = PlaybackSource.clip(clip.id)
        #expect(studio.availableLightingRotationSources.count == 6)
        studio.toggleLightingRotationItem(custom)
        studio.runLightingRotation(timed: true, speed: 1, brightness: 0.7)
        #expect(studio.lightingRotationTask == nil)
        studio.toggleLightingRotationItem(shader)
        studio.moveLightingRotationItem(at: 1, by: -1)
        studio.lightingRotationDraft.seconds = 10
        #expect(studio.lightingRotationChoices == [shader, custom])
        let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, clipStore: store)
        #expect(reopened.lightingRotationDrafts[device.template.id] == studio.lightingRotationDraft)

        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(16)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }
        studio.runLightingRotation(timed: true, speed: 1, brightness: 0.7)
        try await waitUntil { studio.nextLightingRotationDate != nil }
        #expect(studio.playback == .playing(shader))
        let token = studio.lightingToken
        studio.toggleLightingRotationItem(custom)
        #expect(studio.lightingRotationChoices == [shader, custom])
        studio.setDirectBrightness(0.4)
        studio.updateLightingRotationParameters(speed: 2)
        try await waitUntil { studio.playback == .playing(custom) }
        #expect(studio.lightingToken == token && studio.directBrightness == 0.4)
        #expect(await device.snapshot().status.directLighting == true)
        studio.stopLightingRotation()
        studio.lightingRotationDraft.random = true
        studio.runLightingRotation(timed: false, speed: 1, brightness: 0.7)
        await studio.lightingRotationTask?.value
        #expect(studio.playback == .playing(shader) && studio.lightingToken == token)
        #expect(studio.directBrightness == 0.4 && studio.nextLightingRotationDate == nil)

        studio.lightingRotationDraft.random = false
        studio.runLightingRotation(timed: true, speed: 1, brightness: 0.7)
        try await waitUntil { studio.nextLightingRotationDate != nil }
        #expect(studio.playback == .playing(custom))
        studio.deleteClip(clip.id)
        await studio.operationTask?.value
        #expect(!studio.lightingRotating && studio.lightingRotationTask == nil && !studio.isDirect)
        #expect(studio.lightingRotationDraft.items == [shader])

        studio.toggleLightingRotationItem(.shader(.cyberRain))
        for switchDevice in [false, true] {
            studio.runLightingRotation(timed: true, speed: 1, brightness: 0.7)
            try await waitUntil { studio.nextLightingRotationDate != nil }
            if switchDevice { studio.selectDevice(nil) } else { studio.stopLighting() }
            await studio.operationTask?.value
            #expect(studio.nextLightingRotationDate == nil && studio.lightingRotationTask == nil)
            #expect(!studio.lightingRotating && !studio.isDirect)
            #expect(await device.snapshot().status.directLighting == false)
        }
    }
}
