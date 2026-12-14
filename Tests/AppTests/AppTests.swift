import AppKit
import Carbon
import DriverSimulated
import HIDTransport
import KeyboardKit
import LightingEngine
import MacRemap
import OledStudio
import Testing
@testable import LuthierApp

@MainActor
struct KeymapWorkspaceTests {
    @Test func escapeShortcutsUsePhysicalHIDUsagesAndKeepTheirOrder() throws {
        let templates = try TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)).load().templates
        let full = try #require(templates.first { $0.capabilities.firmwareKeymap && $0.layout.keys.contains { $0.hidUsage == 0x4c } })
        let compact = try #require(templates.first { $0.formFactor == "61-key ANSI" })
        let shortcuts = KeymapWorkspace.escapeShortcuts(in: full.layout)
        #expect(shortcuts.map(\.title) == ["Del → Esc", "Backspace → Esc"])
        #expect(shortcuts.map(\.source.hidUsage) == [0x4c, 0x2a])
        #expect(shortcuts.map(\.source.macKeyCode) == [117, 51])
        #expect(shortcuts.first?.source.fwCode == 76)
        #expect(shortcuts.allSatisfy { $0.target.hidUsage == 0x29 })
        #expect(KeymapWorkspace.escapeShortcuts(in: compact.layout).map(\.title) == ["Backspace → Esc"])

        let delete = try #require(shortcuts.first?.source)
        #expect(FirmwareMapping(keyID: delete.id, layer: .base, action: 0).action == .disabled)
        #expect(FirmwareMapping(keyID: delete.id, layer: .fn, action: 0).action == .restoreDefault)
    }

    @Test func functionRowUsesLegendsForAllActiveDefaultActions() {
        let codes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        let legends = codes.map { RuleEvaluator.functionRow[$0].flatMap(KeymapWorkspace.functionRowLegend) }
        #expect(legends == ["sun.min", "sun.max", "rectangle.3.group", "magnifyingglass", nil, nil, "backward.end.fill", "playpause.fill", "forward.end.fill", "speaker.slash.fill", "speaker.wave.1.fill", "speaker.wave.3.fill"])
    }

    @Test func knobPickerKeepsZeroAsAPresetAndParsesCustomHex() {
        #expect(KnobOptions().knobPresets.map(\.code) ==
            [0xBB, 0xBC, 0xB8, 0xB7, 0xB4, 0xB5, 0x1E8, 0x1E9, 0x1F2, 0xBD, 0xBE, 0xC7, 0xC8, 0])
        #expect(KnobOptions().knobModes.count == 8)
        #expect(KeymapWorkspace.parseKnobAction(" 0X01e8 ") == 0x01e8)
        #expect(KeymapWorkspace.parseKnobAction("0000") == 0)
        for invalid in ["", "0x", "+1", "10000", "00GG"] {
            #expect(KeymapWorkspace.parseKnobAction(invalid) == nil)
        }
    }
}

@MainActor
struct StudioModelTests {
    @Test func shutdownWaitsForAnActiveLeaseToReturn() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = KeyframeClipStore(url: directory.appendingPathComponent("clips.json"))
        let (studio, simulator) = try demoStudio(StudioModel(workspaceNotifications: NotificationCenter(), clipStore: store))
        studio.startLighting(.init(mode: .paint, primary: RGB(0, 0, 0), secondary: RGB(0, 0, 0), speed: 1))
        try await wait { studio.directState == .running && !studio.busy }

        await studio.prepareToQuit()

        #expect(studio.directState == .stopped)
        #expect(await simulator.snapshot().status.directLighting == false)
        #expect(!studio.canWriteHardware)
    }

    @Test func colorPreviewCoalescesChangesAndOnlyWritesRAM() async throws {
        let (studio, simulator) = try demoStudio()
        let first = LightingEffect(kind: .static, color: RGB(10, 0, 0))
        let latest = LightingEffect(kind: .static, color: RGB(20, 30, 40))
        studio.previewEffect(first)
        let preview = try #require(studio.effectPreviewTask)
        studio.previewEffect(latest)
        #expect(studio.effectPreviewTask == preview)
        #expect(studio.pendingEffect == latest)
        #expect(await simulator.snapshot().effect != first)
        // The preview joins the hardware operation, including its mirror refresh.
        await preview.value
        let applied = await simulator.snapshot()
        #expect(applied.effect == latest)
        #expect(applied.dirtyRAM)
        #expect(studio.mirror?.lighting == latest)
        #expect(studio.isDirty)

        studio.previewEffect(first)
        let cancelled = try #require(studio.effectPreviewTask)
        studio.cancelEffectPreview()
        await cancelled.value
        #expect(cancelled.isCancelled)
        #expect(await simulator.snapshot().effect == latest)
        #expect(studio.mirror?.lighting == latest && studio.isDirty)
    }

    @Test func sleepRestoresDirectLightingAndWakeUnblocksControls() async throws {
        let workspace = NotificationCenter()
        let studio = StudioModel(workspaceNotifications: workspace)
        studio.demo = true
        await studio.start()
        let simulator = try #require(studio.device as? SimulatedDevice)
        #expect(!studio.busy && studio.canWriteHardware)
        #expect(studio.status.firmware == "sim.1.0")
        #expect(await simulator.snapshot().clock != nil)
        studio.startLighting(.init(mode: .paint, primary: RGB(0, 0, 0), secondary: RGB(0, 0, 0), speed: 1))
        try await wait { studio.directState == .running && !studio.busy }

        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await wait { studio.directState == .restoring }
        #expect(studio.restorationStartedAt != nil)
        #expect(!studio.canWriteHardware)
        try await wait { studio.directState == .stopped }
        #expect(await simulator.snapshot().status.directLighting == false)
        #expect(!studio.canWriteHardware)

        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await wait { studio.canWriteHardware }
    }

    @Test func reboundChoiceMatchesSerialAndTemplateAndPrefersWired() throws {
        let templates = try TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)).load().templates
        let template = try #require(templates.first)
        let otherTemplate = try #require(templates.dropFirst().first)
        func choice(_ link: DeviceLink, _ serial: String, template: KeyboardTemplate) -> StudioModel.DeviceChoice {
            StudioModel.DeviceChoice(id: UUID(), device: ReboundDevice(template: template,
                identity: DeviceIdentity(link: link, vid: 1, pid: link == .wired ? 1 : 2, serial: serial)))
        }
        let wired = choice(.wired, "DEVICE-1", template: template)
        let receiver = choice(.receiver, "DEVICE-1", template: template)
        let wrongSerial = choice(.wired, "DEVICE-2", template: template)
        let wrongTemplate = choice(.wired, "DEVICE-1", template: otherTemplate)
        let preferred = StudioModel.DeviceKey(wired.device)
        #expect(StudioModel.reboundChoice(in: [wrongSerial, wrongTemplate, receiver], preferred: preferred)?.id == receiver.id)
        #expect(StudioModel.reboundChoice(in: [wrongTemplate, receiver, wired], preferred: preferred)?.id == wired.id)
        #expect(StudioModel.reboundChoice(in: [wrongSerial, wrongTemplate], preferred: preferred)?.id == wrongSerial.id)
    }

    @Test func themeChangesKeepBothLightingColors() throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults)
        let primary = RGB(12, 34, 56)
        let secondary = RGB(210, 190, 80)
        studio.lightPrimary = primary
        studio.lightSecondary = secondary
        for theme in [AppTheme.obsidianPro, .sakuraCream, .obsidianPro] {
            studio.theme = theme
            #expect(studio.lightPrimary == primary && studio.lightSecondary == secondary)
            #expect(defaults.string(forKey: "luthier.appearance") == theme.rawValue)
        }
    }

    @Test func directActivityAllowsLiveBrightnessAndYieldsToBacklightChanges() async throws {
        let (studio, simulator) = try demoStudio()
        let key = try #require(studio.template?.layout.keys.first { $0.ledId != nil })
        let color = RGB(200, 100, 40)
        try await simulator.setEffect(studio.newEffect(.static))
        await studio.refreshStatus()
        studio.startLighting(.init(mode: .paint, primary: color, secondary: RGB(0, 0, 0), speed: 1,
                                   paint: [key.id: color]))
        try await wait { studio.directState == .running && !studio.busy && studio.liveColors[key.id] == color }
        #expect(studio.canWriteHardware)
        studio.setDirectBrightness(0.25)
        try await wait { studio.liveColors[key.id] == RGB(50, 25, 10) }
        #expect(studio.directBrightness == 0.25)
        #expect(await simulator.snapshot().colors[key.id] == RGB(50, 25, 10))
        studio.setBacklight(enabled: true, brightness: 25)
        await studio.operationTask?.value
        #expect(studio.hardwareActivity == .idle)
        #expect(await simulator.snapshot().effect?.brightness == 25)
        #expect(studio.errorMessage == nil)
        #expect(studio.canWriteHardware)
    }

    @Test func boardCommandsAndLiveModesAutomaticallyYieldToEachOther() async throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        let simulator = try SimulatedDevice(template: studio.registry.demo().template)
        studio.demo = true
        let id = UUID()
        studio.choices = [.init(id: id, device: simulator)]
        studio.selection = id
        await studio.refreshStatus()
        let spectrum = DualSlotInteractionEngine.Mode.spectrum(style: simulator.defaultStyle)
        func play() async throws {
            studio.startLighting(.init(mode: .paint, primary: RGB(80, 20, 0), secondary: RGB(0, 0, 0), speed: 1))
            await studio.operationTask?.value
            try #require(studio.hardwareActivity == .directLighting && studio.oledMode == nil)
        }
        try await play()
        studio.setInteraction(spectrum)
        await studio.operationTask?.value
        #expect(!studio.isDirect && studio.isSpectrumActive)
        try await play()
        studio.selectDynamicEffect(EffectKind.rainbow.descriptor.asDynamic)
        await studio.liveEffectTask?.value
        #expect(studio.hardwareActivity == .idle && studio.isBoardDirty)
        #expect(await simulator.snapshot().effect?.kind == .rainbow)

        try await play()
        studio.saveKeyboard()
        await studio.operationTask?.value
        #expect(studio.hardwareActivity == .idle && !studio.isBoardDirty)
        #expect(await simulator.snapshot().flashSaves == 1)

        try await play()
        studio.selectProfile(2)
        await studio.operationTask?.value
        #expect(studio.hardwareActivity == .idle && studio.activeProfile == 2)

        try await play()
        let key = try #require(simulator.template.layout.keys.first { $0.id == "KeyA" })
        studio.setMapping(key: key, layer: .base, action: .disabled)
        await studio.operationTask?.value
        #expect(studio.hardwareActivity == .idle)
        #expect(studio.boardMappings.contains { $0.keyID == key.id && $0.action == .disabled })
        studio.setInteraction(spectrum)
        await studio.operationTask?.value
        #expect(studio.isSpectrumActive)
        studio.discardKeyboard()
        await studio.operationTask?.value
        #expect(studio.hardwareActivity == .idle && studio.boardMappings.isEmpty)

        try await play()
        studio.showNative(1)
        await studio.operationTask?.value
        #expect(studio.hardwareActivity == .idle && studio.activeNativePreset == 1)
        #expect(studio.errorMessage == nil)
    }

    @Test func onboardMuteAndMenuSwitchKeepTheAppliedColorsAndRestoreBrightness() async throws {
        let (studio, simulator) = try demoStudio()
        var effect = studio.newEffect(.breathing)
        effect.color = RGB(33, 77, 15)
        effect.secondaryColor = RGB(1, 103, 211)
        effect.brightness = 37
        studio.setEffect(effect)
        try await wait { !studio.busy }
        studio.toggleEditorBrightness()
        try await wait { !studio.busy }
        #expect(await simulator.snapshot().effect?.brightness == 0)
        studio.setEffect(studio.quickEffect(.quicksand))
        try await wait { !studio.busy }
        studio.toggleEditorBrightness()
        try await wait { !studio.busy }
        let applied = try #require(await simulator.snapshot().effect)
        #expect(applied.kind == .quicksand && applied.brightness == 37)
        #expect(applied.color == effect.color && applied.secondaryColor == effect.secondaryColor)
        studio.draftEffect = studio.newEffect(.rainbow)
        studio.toggleEditorBrightness()
        #expect(studio.draftEffect?.brightness == 0)
        await studio.liveEffectTask?.value
        let muted = try #require(await simulator.snapshot().effect)
        #expect(muted.kind == .rainbow && muted.brightness == 0)
        #expect(studio.lightingDraft == nil)
    }

    @Test func oledNativeDisplayAndCustomPreviewsAreIndependent() async throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, simulator) = try demoStudio(StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults))
        let spec = try #require(studio.template?.oled)
        let first = try #require(spec.slots.first?.id)
        let asset = try #require(OledLibraryStore.builtIns.first)
        studio.assets = [asset]
        #expect(studio.actionableOledSlots.isEmpty)
        studio.assignAsset(asset.id, to: first)
        studio.previewOledSlot(first)
        studio.showNative(1)
        try await wait { !studio.busy }
        #expect(studio.showingNative(1))
        #expect(studio.activeOledSlot == nil && studio.oledPreviewSlot == nil)
        #expect(studio.previewNativePreset == spec.presetDescriptor(at: 1))
        #expect(studio.selectedOledAsset == nil)
        studio.previewOledAsset(asset.id)
        #expect(studio.previewNativePreset == nil && studio.selectedOledAsset == asset)
        #expect(studio.showingNative(1))
        studio.previewOledSlot(first)
        #expect(studio.oledPreviewSlot == first && studio.previewNativePreset == nil)
        studio.unassignOledSlot(first)
        #expect(studio.oledPreviewSlot == nil && studio.selectedOledAsset == asset)
        #expect(studio.actionableOledSlots.isEmpty)
        #expect(await simulator.snapshot().status.oledSlot == 1)
        let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults)
        reopened.choices = studio.choices
        reopened.selection = studio.selection
        reopened.assets = [asset]
        #expect(reopened.assignedAsset(first) == nil)
        studio.showSlot(first)
        try await wait { !studio.busy }
        #expect(studio.activeNativePreset == nil && studio.activeOledSlot == first)
    }

    @Test func oledInteractionUsesFirstSlotForIdleAndSecondForTrigger() throws {
        let (studio, _) = try demoStudio()
        var spec = try #require(studio.template?.oled)
        #expect(spec.dualSlotMode(duration: 15, trigger: .enter, synced: { _ in true }) ==
            .dualSlot(active: spec.slots[1].id, idle: spec.slots[0].id, duration: .seconds(15), trigger: .enter))
        #expect(spec.dualSlotMode(duration: 0, trigger: .screen, synced: { _ in true }) == nil)
        #expect(spec.dualSlotMode(duration: 16, trigger: .knob, synced: { _ in true }) == nil)
        #expect(spec.dualSlotMode(duration: 3, trigger: .enter, synced: { $0 == spec.slots[0].id }) == nil)
        #expect(spec.dualSlotMode(duration: 3, trigger: .enter, synced: { $0 == spec.slots[1].id }) == nil)
        spec.slots = Array(spec.slots.prefix(1))
        #expect(spec.dualSlotMode(duration: 1, trigger: .screen, synced: { _ in true }) == nil)
    }

    @Test func dualSlotSupportsFractionalSecondsSwappedRolesAndSavedPreferences() throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, _) = try demoStudio(StudioModel(defaults: defaults))
        let spec = try #require(studio.template?.oled)
        let a = spec.slots[0].id, b = spec.slots[1].id
        #expect(studio.dualSlotTrigger == .typing && studio.dualSlotDurationSeconds == 5 && !studio.dualSlotSwapped)
        #expect(studio.dualSlotPlaybackMode == .continuous && studio.dualSlotFinishCycle && studio.dualSlotOneShotRetrigger == .ignore)
        let options = DualSlotOptions(playbackMode: .oneShot, cycleDuration: .milliseconds(4800), oneShotRetrigger: .queueOne)
        #expect(spec.dualSlotMode(durationSeconds: 5, trigger: .typing, swapped: true, options: options, synced: { _ in true }) ==
            .dualSlot(active: a, idle: b, duration: .seconds(5), trigger: .typing, options: options))
        #expect(spec.dualSlotMode(durationSeconds: 4.8, trigger: .typing, synced: { _ in true }) ==
            .dualSlot(active: b, idle: a, duration: .milliseconds(4800), trigger: .typing))
        #expect(spec.dualSlotMode(durationSeconds: 4.8016, trigger: .knob, swapped: true, synced: { _ in true }) ==
            .dualSlot(active: a, idle: b, duration: .milliseconds(4802), trigger: .knob))
        #expect(spec.dualSlotMode(durationSeconds: 4.8, trigger: .typing, swapped: true, synced: { $0 == a }) == nil)
        for value in [0.5, 30] {
            #expect(spec.dualSlotMode(durationSeconds: value, trigger: .typing, synced: { _ in true }) != nil)
        }
        for value in [0.49, 30.01, .nan, .infinity] {
            #expect(spec.dualSlotMode(durationSeconds: value, trigger: .typing, synced: { _ in true }) == nil)
        }
        studio.dualSlotSwapped = true
        studio.dualSlotDurationSeconds = 4.8
        studio.dualSlotTrigger = .screen
        studio.dualSlotPlaybackMode = .oneShot
        studio.dualSlotFinishCycle = false
        studio.dualSlotOneShotRetrigger = .queueOne
        let restored = StudioModel(defaults: defaults)
        #expect(restored.dualSlotPlaybackMode == .oneShot && !restored.dualSlotFinishCycle && restored.dualSlotOneShotRetrigger == .queueOne)
        #expect(restored.dualSlotTrigger == .screen && restored.dualSlotDurationSeconds == 4.8 && restored.dualSlotSwapped)
        restored.dualSlotDurationSeconds = 32
        #expect(restored.dualSlotDurationSeconds == 30)
    }

    @Test func oledSyncSelectionDefaultsToAllAndKeepsOneSlotSelected() {
        var selection = OledSyncSelection(["A", "B"])
        #expect(selection.selected == ["A", "B"])
        #expect(selection.title == "一键同步槽位 A + 槽位 B")
        selection.toggle("B")
        #expect(selection.title == "同步槽位 A 到键盘")
        selection.toggle("A")
        #expect(selection.selected == ["A"])
        selection.toggle("B")
        selection.toggle("A")
        #expect(selection.title == "同步槽位 B 到键盘")
        selection.update(["A", "B", "C"])
        #expect(selection.selected == ["B", "C"])
        selection.update(["A", "C"])
        #expect(selection.selected == ["C"])
    }

    @Test func cancelledUploadKeepsOwnershipUntilRetryAndReplacesPolling() async throws {
        let (studio, _) = try demoStudio()
        let slot = try #require(studio.template?.oled?.slots.first?.id)
        let asset = try #require(OledLibraryStore.builtIns.first)
        studio.startStatusPolling(choice: studio.selection)
        let initialPoll = try #require(studio.statusTask)
        studio.syncOledSlots([(slot, asset)], showAfterSync: false)
        let cancelled = try #require(studio.uploadTask)
        let job = try #require(studio.syncJob)
        #expect(initialPoll.isCancelled && studio.statusTask == nil)
        let local = DynamicEffectValue(studio.newEffect(.rainbow))
        studio.applyDynamicEffectLive(local, immediate: true)
        studio.showNative(1)
        studio.selectProfile(2)
        studio.startLighting(.init(mode: .paint, primary: RGB(0, 0, 0), secondary: RGB(0, 0, 0), speed: 1))
        #expect(!studio.canWriteHardware && studio.operationTask == nil)
        #expect(studio.liveEffectTask == nil && studio.editingDynamicEffect == local)
        #expect(!cancelled.isCancelled && studio.uploadTask == cancelled)
        studio.cancelUpload()
        studio.syncOledSlots([(slot, asset)], showAfterSync: false)
        #expect(studio.message == "正在同步，请先取消")
        #expect(studio.uploadTask == cancelled && studio.syncJob == job)
        await cancelled.value
        #expect(studio.syncJob?.items.first?.state == .cancelled)
        let resumedPoll = try #require(studio.statusTask)

        studio.syncOledSlots([(slot, asset)], showAfterSync: false)
        let retry = try #require(studio.uploadTask)
        #expect(resumedPoll.isCancelled && studio.statusTask == nil)
        #expect(studio.syncJob?.id != job.id && studio.uploadProgress == nil)
        await retry.value
        let progress = try #require(studio.uploadProgress)
        #expect(progress.completedPackets > 0)
        #expect(studio.uploadTask == nil && studio.syncJob?.items.first?.state == .succeeded)
        #expect(studio.mirror?.oledReceipts[slot] == asset.receipt)
        let poll = try #require(studio.statusTask)
        studio.startStatusPolling(choice: studio.selection)
        #expect(poll.isCancelled && studio.statusTask?.isCancelled == false)
    }

    @Test func oledPreflightSkipsRestoredSettingsButNeverAnInterruptedSlot() async throws {
        let suite = "LuthierTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, simulator) = try demoStudio(StudioModel(defaults: defaults))
        let slot = try #require(studio.template?.oled?.slots.first?.id)
        var asset = try #require(OledLibraryStore.builtIns.first)
        studio.mirror = .init(serial: "TEST")
        studio.mirror?.oledReceipts[slot] = asset.receipt
        asset.recipeRevision += 6
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: slot)
        #expect(studio.isOledSynced(slot))
        studio.syncOledSlots([(slot, asset)], showAfterSync: false)
        #expect(studio.uploadTask == nil && studio.syncJob == nil)
        #expect(await simulator.snapshot().oledSlots.isEmpty)
        studio.mirror?.interruptedOledSlots = [slot]
        #expect(!studio.isOledSynced(slot))
        studio.syncOledSlots([(slot, asset)], showAfterSync: false)
        let retry = try #require(studio.uploadTask)
        await retry.value
        #expect(await simulator.snapshot().oledSlots[slot]?.receipt == asset.receipt)
        studio.mirror?.interruptedOledSlots = [slot]
        studio.unassignOledSlot(slot)
        studio.resetInterruptedSlot(slot)
        await studio.uploadTask?.value
        let blank = try #require(await simulator.snapshot().oledSlots[slot])
        #expect(blank.frames.count == 1 && blank.receipt == nil && blank.frames[0].rgba.prefix(4) == [0, 0, 0, 255])
        #expect(studio.interruptedSlots.isEmpty && studio.assets == [asset])
        #expect(await simulator.snapshot().flashSaves == 0)
    }

    @Test func legacyOledTimingRequiresAnUninterruptedMatchingReceipt() throws {
        let suite = "LuthierTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, _) = try demoStudio(StudioModel(defaults: defaults))
        let slot = try #require(studio.template?.oled?.slots.last?.id)
        let asset = OledAssetSummary(id: "56-B", name: "56-B", frameCount: 120, durationMs: 4800,
                                     contentRevision: 1, recipe: .init(trimStart: 20), frameDelays: Array(repeating: 40, count: 120))
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: slot)
        studio.mirror = .init(serial: "LEGACY")
        studio.mirror?.oledReceipts[slot] = asset.receipt
        #expect(studio.uploadedTiming(slot) == OledSlotUploadTiming(frameCount: 100, totalDelayMs: 4000, averageDelayMs: 40))
        #expect(studio.mirror?.oledSlotTimings.isEmpty == true)

        studio.mirror?.interruptedOledSlots = [slot]
        #expect(studio.uploadedTiming(slot) == nil)
        studio.mirror?.interruptedOledSlots = []
        #expect(studio.uploadedCycleMs(slot) == 4000)
        studio.assets[0].recipe.playbackSpeed = 4
        studio.assets[0].recipeRevision += 1
        #expect(studio.uploadedTiming(slot) == nil)
    }

    @Test func oledSyncKeepsFirstSlotWhenSecondIsCancelledAndRetried() async throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults)
        studio.demo = true
        let template = try studio.registry.demo().template
        // Leave time for the main actor to observe partial progress during offscreen rendering.
        let simulator = try SimulatedDevice(template: template, uploadStepDelay: .milliseconds(150))
        let id = UUID()
        studio.choices = [.init(id: id, device: simulator)]
        studio.selection = id
        let slots = try #require(studio.template?.oled?.slots)
        let first = try #require(slots.first?.id)
        let second = try #require(slots.dropFirst().first?.id)
        let assets = OledLibraryStore.builtIns
        let secondAsset = assets[2]
        studio.assets = assets
        studio.assignAsset(assets[0].id, to: first)
        studio.assignAsset(secondAsset.id, to: second)
        #expect(!studio.isOledSynced(first))
        #expect(studio.actionableOledSlots == [first, second])
        studio.previewOledSlot(first)
        #expect(studio.selectedOledAssetID == assets[0].id)
        #expect(studio.activeOledSlot == nil)
        #expect(await simulator.snapshot().selectedSlot == nil)
        studio.syncOledSlots([(first, assets[0]), (second, secondAsset)])
        studio.unassignOledSlot(second)
        #expect(studio.assignedAsset(second) == secondAsset)
        try await wait {
            guard let state = studio.syncJob?.items.first(where: { $0.slotID == second })?.state,
                  case let .uploading(progress, _) = state else { return false }
            return progress.completedPackets > 0
        }
        #expect(!studio.actionableOledSlots.contains(second))
        let finished = try #require(studio.syncJob?.items.first { $0.slotID == first })
        #expect(finished.state == .succeeded)
        let progress = try #require(studio.uploadProgress)
        studio.cancelUpload()
        studio.syncOledSlots([(second, secondAsset)])
        #expect(studio.uploadProgress == progress)
        await studio.uploadTask?.value
        #expect(!studio.isUploading)
        #expect(studio.syncJob?.items.first { $0.slotID == first } == finished)
        #expect(studio.syncJob?.items.first { $0.slotID == second }?.state == .cancelled)
        #expect(studio.interruptedSlots == [second])
        #expect(studio.actionableOledSlots == [second])
        let savedFirst = try #require(await simulator.snapshot().oledSlots[first])
        #expect(studio.canWriteHardware)

        studio.syncOledSlots([(second, secondAsset)])
        await studio.uploadTask?.value
        #expect(!studio.isUploading)
        #expect(studio.syncJob?.items.first { $0.slotID == first } == finished)
        #expect(studio.syncJob?.items.first { $0.slotID == second }?.state == .succeeded)
        #expect(studio.interruptedSlots.isEmpty)
        #expect(studio.oledPreviewSlot == second)
        #expect(await simulator.snapshot().oledSlots[first] == savedFirst)
        #expect(await simulator.snapshot().oledSlots[second] != nil)
        #expect(studio.mirror?.oledReceipts[first] == assets[0].receipt)
        #expect(studio.mirror?.oledReceipts[second] == secondAsset.receipt)
        #expect(studio.isOledSynced(first) && studio.isOledSynced(second))
        #expect(studio.actionableOledSlots.isEmpty)
        studio.assets[0].recipe.brightness = 0.8
        studio.assets[0].recipeRevision += 1
        #expect(!studio.isOledSynced(first))
        #expect(studio.actionableOledSlots == [first])
        studio.assignAsset(assets[0].id, to: second)
        #expect(!studio.isOledSynced(second))
    }

    @Test func rotationRespectsInterruptedSlotsAndRestoresPerDevice() async throws {
        let suite = "LuthierTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, simulator) = try demoStudio(StudioModel(defaults: defaults))
        let asset = try #require(OledLibraryStore.builtIns.first)
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: "A")
        studio.assignAsset(asset.id, to: "B")
        studio.rotation = .init(selected: true, random: false, seconds: 30)
        #expect(studio.configuredDualSlotMode == nil)
        studio.syncOledSlots([("A", asset), ("B", asset)])
        await studio.uploadTask?.value
        #expect(studio.isRotating && !studio.isInteractionActive)
        #expect(await simulator.snapshot().selectedSlot == "A")
        try await studio.stopInteraction()
        studio.mirror?.interruptedOledSlots = ["B"]
        await studio.restoreDualSlotIfReady()
        #expect(!studio.isRotating && studio.configuredDualSlotMode == nil)
        studio.mirror?.interruptedOledSlots = []
        #expect(studio.scheduleDualSlotRecovery(after: TransportError.nak))
        studio.retryDualSlotIfNeeded()
        await studio.operationTask?.value
        #expect(studio.isRotating)
        studio.setDualSlotEnabled(false)
        await studio.operationTask?.value
        #expect(!studio.isRotating)
        let (restored, _) = try demoStudio(StudioModel(defaults: defaults))
        #expect(restored.rotation.selected && restored.rotation.seconds == 30 && !restored.dualSlotEnabled)
    }

    @Test func dualSlotAutoStartsRestoresAndHonorsExplicitOptOut() async throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, simulator) = try demoStudio(StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults))
        let spec = try #require(studio.template?.oled)
        let a = spec.slots[0].id, b = spec.slots[1].id
        let asset = try #require(OledLibraryStore.builtIns.first)
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: a)
        studio.assignAsset(asset.id, to: b)
        studio.syncOledSlots([(a, asset)])
        await studio.uploadTask?.value
        #expect(!studio.isInteractionActive)
        studio.syncOledSlots([(b, asset)])
        await studio.uploadTask?.value
        try #require(studio.isInteractionActive)
        #expect(await simulator.snapshot().selectedSlot == a)
        let key = try #require(studio.template?.layout.keys.first?.id)
        try await simulator.emit(.keys(layer: .base, pressed: [key]))
        for _ in 0..<100 {
            if await simulator.snapshot().selectedSlot == b { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await simulator.snapshot().selectedSlot == b)
        studio.syncOledSlots([(a, asset)], showAfterSync: false)
        await studio.uploadTask?.value
        #expect(studio.isInteractionActive)
        try await studio.stopInteraction()
        // A radio drop can strand the display on B without a USB removal event.
        try await simulator.showSlot(b)
        #expect(studio.scheduleDualSlotRecovery(after: TransportError.nak))
        studio.retryDualSlotIfNeeded()
        await studio.operationTask?.value
        #expect(studio.isInteractionActive && !studio.dualSlotRecoveryPending)
        #expect(await simulator.snapshot().selectedSlot == a)
        try await studio.stopInteraction()
        #expect(studio.scheduleDualSlotRecovery(after: TransportError.disconnected))
        studio.setDualSlotEnabled(false)
        studio.retryDualSlotIfNeeded()
        #expect(!studio.dualSlotRecoveryPending && studio.operationTask == nil)
        #expect(!studio.scheduleDualSlotRecovery(after: TransportError.nak))
        await studio.operationTask?.value
        studio.syncOledSlots([(b, asset)])
        await studio.uploadTask?.value
        #expect(!studio.isInteractionActive)
        let restored = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults)
        restored.demo = true
        restored.choices = studio.choices
        restored.selection = studio.selection
        restored.assets = studio.assets
        await restored.refreshMirror()
        await restored.restoreDualSlotIfReady()
        #expect(!restored.dualSlotEnabled && !restored.isInteractionActive)
        restored.setDualSlotEnabled(true)
        await restored.operationTask?.value
        #expect(restored.isInteractionActive)
        try await restored.stopInteraction()
    }

    @Test func dualSlotRequiresSyncedAssetsAndStopsWhenEitherIsUnassigned() async throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, simulator) = try demoStudio(StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults))
        let spec = try #require(studio.template?.oled)
        let a = spec.slots[0].id
        let b = spec.slots[1].id
        let asset = try #require(OledLibraryStore.builtIns.first)
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: a)
        studio.assignAsset(asset.id, to: b)
        let mode = try #require(spec.dualSlotMode(duration: 2, trigger: .enter, synced: { _ in true }))
        studio.setInteraction(mode)
        #expect(!studio.isInteractionActive && !studio.busy)
        studio.showNative(1)
        try await wait { !studio.busy }
        studio.syncOledSlots([(a, asset), (b, asset)], showAfterSync: false)
        try await wait { !studio.isUploading }
        #expect(await simulator.snapshot().status.oledSlot == 1)
        for slot in [a, b] {
            studio.previewOledSlot(a)
            studio.setInteraction(mode)
            try await wait { studio.isInteractionActive && !studio.busy }
            #expect(studio.dualSlotTrigger == .enter && studio.dualSlotDurationSeconds == 2 && !studio.dualSlotSwapped)
            studio.unassignOledSlot(slot)
            try await wait { !studio.busy }
            #expect(studio.oledMode == nil)
            #expect(studio.oledPreviewSlot == nil)
            #expect(studio.assignedAsset(slot) == nil)
            studio.assignAsset(asset.id, to: slot)
        }
    }

    @Test func profileSwitchClearsDraftWithoutEventSourceSubscription() async throws {
        let (studio, _) = try demoStudio()
        studio.draftEffect = studio.newEffect(.rainbow)
        studio.switchProfile(2, saving: false)
        try await wait { !studio.busy }
        #expect(studio.activeProfile == 2)
        #expect(studio.draftEffect == nil)
    }

    @Test func oledAssignmentsPersistPerTemplate() throws {
        let suite = "LuthierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (studio, original) = try demoStudio(StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults))
        let slots = try #require(original.template.oled?.slots)
        let first = try #require(slots.first?.id)
        let second = try #require(slots.dropFirst().first?.id)
        let templates = try studio.registry.templates.load().templates
        let otherTemplate = try #require(templates.first { $0.id != original.template.id && $0.oled?.slots == slots })
        let alternative = try SimulatedDevice(template: otherTemplate)
        let alternativeID = UUID()
        studio.choices.append(.init(id: alternativeID, device: alternative))
        let assets = OledLibraryStore.builtIns
        studio.assets = assets
        studio.assignAsset(assets[0].id, to: first)
        studio.assignAsset(assets[1].id, to: second)
        studio.selection = alternativeID
        #expect(studio.assignedAsset(first) == nil && studio.assignedAsset(second) == nil)
        studio.assignAsset(assets[1].id, to: first)

        let reopened = StudioModel(workspaceNotifications: NotificationCenter(), defaults: try #require(UserDefaults(suiteName: suite)))
        reopened.choices = studio.choices
        reopened.assets = assets
        reopened.selection = studio.choices.first?.id
        #expect(reopened.assignedAsset(first)?.id == assets[0].id)
        #expect(reopened.assignedAsset(second)?.id == assets[1].id)
        reopened.selection = alternativeID
        #expect(reopened.assignedAsset(first)?.id == assets[1].id)
        #expect(reopened.assignedAsset(second) == nil)
    }

    @Test func deletingDemoRemapRuleSupportsUndoAndRedoWithoutPersistence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MacRemapStore(url: directory.appendingPathComponent("rules.json"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), remapStore: store)
        studio.demo = true
        let rule = HostRemapRule(input: .init(keyCode: 18, modifiers: .command), action: .missionControl,
                                 appScope: ["com.example.editor"], enabled: false)
        studio.remapConfig.customRules = [rule]
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(studio.removeRule(rule.id, undoManager: undo))
        undo.endUndoGrouping()
        #expect(try store.load().customRules.isEmpty)
        #expect(studio.message?.contains("撤销") == true)
        undo.undo()
        #expect(studio.demoRemap.customRules == [rule])
        #expect(try store.load().customRules.isEmpty)
        #expect(studio.message?.contains("重做") == true)
        undo.redo()
        #expect(studio.demoRemap.customRules.isEmpty)
        #expect(try store.load().customRules.isEmpty)
    }

    private struct ReboundDevice: KeyboardDevice {
        let template: KeyboardTemplate
        let identity: DeviceIdentity
        func readStatus() -> DeviceStatus { DeviceStatus() }
        func capability<C>(_ type: C.Type) -> C? { nil }
    }

    @Test func functionKeyDiagnosticsCorrelateInEitherOrderDespiteDifferentModifiers() throws {
        let (studio, _) = try demoStudio()
        let input = KeyCombo(keyCode: UInt16(kVK_F1))
        let layout = try #require(studio.template?.layout)
        let key = try #require(layout.keys.first { $0.macKeyCode == input.keyCode })
        let action = MacAction.openApp(bundleID: "com.example.editor", name: "Editor")
        let rule = HostRemapRule(input: input, action: action)
        studio.demo = false
        studio.axTrusted = true
        studio.inputMonitoringGranted = true
        studio.tapRunning = true
        studio.remapConfig.l2Enabled = true
        studio.remapConfig.customRules = [rule]
        studio.handleTap(.postAccessDenied)
        #expect(studio.readiness(for: rule) == .activeOnMac)
        #expect(studio.resolver(layout).resolve(key).finalAction == action)
        for tapFirst in [true, false] {
            studio.testingInput = true
            if !tapFirst { studio.inspectPhysical(key, layer: .base, modifiers: .function) }
            studio.handleTap(.diagnostic(input, .perform(action), rawFlags: "0x800000 Fn", timestamp: 42))
            #expect(studio.diagnostic?.status == "等待派发")
            studio.handleTap(.submitted(action))
            if tapFirst { studio.inspectPhysical(key, layer: .base, modifiers: .function) }
            #expect(studio.diagnostic?.physical == key)
            #expect(studio.diagnostic?.resolved?.input?.modifiers == .function)
            #expect(studio.diagnostic?.input == input)
            #expect(studio.diagnostic?.decision == .perform(action))
            #expect(studio.diagnostic?.rawFlags == "0x800000 Fn")
            #expect(studio.diagnostic?.status == "已提交派发")
            studio.handleTap(.failed("前一次失败", inputTimestamp: 41))
            #expect(studio.diagnostic?.status == "已提交派发")
            studio.handleTap(.failed("本次失败", inputTimestamp: 42))
            #expect(studio.diagnostic?.status == "本次失败")
            studio.testingInput = false
        }
    }

    @Test func demoDiagnosticsAreScopedToTestPopover() throws {
        let (studio, _) = try demoStudio()
        let key = try #require(studio.template?.layout.keys.first { $0.macKeyCode != nil && !$0.fnReserved })
        let input = KeyCombo(keyCode: try #require(key.macKeyCode), modifiers: .command)
        let rule = HostRemapRule(input: input, action: .spotlight)
        #expect(studio.saveRule(rule) == .simulated)
        studio.inspectPhysical(key, layer: .base, modifiers: .command)
        #expect(studio.diagnostic == nil)
        studio.testingInput = true
        studio.inspectPhysical(key, layer: .base, modifiers: .command)
        #expect(studio.diagnostic?.resolved?.matchedRuleID == rule.id)
        #expect(studio.diagnostic?.resolved?.finalAction == .spotlight)
        #expect(studio.diagnostic?.decision == nil)
        #expect(!studio.tapRunning)
        studio.testingInput = false
        #expect(studio.diagnostic == nil)
    }

    private func demoStudio(_ studio: StudioModel = StudioModel(workspaceNotifications: NotificationCenter()))
        throws -> (StudioModel, SimulatedDevice) {
        studio.demo = true
        let simulator = try #require(try studio.registry.demo() as? SimulatedDevice)
        let id = UUID()
        studio.choices = [.init(id: id, device: simulator)]
        studio.selection = id
        return (studio, simulator)
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}
