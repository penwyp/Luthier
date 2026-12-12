import Foundation
import KeyboardKit
import LightingEngine

enum PlaybackSource: Equatable {
    case shader(PerKeyShaderMode), clip(UUID)

    init(_ settings: LightingScheduler.Settings) {
        if settings.mode == .keyframeClip, let clip = settings.clip { self = .clip(clip.id) }
        else { self = .shader(settings.mode) }
    }
}

enum LightingPlayback: Equatable {
    case onboard, starting, playing(PlaybackSource), restoring, failed(String)
}

// Keep a single draft. Projecting all effects into the old enum would lose
// driver-defined effect IDs and slider values, even when editing brightness.
enum LightingDraft {
    case legacy(LightingEffect)
    case dynamic(DynamicEffectValue)
}

extension DynamicEffectDescriptor {
    var legacyKind: EffectKind? { EffectKind.allCases.first { String(describing: $0) == id } }
}

extension NumericSettingSpec {
    func effectValue(_ value: Double) -> SettingValue {
        let number = snapped(value)
        if Int(exactly: min) != nil, Int(exactly: step) != nil, let integer = Int(exactly: number) {
            return .int(integer)
        }
        return .double(number)
    }
}

struct LightingParameters {
    struct Choice {
        let code: UInt8
        let label: String

        init?(_ item: OptionItem) {
            guard let number = item.code ?? Int(item.value), let code = UInt8(exactly: number) else { return nil }
            self.code = code
            label = item.label
        }
    }

    var hasSingleColor = false
    var supportsColorMode = false
    var hasBackground = false
    var hasSpeed = false
    var directions: [Choice] = []
    var widths: [Choice] = []
    var maxStops = 0
    var paletteSize = 0
    var sliders: [NumericSettingSpec] = []

    init(_ descriptor: DynamicEffectDescriptor) {
        for parameter in descriptor.params {
            switch parameter {
            case .singleColor: hasSingleColor = true
            case .colorMode: supportsColorMode = true
            case .background: hasBackground = true
            case .speed: hasSpeed = true
            case let .direction(items): directions = items.compactMap(Choice.init)
            case let .width(items): widths = items.compactMap(Choice.init)
            case let .gradient(count): maxStops = min(count, 101)
            case let .palette(size): paletteSize = size
            case let .slider(spec):
                if spec.step > 0, spec.max > spec.min { sliders.append(spec) }
            }
        }
    }
}

extension DynamicEffectValue {
    var editorColorMode: EffectColorMode {
        colorMode ?? (secondaryColor == RGB(0, 0, 0) ? .single : .dual)
    }

    // Drivers need not supply a desktop shader. In that case, show the
    // selected colors without guessing the animation or sending a frame.
    func colorPreview(layout: KeyboardLayout) -> [String: RGB] {
        let colors: [RGB]
        if !gradient.isEmpty { colors = gradient.map(\.color) }
        else if !palette.isEmpty { colors = palette }
        else { colors = editorColorMode == .single ? [color] : [color, secondaryColor] }
        let bounds = layout.boundingBox
        var paint: [String: RGB] = [:]
        for key in layout.keys {
            let x = (key.x + key.w / 2 - bounds.x) / max(bounds.w, 1)
            let index = Int(min(1, max(0, x)) * Double(colors.count))
            paint[key.id] = colors[min(index, colors.count - 1)]
        }
        return PerKeyShader.render(time: 0, layout: layout, events: [], mode: .paint, primary: color,
                                   secondary: secondaryColor, speed: 1, paint: paint, brightness: Double(brightness) / 100)
    }
}

@MainActor
extension StudioModel {
    var directLightingProfile: DirectLightingProfile {
        capability((any PerKeyLighting).self)?.directLightingProfile ?? .init()
    }

    var directMaxFPS: Int? {
        guard let link = device?.identity.link, let lighting = capability((any PerKeyLighting).self) else { return nil }
        return lighting.directLightingProfile.maxFPS(for: link)
    }

    var lightingRestoreHint: String? {
        let delay = directLightingProfile.restoreDelay
        guard delay > .zero else { return nil }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        return "停止后约 \(seconds.formatted(.number.precision(.fractionLength(0...3)))) 秒恢复键盘灯效"
    }

    var restoreBrightness: UInt8 { brightnessBeforeOff[activeProfile] ?? 80 }

    var dynamicEffectDescriptors: [DynamicEffectDescriptor] {
        capability((any OnboardEffects).self)?.dynamicDescriptors ?? []
    }

    // A device can identify the current effect by a code or solely by its
    // read-back ID. An unknown code must never fall back to a stale mirror.
    var reportedDynamicEffect: DynamicEffectDescriptor? {
        if let code = status.effect { return dynamicEffectDescriptors.first { $0.protocolCode == code } }
        guard let id = effectReadback?.effectID else { return nil }
        return dynamicEffectDescriptors.first { $0.id == id }
    }

    var unrecognizedEffectNotice: String? {
        guard status.effect != nil || effectReadback != nil, reportedDynamicEffect == nil else { return nil }
        return "设备正在使用未识别的灯效"
    }

    func refreshDynamicEffect() async {
        guard let effects = capability((any OnboardEffects).self) else { return }
        let id = selection
        let generation = lightingReadGeneration
        let profile = status.activeProfile
        let value = try? await effects.readDynamicEffect()
        guard !Task.isCancelled, selection == id, lightingReadGeneration == generation,
              status.activeProfile == profile else { return }
        effectReadback = value
    }

    var draftEffect: LightingEffect? {
        get {
            switch lightingDraft {
            case let .legacy(effect): effect
            case let .dynamic(effect): effect.legacyEffect
            case nil: nil
            }
        }
        set { lightingDraft = newValue.map(LightingDraft.legacy) }
    }

    var reportedEffect: EffectKind? { reportedDynamicEffect?.legacyKind }
    var lastAppliedEffect: LightingEffect? { mirror?.lighting(for: activeProfile) }
    var effectDescriptors: [EffectDescriptor] { capability((any OnboardEffects).self)?.descriptors ?? [] }
    var editingEffect: LightingEffect? {
        if case let .dynamic(value) = lightingDraft { return value.legacyEffect }
        if let draftEffect { return correctingDirection(draftEffect) }
        return boardEffect ?? editingDynamicEffect?.legacyEffect
    }

    var boardDynamicEffect: DynamicEffectValue? {
        guard statusError == nil, let descriptor = reportedDynamicEffect,
              template?.capabilities.profileCount == 0 || status.activeProfile != nil else { return nil }
        if let effectReadback, descriptor.id == effectReadback.effectID { return effectReadback }
        guard let lastAppliedEffect, descriptor == lastAppliedEffect.kind.descriptor.asDynamic else { return nil }
        return DynamicEffectValue(correctingDirection(lastAppliedEffect))
    }

    var editingDynamicEffect: DynamicEffectValue? {
        switch lightingDraft {
        case let .dynamic(value): return value
        case let .legacy(effect): return DynamicEffectValue(correctingDirection(effect))
        case nil:
            guard let descriptor = reportedDynamicEffect else { return nil }
            return boardDynamicEffect ?? savedEffectPreset(for: descriptor) ?? newDynamicEffect(descriptor)
        }
    }

    var lightingPresetScopeKey: String {
        let identity: String
        if let storageKey, !storageKey.canonicalID.isEmpty {
            identity = "\(template?.driver ?? "default"):\(storageKey.confidence.rawValue):\(storageKey.canonicalID)"
        } else {
            identity = template?.id ?? "default"
        }
        return "\(identity)|\(activeProfile.map(String.init) ?? "0")"
    }

    func savedEffectPreset(for descriptor: DynamicEffectDescriptor) -> DynamicEffectValue? {
        guard var value = effectPresets["\(lightingPresetScopeKey)|\(descriptor.id)"],
              value.effectID == descriptor.id else { return nil }
        // A driver update can change both option codes and the set or range of sliders.
        let params = LightingParameters(descriptor)
        if !params.directions.contains(where: { $0.code == value.direction }) {
            value.direction = params.directions.first?.code ?? 0
        }
        if !params.widths.contains(where: { $0.code == value.gradientWidth }) {
            value.gradientWidth = params.widths.first?.code ?? 1
        }
        let previous = value.customValues
        value.customValues.removeAll()
        for slider in params.sliders {
            value.customValues[slider.id] = slider.effectValue(previous[slider.id]?.numeric ?? slider.min)
        }
        value.brightness = min(value.brightness, 100)
        if value.palette.count != params.paletteSize { value.palette = [] }
        if value.gradient.count > params.maxStops || value.gradient.contains(where: { $0.position > 100 }) {
            value.gradient = []
        }
        return value
    }

    func rememberEffectPreset(_ value: DynamicEffectValue) {
        let key = "\(lightingPresetScopeKey)|\(value.effectID)"
        if effectPresets[key] != value { effectPresets[key] = value }
    }

    func resetEffectPreset(for descriptor: DynamicEffectDescriptor) {
        effectPresets.removeValue(forKey: "\(lightingPresetScopeKey)|\(descriptor.id)")
        applyDynamicEffectLive(newDynamicEffect(descriptor), immediate: true)
    }

    func selectDynamicEffect(_ descriptor: DynamicEffectDescriptor) {
        let applied = boardDynamicEffect
        let value = savedEffectPreset(for: descriptor)
            ?? (applied?.effectID == descriptor.id ? applied : nil)
            ?? newDynamicEffect(descriptor)
        // Browsing cards alone must not create a custom preset.
        guard unrecognizedEffectNotice == nil else {
            cancelLiveEffect()
            lightingDraft = .dynamic(value)
            return
        }
        applyDynamicEffectLive(value, immediate: true)
    }

    func newDynamicEffect(_ descriptor: DynamicEffectDescriptor) -> DynamicEffectValue {
        let params = LightingParameters(descriptor)
        var value = DynamicEffectValue(effectID: descriptor.id, color: lightPrimary, secondaryColor: lightSecondary,
                                       colorMode: .single, speedLevel: .normal)
        if let first = params.directions.first { value.direction = first.code }
        if let first = params.widths.first, !params.widths.contains(where: { $0.code == value.gradientWidth }) {
            value.gradientWidth = first.code
        }
        for slider in params.sliders { value.customValues[slider.id] = slider.effectValue(slider.min) }
        return value
    }

    func editDynamicEffect(_ value: DynamicEffectValue) {
        editDynamicEffect(value, immediate: false)
    }

    private func editDynamicEffect(_ value: DynamicEffectValue, immediate: Bool) {
        if value.brightness == 0, let previous = editingDynamicEffect?.brightness, previous > 0 {
            brightnessBeforeOff[activeProfile] = previous
        }
        rememberEffectPreset(value)
        applyDynamicEffectLive(value, immediate: immediate)
    }

    func applyDynamicEffectLive(_ value: DynamicEffectValue, immediate: Bool = false) {
        cancelEffectPreview()
        lightingDraft = .dynamic(value)
        guard capability((any OnboardEffects).self) != nil, !isUploading, !sleeping, !quitting else {
            cancelLiveEffect()
            return
        }
        pendingLiveEffect = value
        // Only the debounce can be replaced. Once the worker owns the HID
        // operation, let it consume the latest value without cancelling I/O.
        if let liveEffectTask, liveEffectTask == operationTask { return }
        liveEffectTask?.cancel()
        if immediate, !busy {
            startLiveEffectWrite()
            return
        }
        liveEffectTask = Task { [weak self] in
            if !immediate {
                do { try await Task.sleep(for: .milliseconds(80)) }
                catch { return }
            }
            while !Task.isCancelled, let operation = self?.operationTask { await operation.value }
            guard let self, !Task.isCancelled else { return }
            startLiveEffectWrite()
            await operationTask?.value
        }
    }

    func cancelLiveEffect() {
        pendingLiveEffect = nil
        saveAfterLiveEffect = false
        if liveEffectTask != operationTask {
            liveEffectTask?.cancel()
            liveEffectTask = nil
        }
    }

    private func startLiveEffectWrite() {
        guard canWriteHardware else {
            cancelLiveEffect()
            return
        }
        perform(allowed: Self.switchable) { try await self.flushPendingLiveEffect() }
        liveEffectTask = operationTask
    }

    // Saving or starting another live mode can take over a pending debounce
    // inside its own hardware operation, without waiting for the timer.
    func flushPendingLiveEffect(saving: Bool = false) async throws {
        defer { saveAfterLiveEffect = false }
        if liveEffectTask != nil { try await drainLiveEffects() }
        if saving || saveAfterLiveEffect, !sleeping, !quitting, !isUploading {
            try await commitKeyboard()
        }
    }

    private func drainLiveEffects() async throws {
        if liveEffectTask != operationTask { liveEffectTask?.cancel() }
        liveEffectTask = operationTask
        defer {
            pendingLiveEffect = nil
            liveEffectTask = nil
        }
        guard pendingLiveEffect != nil, let effects = capability((any OnboardEffects).self) else { return }
        try await stopLiveModesForBoardWrite()
        while let value = pendingLiveEffect, !sleeping, !quitting, !isUploading {
            pendingLiveEffect = nil
            do { try await effects.setEffect(value) }
            catch {
                // A newer edit supersedes a failed value too. Only a failed
                // final write should leave a draft and prevent a queued save.
                if pendingLiveEffect != nil { continue }
                throw error
            }
            if pendingLiveEffect != nil { continue }
            await refreshBasicStatus()
            if pendingLiveEffect == nil, editingDynamicEffect == value { lightingDraft = nil }
        }
    }

    func quickDynamicEffect(_ descriptor: DynamicEffectDescriptor) -> DynamicEffectValue {
        if let saved = savedEffectPreset(for: descriptor) { return saved }
        if let kind = descriptor.legacyKind, descriptor == kind.descriptor.asDynamic,
           (boardDynamicEffect ?? editingDynamicEffect)?.legacyEffect != nil {
            return DynamicEffectValue(quickEffect(kind))
        }
        var value = newDynamicEffect(descriptor)
        guard let source = boardDynamicEffect ?? editingDynamicEffect else { return value }
        if source.effectID == descriptor.id { return source }
        value.brightness = source.brightness
        value.color = source.color
        value.secondaryColor = source.secondaryColor
        value.background = source.background
        if descriptor.params.contains(.colorMode) { value.colorMode = source.colorMode }
        return value
    }

    private func correctingDirection(_ effect: LightingEffect) -> LightingEffect {
        let options = effect.kind.descriptor.directionOptions
        guard let first = options.first, !options.contains(effect.direction) else { return effect }
        var corrected = effect
        corrected.direction = first
        return corrected
    }

    func newEffect(_ kind: EffectKind) -> LightingEffect {
        LightingEffect(kind: kind, color: lightPrimary, secondaryColor: lightSecondary,
                       direction: kind.descriptor.directionOptions.first ?? 0, speedLevel: .normal, colorMode: .single)
    }

    func editEffect(_ effect: LightingEffect) {
        if effect.brightness == 0, let previous = editingEffect?.brightness, previous > 0 {
            brightnessBeforeOff[activeProfile] = previous
        }
        rememberEffectPreset(DynamicEffectValue(effect))
        draftEffect = effect
    }

    func toggleEditorBrightness() {
        guard var effect = editingDynamicEffect else { return }
        effect.brightness = effect.brightness == 0 ? restoreBrightness : 0
        editDynamicEffect(effect, immediate: true)
    }

    func quickEffect(_ kind: EffectKind) -> LightingEffect {
        var effect = newEffect(kind)
        guard let source = boardEffect ?? editingEffect else { return effect }
        if source.kind == kind { return source }
        effect.brightness = source.brightness
        effect.color = source.color
        effect.secondaryColor = source.secondaryColor
        effect.background = source.background
        let descriptor = kind.descriptor
        if descriptor.supportsColorMode {
            effect.colorMode = source.resolvedColorMode
        } else if descriptor.hasGradient || descriptor.hasPalette {
            effect.colorMode = source.resolvedColorMode == .random ? .random : .single
        }
        // Keep custom stops and palette for a round trip through a single-color mode.
        effect.gradient = source.gradient
        effect.palette = source.palette
        return effect
    }

    func setEffect(_ effect: LightingEffect) {
        cancelEffectPreview()
        rememberEffectPreset(DynamicEffectValue(effect))
        applyEffect(effect)
    }

    func setDynamicEffect(_ value: DynamicEffectValue) {
        applyDynamicEffectLive(value, immediate: true)
    }

    func previewEffect(_ effect: LightingEffect) {
        guard effect.kind == .static, unrecognizedEffectNotice == nil else { return }
        if effectPreviewTask == nil, !canWriteHardware { showBusy(); return }
        pendingEffect = effect
        guard effectPreviewTask == nil else { return }
        effectPreviewTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(60)) }
                catch { return }
                guard let self else { return }
                guard let effect = pendingEffect, canWriteHardware else {
                    pendingEffect = nil
                    effectPreviewTask = nil
                    return
                }
                pendingEffect = nil
                if unrecognizedEffectNotice == nil { applyEffect(effect) }
                await operationTask?.value
                if Task.isCancelled { return }
                if pendingEffect == nil {
                    effectPreviewTask = nil
                    return
                }
            }
        }
    }

    func cancelEffectPreview() {
        effectPreviewTask?.cancel()
        effectPreviewTask = nil
        pendingEffect = nil
    }

    private func applyEffect(_ effect: LightingEffect) {
        guard let effects = capability((any OnboardEffects).self) else { return }
        perform(allowed: Self.switchable) {
            try await self.stopLiveModesForBoardWrite()
            try await effects.setEffect(effect)
            await self.refreshBasicStatus()
            if self.editingDynamicEffect == DynamicEffectValue(effect) { self.lightingDraft = nil }
        }
    }

    func startLighting(_ settings: LightingScheduler.Settings) {
        perform(allowed: Self.switchable) { [self] in
            guard let device = self.device else { return }
            try await stopLiveModesForBoardWrite()
            try await flushPendingLiveEffect()
            guard !sleeping, !quitting else { return }
            self.directBrightness = settings.brightness
            let token = UUID()
            self.lightingToken = token
            self.liveColors = [:]
            self.playback = .starting
            do {
                try await self.lighting.start(device: device, settings: settings, onFrame: { [weak self] frame in
                    Task { @MainActor in
                        guard let self, self.lightingToken == token, self.shouldAnimateUI else { return }
                        self.liveColors = frame
                    }
                }, onStatus: { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.lightingToken == token else { return }
                        switch state {
                        case let .failed(reason):
                            self.playback = .failed(reason)
                            self.errorMessage = reason
                            if self.directState == .restoring { self.directState = state }
                        case .restoring:
                            self.playback = .restoring
                            self.directState = state
                        case .stopped:
                            self.directState = state
                            self.liveColors = [:]
                            await self.refreshBasicStatus()
                        case .running: break
                        }
                    }
                })
                self.directState = .running
                self.playback = .playing(PlaybackSource(settings))
            } catch {
                self.playback = .failed(error.localizedDescription)
                throw error
            }
        }
    }

    func updateLighting(_ settings: LightingScheduler.Settings) {
        guard directState == .running, playback == .playing(PlaybackSource(settings)) else { return }
        Task { await lighting.update(settings, preservingBrightness: true) }
    }

    func setDirectBrightness(_ value: Double) {
        guard directState == .running else { return }
        directBrightness = min(1, max(0, value))
        Task { await lighting.setBrightness(directBrightness) }
    }

    func stopLighting() {
        perform(allowed: [.directLighting, .restoringLighting]) {
            try await self.returnLighting()
            await self.refreshStatus()
        }
    }

    func returnLighting() async throws {
        guard isDirect else { return }
        // Ignore late frames and the scheduler's stopped readback. The caller
        // owns the next HID operation and refreshes the resulting state.
        lightingToken = UUID()
        playback = .restoring
        directState = .restoring
        do {
            try await lighting.stopAndRelease()
            playback = .onboard
            directState = .stopped
            liveColors = [:]
        } catch {
            playback = .failed(error.localizedDescription)
            directState = .failed(error.localizedDescription)
            throw error
        }
    }

    var boardEffect: LightingEffect? {
        guard let value = boardDynamicEffect else { return nil }
        if let lastAppliedEffect, DynamicEffectValue(lastAppliedEffect) == value { return correctingDirection(lastAppliedEffect) }
        return value.legacyEffect
    }
    var adjustableBacklight: DynamicEffectValue? {
        if liveEffectTask != nil { return editingDynamicEffect }
        return effectReadPending ? nil : boardDynamicEffect
    }
    var canAdjustBacklight: Bool { adjustableBacklight != nil }
    var staticEffectDescriptor: DynamicEffectDescriptor? {
        dynamicEffectDescriptors.first { $0.legacyKind == .static && $0.params.contains(.singleColor) }
    }

    func setBacklight(enabled: Bool, brightness: UInt8? = nil, color: RGB? = nil, immediate: Bool = true) {
        guard (liveEffectTask != nil && !isUploading) || admit(Self.switchable) else { return }
        guard var effect = adjustableBacklight else {
            message = unrecognizedEffectNotice ?? "请先在主窗口应用一次键盘灯效"
            return
        }
        if let color {
            guard let descriptor = staticEffectDescriptor else { return }
            effect = quickDynamicEffect(descriptor)
            effect.color = color
        }
        if !enabled, effect.brightness > 0 { brightnessBeforeOff[activeProfile] = effect.brightness }
        effect.brightness = enabled ? brightness ?? (effect.brightness > 0 ? effect.brightness : restoreBrightness) : 0
        editDynamicEffect(effect, immediate: immediate)
    }

    func saveClip(_ clip: KeyframeClip) {
        if let index = clips.firstIndex(where: { $0.id == clip.id }) { clips[index] = clip }
        else { clips.append(clip) }
        scheduleClipSave()
    }

    func deleteClip(_ id: UUID) {
        clips.removeAll { $0.id == id }
        scheduleClipSave()
    }

    func scheduleClipSave() {
        clipSaveTask?.cancel()
        clipSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
                guard let self else { return }
                try await clipStore.save(clips)
            } catch is CancellationError { return }
            catch { self?.present(error) }
        }
    }

    func recoverLighting() {
        guard let recovery = capability((any DirectLightingRecovery).self) else { return }
        perform(allowed: Self.switchable) {
            try await self.stopInteraction()
            if self.isDirect { try await self.returnLighting() }
            else { try await recovery.recoverDirectLighting() }
            self.playback = .onboard
            await self.refreshStatus()
            self.message = "已核对键盘灯效状态"
        }
    }

    func scheduleEffectRead() {
        effectReadTask?.cancel()
        lightingReadGeneration = UUID()
        effectReadPending = true
        effectReadTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
                while self?.isUploading == true || self?.busy == true {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard let self, !quitting, !sleeping else { return }
                await refreshBasicStatus()
                if !Task.isCancelled { effectReadPending = false }
            } catch { return }
        }
    }
}
