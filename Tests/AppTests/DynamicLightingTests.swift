import DriverSimulated
import Foundation
import KeyboardKit
import Testing
@testable import LuthierApp

@MainActor
struct DynamicLightingTests {
    private func connect(_ device: SimulatedDevice, to studio: StudioModel) {
        let id = UUID()
        studio.demo = true
        studio.choices = [.init(id: id, device: device)]
        studio.selection = id
    }

    @Test func effectCardsRestoreLocalEditsAcrossSessionsAndResetOnlyTheCurrentEffect() throws {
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
        #expect(await device.snapshot().dynamicEffect?.effectID == coded.id)
        studio.toggleEditorBrightness()
        studio.setDynamicEffect(try #require(studio.editingDynamicEffect))
        await studio.operationTask?.value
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
        #expect(studio.operationTask == nil && studio.effectPreviewTask == nil)
        #expect(await device.snapshot().dynamicEffect == applied)
    }
}
