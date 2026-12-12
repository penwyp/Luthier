import DriverSimulated
import Foundation
import KeyboardKit
import MacRemap
import Testing
@testable import LuthierApp

@MainActor
struct KeymapCoordinatorTests {
    private func makeStudio(_ id: String, flash: URL? = nil) async throws -> StudioModel {
        let isolated = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = TemplateRegistry(overrideDirectory: isolated)
        let template = try #require(registry.load().templates.first { $0.id == id })
        let device = try SimulatedDevice(template: template, keymapFlashURL: flash)
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        studio.demo = true
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.choices = [choice]
        studio.selection = choice.id
        await studio.refreshStatus()
        return studio
    }

    @Test func monitoringAndTapHealthIndependentlyControlRuleReadinessAndPolling() {
        var granted = false
        var health = TapHealth.healthy
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), trustCheck: { _ in true },
                                 listenCheck: { granted }, tapHealthCheck: { health })
        let rule = HostRemapRule(input: .init(keyCode: 0), action: .spotlight)
        studio.demo = false
        studio.tapRunning = true
        studio.hardwareRemap.l2Enabled = true
        studio.hardwareRemap.customRules = [rule]
        let session = studio.tapSession
        studio.refreshPermission()
        #expect(!studio.inputMonitoringGranted && !studio.tapKeyEventsDegraded)
        #expect(studio.permissionPoll != nil)
        let failure = MappingApplyResult.failed("需要「输入监控」权限（重新勾选后请重启 Luthier）")
        #expect(studio.readiness(for: rule) == failure)
        #expect(studio.mappingResult == failure)
        granted = true
        studio.refreshPermission(manual: false)
        #expect(studio.inputMonitoringGranted && studio.permissionPoll == nil)
        #expect(studio.mappingResult == .activeOnMac)
        health = TapHealth(hasActiveTap: true, receivesKeyEvents: false, eventsOfInterest: 0, tapEnabled: true)
        studio.refreshPermission(manual: false)
        #expect(studio.tapKeyEventsDegraded && studio.permissionPoll != nil)
        #expect(studio.readiness(for: rule) == failure)
        #expect(studio.tapSession == session)
        health = .healthy
        studio.refreshPermission(manual: false)
        #expect(!studio.tapKeyEventsDegraded && studio.permissionPoll == nil)
        #expect(studio.readiness(for: rule) == .activeOnMac)
    }

    @Test func tapEventsRefreshPhysicalInputDiagnostic() async throws {
        let studio = try await makeStudio("sim.qmk-8layer-mono")
        let key = try #require(studio.template?.layout.keys.first { $0.id == "KeyA" })
        studio.demo = false
        studio.tapRunning = true
        studio.axTrusted = true
        studio.testingInput = true
        studio.inputMonitoringGranted = false
        studio.inspectPhysical(key, layer: .base, modifiers: [])
        #expect(studio.diagnostic?.status == "需要「输入监控」权限（重新勾选后请重启 Luthier）")
        studio.inputMonitoringGranted = true
        studio.handleTap(.keyEventsDegraded(eventsOfInterest: 0))
        studio.inspectPhysical(key, layer: .base, modifiers: [])
        #expect(studio.tapKeyEventsDegraded)
        #expect(studio.diagnostic?.status == "需要「输入监控」权限（重新勾选后请重启 Luthier）")
        #expect(studio.permissionPoll == nil)
        studio.handleTap(.keyEventsRestored)
        #expect(!studio.tapKeyEventsDegraded)
        #expect(studio.diagnostic?.status == "尚未收到系统事件")
    }

    @Test func independentKnobsKeepLegacyPrimaryAndRejectUnknownIDs() async throws {
        let studio = try await makeStudio("sim.alice-dual-knob")
        let primary = try #require(studio.knobs.first)
        let secondary = try #require(studio.knobs.last)
        studio.setKnobAction(position: 1, action: 25)
        await studio.operationTask?.value
        studio.setKnobAction(knobID: secondary.id, position: 1, action: 31)
        await studio.operationTask?.value
        studio.setKnobMode(1)
        await studio.operationTask?.value
        studio.setKnobMode(knobID: secondary.id, mode: 2)
        await studio.operationTask?.value
        studio.setKnobAction(knobID: "unknown", position: 1, action: 0)
        #expect(studio.operationTask == nil)
        #expect(studio.knobAction(knobID: primary.id, position: 1) == 25)
        #expect(studio.knobAction(knobID: secondary.id, position: 1) == 31)
        #expect(studio.knobMode(knobID: primary.id) == 1)
        #expect(studio.knobMode(knobID: secondary.id) == 2)
        studio.switchProfile(2, saving: false)
        await studio.operationTask?.value
        #expect(studio.knobAction(knobID: secondary.id, position: 1) == nil)
        studio.switchProfile(1, saving: false)
        await studio.operationTask?.value
        #expect(studio.knobAction(knobID: secondary.id, position: 1) == 31)
    }

    @Test func advancedBindingsSurviveCommitAndDetectSecondaryStageInterception() async throws {
        let flash = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: flash) }
        let id = "sim.qmk-8layer-mono"
        let studio = try await makeStudio(id, flash: flash)
        let layout = try #require(studio.template?.layout)
        let key = try #require(layout.keys.first { $0.id == "KeyA" })
        let layer = KeyLayer.layer(7)
        var macro = MacroDefinition(id: "test", name: "BD", steps: [.init(usage: 5, isDown: true, delayMs: 0)])
        studio.saveMacro(macro)
        await studio.operationTask?.value
        macro.steps.append(.init(usage: 7, isDown: true, delayMs: 25))
        studio.saveMacro(macro)
        await studio.operationTask?.value
        let pair = SOCDPair(id: "ad", keyA: key.id, keyB: "KeyD", resolution: .neutral)
        studio.saveSOCDPair(pair)
        await studio.operationTask?.value
        studio.saveSOCDPair(.init(id: "as", keyA: key.id, keyB: "KeyS", resolution: .neutral))
        #expect(studio.operationTask == nil)
        #expect(studio.boardSOCDPairs == [pair])
        studio.setMapping(key: key, layer: layer, action: .macro(id: macro.id, name: macro.name))
        await studio.operationTask?.value
        macro.name = "新名称"
        studio.saveMacro(macro)
        await studio.operationTask?.value
        studio.removeMacro(macro.id)
        #expect(studio.operationTask == nil)
        #expect(studio.boardMacros == [macro])
        studio.saveKeyboard()
        await studio.operationTask?.value

        let reopened = try await makeStudio(id, flash: flash)
        #expect(reopened.boardMacros == [macro] && reopened.boardSOCDPairs == [pair])
        let rule = HostRemapRule(input: .init(keyCode: 0), action: .spotlight)
        reopened.saveRule(rule)
        reopened.setHidutil(source: 7, destination: 4)
        await reopened.operationTask?.value
        let result = reopened.resolver(layout).resolve(key, layer: layer)
        #expect(result.advancedTrigger == "宏 新名称")
        #expect(result.outputs.last?.matchedRuleID == rule.id)
        let warning = try #require(result.advancedConflict)
        #expect(reopened.conflicts(for: rule).contains(.advancedTriggerWarning(warning)))
        reopened.setMapping(key: key, layer: layer, action: .restoreDefault)
        await reopened.operationTask?.value
        reopened.removeMacro(macro.id)
        await reopened.operationTask?.value
        reopened.removeSOCDPair(pair.id)
        await reopened.operationTask?.value
        #expect(reopened.boardMappings.isEmpty && reopened.boardMacros.isEmpty && reopened.boardSOCDPairs.isEmpty)
    }
}
