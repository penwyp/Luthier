import DriverSimulated
import Foundation
import KeyboardKit
import MacRemap
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct KeymapCoordinatorTests {
    private func makeStudio(_ id: String, flash: URL? = nil) async throws -> StudioModel {
        let isolated = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = TemplateRegistry(overrideDirectory: isolated)
        let template = try #require(registry.load().templates.first { $0.id == id })
        let device = try SimulatedDevice(template: template, keymapFlashURL: flash)
        let defaults = try #require(UserDefaults(suiteName: "TestKeymap.\(UUID())"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: .init(directory: isolated))
        studio.demo = true
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.choices = [choice]
        studio.selection = choice.id
        await studio.refreshStatus()
        return studio
    }

    @Test func keyboardActionsWriteRAMAndRecallLocalParameters() async throws {
        let studio = try await makeStudio("asus.rog.azoth-extreme.ansi")
        let device = try #require(studio.device as? SimulatedDevice)
        let descriptors = studio.dynamicEffectDescriptors
        try #require(descriptors.count > 1)
        var first = studio.newDynamicEffect(descriptors[0])
        first.brightness = 93
        first.color = RGB(44, 55, 66)
        studio.editDynamicEffect(first, immediate: true)
        await studio.liveEffectTask?.value
        studio.handleTap(.performKeyboard(.backlightToggle, inputTimestamp: 20))
        await studio.liveEffectTask?.value
        #expect(await device.snapshot().dynamicEffect?.brightness == 0)
        for (control, brightness): (KeyboardControlAction, UInt8) in [
            (.backlightBrightnessDown, 0), (.backlightToggle, 93), (.backlightBrightnessUp, 100),
            (.backlightBrightnessDown, 80), (.backlightBrightnessUp, 100),
        ] {
            studio.performKeyboardControl(control)
            await studio.liveEffectTask?.value
            #expect(await device.snapshot().dynamicEffect?.brightness == brightness)
        }
        var second = studio.newDynamicEffect(descriptors[1])
        second.brightness = 41
        studio.rememberEffectPreset(second)
        studio.performKeyboardControl(.nextLightingEffect)
        await studio.liveEffectTask?.value
        #expect(await device.snapshot().dynamicEffect == second)
        studio.performKeyboardControl(.previousLightingEffect)
        await studio.liveEffectTask?.value
        first.brightness = 100
        #expect(await device.snapshot().dynamicEffect == first)
        #expect(studio.isBoardDirty)
    }

    @Test func keyboardActionsCycleSyncedScreensAndYieldLiveModes() async throws {
        let studio = try await makeStudio("asus.rog.azoth-extreme.ansi")
        let spec = try #require(studio.template?.oled)
        let asset = try #require(OledAssetRepository.builtIns.first)
        let slots = spec.slots.map(\.id)
        studio.assets = [asset]
        for slot in slots { studio.assignAsset(asset.id, to: slot) }
        studio.showNative(UInt8(spec.nativePresets - 1))
        await studio.operationTask?.value
        studio.performKeyboardControl(.cycleOledDisplay)
        await studio.operationTask?.value
        #expect(studio.activeNativePreset == 0)
        studio.syncOledSlots(slots.map { ($0, asset) }, showAfterSync: false)
        await studio.uploadTask?.value
        studio.showNative(UInt8(spec.nativePresets - 1))
        await studio.operationTask?.value
        for slot in slots {
            try #require(studio.isOledSynced(slot))
            studio.performKeyboardControl(.cycleOledDisplay)
            await studio.operationTask?.value
            #expect(studio.activeOledSlot == slot)
        }
        studio.performKeyboardControl(.cycleOledDisplay)
        await studio.operationTask?.value
        #expect(studio.activeNativePreset == 0)
        studio.startLighting(.init(mode: .paint, primary: RGB(1, 2, 3), secondary: RGB(0, 0, 0), speed: 1))
        await studio.operationTask?.value
        try #require(studio.isDirect)
        studio.performKeyboardControl(.stopMacLighting)
        await studio.operationTask?.value
        #expect(!studio.isDirect)
        studio.performKeyboardControl(.toggleOledSpectrum)
        await studio.operationTask?.value
        try #require(studio.isSpectrumActive)
        studio.performKeyboardControl(.previousProfile)
        await studio.operationTask?.value
        #expect(!studio.isSpectrumActive)
        #expect(studio.activeProfile.map(Int.init) == studio.template?.capabilities.profileCount)
        studio.performKeyboardControl(.nextProfile)
        await studio.operationTask?.value
        #expect(studio.activeProfile == 1)
    }

    @Test func unavailableControlAndPairedMappings() async throws {
        let studio = try await makeStudio("sim.hall-effect-65")
        studio.testingInput = true
        studio.handleTap(.diagnostic(.init(keyCode: 0), .perform(.keyboard(.cycleOledDisplay)), rawFlags: "", timestamp: 3))
        studio.handleTap(.performKeyboard(.cycleOledDisplay, inputTimestamp: 3))
        #expect(studio.diagnostic?.status == "当前键盘不支持「切换屏幕画面」")
        studio.setHidutil(source: 7, destination: 4)
        await studio.operationTask?.value
        studio.setHidutilPair(227, 226, enabled: true)
        await studio.operationTask?.value
        #expect(studio.hidutilMappings.map(\.destinationUsage) == [4, 226, 227])
        studio.setHidutilPair(227, 226, enabled: false)
        await studio.operationTask?.value
        #expect(studio.hidutilMappings == [.init(sourceUsage: 7, destinationUsage: 4)])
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
