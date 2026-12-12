import Foundation
import KeyboardKit
import Testing
@testable import MacRemap
@testable import LuthierApp

@MainActor
struct RemapReadinessTests {
    @Test func missingPermissionAndDemoIsolation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MacRemapStore(url: directory.appendingPathComponent("mac-remap.json"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), remapStore: store,
                                 trustCheck: { _ in false }, listenCheck: { true })
        studio.demo = false
        let rule = HostRemapRule(input: .init(keyCode: 8), action: .spotlight)
        #expect(studio.saveRule(rule) == .savedAwaitingPermission)
        #expect(!studio.tapRunning)
        let real = try store.load()
        let bytes = try Data(contentsOf: store.url)
        #expect(real.customRules == [rule])
        studio.demo = true
        let demo = HostRemapRule(input: .init(keyCode: 10), action: .missionControl)
        #expect(studio.saveRule(demo) == .simulated)
        studio.setFunctionRow(true)
        studio.toggleRule(demo.id)
        #expect(studio.mappingResult == .savedButDisabled)
        #expect(studio.hardwareRemap == real)
        #expect(try Data(contentsOf: store.url) == bytes)
        #expect(!studio.tapRunning)
        studio.demo = false
        #expect(studio.remapConfig == real)
        #expect(MappingResolver.readiness(for: rule, config: real, frontmostBundleID: nil, trusted: true,
                                          running: false, demo: false) == .failed("规则已保存 · Mac 增强未启动"))
    }

    @Test func recordingChangesCancelAndRepeat() {
        let flags: MacModifiers = [.command, .shift]
        #expect(RecordingEvent.input(keyCode: 55, modifiers: flags, flagsChanged: true, isRepeat: false) == .modifiersChanged(flags))
        #expect(RecordingEvent.input(keyCode: 55, modifiers: [], flagsChanged: true, isRepeat: false) == .modifiersChanged([]))
        #expect(RecordingEvent.input(keyCode: 9, modifiers: flags, flagsChanged: false, isRepeat: true) == nil)
        #expect(RecordingEvent.input(keyCode: 9, modifiers: flags, flagsChanged: false, isRepeat: false)
                == .captured(.init(keyCode: 9, modifiers: flags)))
        #expect(RecordingEvent.input(keyCode: MacKeyCode.escape, modifiers: flags, flagsChanged: false, isRepeat: false) == .cancelled)
    }

    @Test func readbackRequiresExactPairs() {
        let data = Data("0x123 ( { HIDKeyboardModifierMappingSrc = 30064771114; HIDKeyboardModifierMappingDst = 30064771113; } )".utf8)
        #expect(HidutilRemapper.matchesReadback(data, mappings: [.init(sourceUsage: 42, destinationUsage: 41)]))
        #expect(!HidutilRemapper.matchesReadback(data, mappings: [.init(sourceUsage: 41, destinationUsage: 42)]))
        for empty in ["", "(null)", "()", "{}", "[]"] {
            #expect(HidutilRemapper.matchesReadback(Data(empty.utf8), mappings: []))
            #expect(!HidutilRemapper.matchesReadback(Data(empty.utf8), mappings: [.init(sourceUsage: 42, destinationUsage: 41)]))
        }
        #expect(HidutilRemapper.matchesReadback(Data("0x123 (null)".utf8), mappings: []))
    }
}
