import DriverSimulated
import Foundation
import KeyboardKit
import Testing
@testable import LuthierApp

@MainActor
struct DynamicLightingTests {
    private func connect(_ device: any KeyboardDevice, to studio: StudioModel) {
        let id = UUID()
        studio.demo = true
        studio.choices = [.init(id: id, device: device)]
        studio.selection = id
    }

    private actor RecordingEffects: KeyboardDevice, OnboardEffects, FlashCommit {
        let template: KeyboardTemplate
        let identity = DeviceIdentity(link: .wired, vid: 1, pid: 1, serial: nil)
        let onFirstWrite: @MainActor @Sendable () throws -> Void
        var writes: [DynamicEffectValue] = []
        var saves: [DynamicEffectValue] = []

        init(template: KeyboardTemplate, onFirstWrite: @escaping @MainActor @Sendable () throws -> Void) {
            self.template = template
            self.onFirstWrite = onFirstWrite
        }

        nonisolated func capability<C>(_ type: C.Type) -> C? { self as? C }
        func readStatus() -> DeviceStatus {
            var status = DeviceStatus()
            status.activeProfile = 1
            return status
        }
        func readDynamicEffect() -> DynamicEffectValue? { writes.last }
        func setEffect(_ effect: LightingEffect) async throws { try await setEffect(DynamicEffectValue(effect)) }
        func setEffect(_ effect: DynamicEffectValue) async throws {
            writes.append(effect)
            if writes.count == 1 { try await onFirstWrite() }
        }
        func commitToFlash() { if let applied = writes.last { saves.append(applied) } }
    }

    @Test(arguments: [true, false])
    func rapidEditsCoalesceAndSaveIncludesEditsDuringAnActiveWrite(firstWriteFails: Bool) async throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        let first = DynamicEffectValue(studio.newEffect(.breathing))
        let latest = DynamicEffectValue(studio.newEffect(.rainbow))
        let device = RecordingEffects(template: try studio.registry.demo().template) { [weak studio] in
            guard let studio else { return }
            #expect(studio.pendingLiveEffect == nil)
            studio.applyDynamicEffectLive(DynamicEffectValue(studio.newEffect(.static)))
            studio.applyDynamicEffectLive(latest)
            #expect(studio.editingDynamicEffect == latest)
            #expect(studio.pendingLiveEffect == latest)
            studio.saveKeyboard()
            if firstWriteFails { throw DeviceError.busy }
        }
        connect(device, to: studio)
        studio.applyDynamicEffectLive(DynamicEffectValue(studio.newEffect(.static)))
        studio.applyDynamicEffectLive(first)
        #expect(studio.pendingLiveEffect == first)
        #expect(studio.operationTask == nil && studio.canSaveKeyboard)
        await studio.liveEffectTask?.value
        #expect(await device.writes == [first, latest])
        #expect(await device.saves == [latest])
        #expect(studio.boardDynamicEffect == latest)
        #expect(studio.pendingLiveEffect == nil && studio.liveEffectTask == nil)
        #expect(studio.errorMessage == nil && studio.lightingDraft == nil)
    }

    @Test func failedFinalEditKeepsDraftAndDoesNotCommitAnOlderEffect() async throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        let device = try SimulatedDevice(template: studio.registry.demo().template)
        connect(device, to: studio)
        let older = studio.newEffect(.static)
        try await device.setEffect(older)
        await studio.refreshStatus()
        let unsupported = DynamicEffectValue(effectID: "unsupported")
        studio.applyDynamicEffectLive(unsupported, immediate: true)
        studio.saveKeyboard()
        await studio.operationTask?.value
        let snapshot = await device.snapshot()
        #expect(snapshot.flashSaves == 0 && snapshot.effect == older && snapshot.dirtyRAM)
        #expect(studio.errorMessage != nil && studio.editingDynamicEffect == unsupported)
        #expect(studio.liveEffectTask == nil && studio.pendingLiveEffect == nil)
    }

    @Test func keyboardSaveFlushesDebounceAndProfileSwitchCannotLeakAnEdit() async throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        let device = try SimulatedDevice(template: studio.registry.demo().template)
        connect(device, to: studio)
        await studio.refreshStatus()
        let applied = DynamicEffectValue(studio.newEffect(.breathing))
        studio.applyDynamicEffectLive(applied)
        studio.saveKeyboard()
        await studio.operationTask?.value
        let saved = await device.snapshot()
        #expect(saved.dynamicEffect == applied && saved.flashSaves == 1)
        #expect(!studio.isBoardDirty && !saved.dirtyRAM)

        var updated = applied
        updated.color = RGB(10, 20, 30)
        studio.applyDynamicEffectLive(updated)
        studio.setBacklight(enabled: true, brightness: 42)
        await studio.liveEffectTask?.value
        updated.brightness = 42
        #expect(await device.snapshot().dynamicEffect == updated)

        studio.applyDynamicEffectLive(DynamicEffectValue(studio.newEffect(.rainbow)))
        let debounce = try #require(studio.liveEffectTask)
        studio.selectProfile(2)
        #expect(studio.pendingProfile == 2)
        studio.switchProfile(2, saving: false)
        await studio.operationTask?.value
        await debounce.value
        #expect(studio.activeProfile == 2 && studio.lightingDraft == nil)
        #expect(await device.snapshot().dynamicEffect == nil)
        #expect(!studio.isBoardDirty)
    }

    @Test func effectCardsRestoreLocalEditsAcrossSessionsAndResetOnlyTheCurrentEffect() async throws {
        let suite = "EffectPresets.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = StudioModel(defaults: defaults)
        let device = try SimulatedDevice(template: studio.registry.demo().template)
        connect(device, to: studio)
        studio.status.activeProfile = 1
        let a = EffectKind.rainbow.descriptor.asDynamic
        let b = EffectKind.breathing.descriptor.asDynamic
        studio.status.effect = a.protocolCode
        let applied = studio.newDynamicEffect(a)
        studio.effectReadback = applied
        var first = applied
        first.color = RGB(32, 153, 72)
        first.speedLevel = .fast
        first.direction = 6
        studio.editDynamicEffect(first)
        studio.selectDynamicEffect(b)
        #expect(studio.savedEffectPreset(for: b) == nil)
        var second = try #require(studio.editingDynamicEffect)
        second.color = RGB(84, 9, 220)
        second.speedLevel = .slow
        studio.editDynamicEffect(second)
        studio.selectDynamicEffect(a)
        #expect(studio.editingDynamicEffect == first)
        #expect(studio.boardDynamicEffect == applied)
        await studio.liveEffectTask?.value
        #expect(await device.snapshot().dynamicEffect == first)
        #expect(studio.lightingDraft == nil)

        let reopened = StudioModel(defaults: defaults)
        connect(device, to: reopened)
        reopened.status.activeProfile = 2
        #expect(reopened.savedEffectPreset(for: a) == nil)
        reopened.status.activeProfile = 1
        reopened.status.effect = a.protocolCode
        #expect(reopened.editingDynamicEffect == first)
        reopened.storageKey = .hardwareSerial("other")
        #expect(reopened.savedEffectPreset(for: a) == nil)
        reopened.storageKey = nil
        reopened.resetEffectPreset(for: a)
        #expect(reopened.editingDynamicEffect == applied)
        #expect(reopened.savedEffectPreset(for: a) == nil)
        await reopened.liveEffectTask?.value
        #expect(await device.snapshot().dynamicEffect == applied)
        #expect(reopened.lightingDraft == nil)
        let final = StudioModel(defaults: defaults)
        connect(device, to: final)
        final.status.activeProfile = 1
        #expect(final.savedEffectPreset(for: a) == nil)
        #expect(final.savedEffectPreset(for: b) == second)
    }

    @Test func savedPresetFollowsUpdatedDriverOptionsAndSliderRanges() throws {
        let suite = "EffectSchema.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = StudioModel(defaults: defaults)
        let descriptor = DynamicEffectDescriptor(id: "tower", title: "高塔", englishName: "Tower", params: [
            .direction([.init(value: "left", code: 8, label: "左")]),
            .width([.init(value: "5", label: "窄")]),
            .slider(.init(id: "depth", title: "深度", min: 0, max: 2, step: 0.25)),
            .slider(.init(id: "count", title: "数量", min: 1, max: 10, step: 1))
        ])
        studio.editDynamicEffect(.init(effectID: descriptor.id, direction: 2, gradientWidth: 9,
                                       customValues: ["depth": .double(1.73), "obsolete": .int(77)]))
        let saved = try #require(studio.savedEffectPreset(for: descriptor))
        #expect(saved.direction == 8 && saved.gradientWidth == 5)
        #expect(saved.customValues == ["depth": .double(1.75), "count": .int(1)])
        try descriptor.validate(saved)
    }

    @Test func restoreHintAndFrameRateFollowSelectedDevice() throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        let template = try studio.registry.demo().template
        for seconds in [4, 7, 0] {
            let profile = DirectLightingProfile(wiredMaxFPS: 42, wirelessMaxFPS: 8, restoreDelay: .seconds(seconds))
            connect(try SimulatedDevice(template: template, directLightingProfile: profile), to: studio)
            #expect(studio.directLightingProfile == profile)
            #expect(studio.directMaxFPS == studio.device.map { profile.maxFPS(for: $0.identity.link) })
            if seconds == 0 { #expect(studio.lightingRestoreHint == nil) }
            else { #expect(studio.lightingRestoreHint?.contains("约 \(seconds) 秒") == true) }
        }
    }

    @Test func dynamicControlsPreserveLegacyDefaultsAndOptions() throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        connect(try SimulatedDevice(template: studio.registry.demo().template), to: studio)
        #expect(studio.dynamicEffectDescriptors == studio.effectDescriptors.map(\.asDynamic))
        for descriptor in studio.effectDescriptors {
            let dynamic = descriptor.asDynamic
            let parameters = LightingParameters(dynamic)
            #expect(studio.newDynamicEffect(dynamic) == DynamicEffectValue(studio.newEffect(descriptor.kind)))
            #expect(parameters.directions.map(\.code) == descriptor.directionOptions)
            #expect(parameters.widths.map(\.code) == descriptor.widthOptions)
            #expect(parameters.maxStops == descriptor.maxStops && parameters.paletteSize == descriptor.paletteSize)
        }
    }

    @Test func dynamicOnlyEffectsPreserveCustomSettingsAndRespectUnknownCodes() async throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        var template = try studio.registry.demo().template
        let slider = NumericSettingSpec(id: "depth", title: "深度", min: 0.25, max: 2, step: 0.25)
        let coded = DynamicEffectDescriptor(id: "sweep", title: "扫光", englishName: "Sweep",
                                            protocolCode: EffectKind.static.rawValue, params: [.singleColor])
        let layered = DynamicEffectDescriptor(id: "layered", title: "叠色", englishName: "Layered", params: [
            .colorMode, .background, .speed, .direction([.init(value: "up", code: 21, label: "向上")]),
            .width([.init(value: "12", label: "宽")]), .slider(slider),
        ])
        template.dynamicEffects = [coded, layered]
        let device = try SimulatedDevice(template: template)
        connect(device, to: studio)
        await studio.refreshStatus()
        #expect(studio.effectDescriptors.isEmpty)
        #expect(studio.reportedEffect == nil)
        #expect(studio.reportedDynamicEffect == coded)

        var value = studio.newDynamicEffect(layered)
        #expect(value.direction == 21 && value.gradientWidth == 12)
        #expect(value.customValues["depth"] == .double(0.25))
        value.customValues["depth"] = slider.effectValue(1.24)
        value.brightness = 46
        value.color = RGB(100, 50, 0)
        #expect(value.colorPreview(layout: template.layout).values.allSatisfy { $0 == RGB(46, 23, 0) })
        studio.editDynamicEffect(value)
        studio.toggleEditorBrightness()
        #expect(studio.editingDynamicEffect?.brightness == 0)
        await studio.liveEffectTask?.value
        #expect(await device.snapshot().dynamicEffect?.brightness == 0)
        studio.toggleEditorBrightness()
        await studio.liveEffectTask?.value
        #expect(studio.status.effect == nil)
        #expect(studio.reportedDynamicEffect == layered)
        #expect(studio.boardDynamicEffect == value)
        #expect(studio.lightingDraft == nil)
        studio.setBacklight(enabled: true, brightness: 33)
        await studio.operationTask?.value
        let applied = try #require(await device.snapshot().dynamicEffect)
        #expect(applied.brightness == 33 && applied.customValues["depth"] == .double(1.25))

        studio.status.effect = .max
        #expect(studio.unrecognizedEffectNotice == "设备正在使用未识别的灯效")
        #expect(studio.editingDynamicEffect == nil)
        #expect(!studio.canAdjustBacklight)
        studio.setBacklight(enabled: false)
        studio.previewEffect(studio.newEffect(.static))
        studio.selectDynamicEffect(coded)
        #expect(studio.editingDynamicEffect?.effectID == coded.id)
        #expect(studio.liveEffectTask == nil)
        #expect(studio.operationTask == nil && studio.effectPreviewTask == nil)
        #expect(await device.snapshot().dynamicEffect == applied)
    }
}
