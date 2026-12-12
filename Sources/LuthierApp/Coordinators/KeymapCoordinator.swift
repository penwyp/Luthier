import AppKit
import KeyboardKit
import MacRemap
import StateStore
import SwiftUI

@MainActor
extension StudioModel {
    struct InputDiagnostic {
        var physical: KeyDescriptor?
        var resolved: ResolvedMapping?
        var input: KeyCombo?
        var decision: RemapDecision?
        var rawFlags: String?
        var inputTimestamp: UInt64?
        var status: String
        let time = ContinuousClock.now

        func matches(_ combo: KeyCombo?) -> Bool {
            // HID and Quartz can disagree on modifiers and either one can arrive first.
            guard let combo else { return false }
            return combo.keyCode == (input ?? resolved?.input)?.keyCode && time.duration(to: .now) <= .milliseconds(250)
        }
    }

    var inputMonitoringIssue: String? {
        guard !demo, !inputMonitoringGranted || tapKeyEventsDegraded else { return nil }
        return "需要「输入监控」权限（重新勾选后请重启 Luthier）"
    }

    var needsMacPermissionHelp: Bool {
        !demo && hasPendingMacRules && (!axTrusted || inputMonitoringIssue != nil)
    }

    private var physicalInputStatus: String {
        if demo { return "演示模拟 · 未派发" }
        if let inputMonitoringIssue { return inputMonitoringIssue }
        return tapRunning ? "尚未收到系统事件" : "Mac 增强未监听"
    }

    func inspectPhysical(_ key: KeyDescriptor, layer: KeyLayer, modifiers: MacModifiers) {
        guard testingInput, let layout = template?.layout else { return }
        let match = resolver(layout).resolve(key, layer: layer, modifiers: modifiers)
        if diagnostic?.physical == nil, diagnostic?.matches(match.input) == true {
            diagnostic?.physical = key
            diagnostic?.resolved = match
        } else {
            diagnostic = InputDiagnostic(physical: key, resolved: match, status: physicalInputStatus)
        }
    }

    var remapConfig: MacRemapConfig {
        get { demo ? demoRemap : hardwareRemap }
        set {
            if demo { demoRemap = newValue }
            else { hardwareRemap = newValue }
        }
    }
    var hasPendingMacRules: Bool {
        remapConfig.l2Enabled && (remapConfig.macFunctionRowEnabled || remapConfig.customRules.contains(where: \.enabled))
    }

    var firmwareLayers: [FirmwareLayerDescriptor] { template?.firmwareLayers ?? MappingResolver.defaultLayers }

    var boardMacros: [MacroDefinition] {
        guard let activeProfile else { return mirror?.macros ?? [] }
        return mirror?.profiles[activeProfile]?.macros ?? []
    }

    var boardSOCDPairs: [SOCDPair] {
        guard let activeProfile else { return mirror?.socdPairs ?? [] }
        return mirror?.profiles[activeProfile]?.socdPairs ?? []
    }

    var advancedKeyCapability: AdvancedKeyCapability? {
        capability((any AdvancedKeyControl).self)?.advancedKeyCapability
    }

    func resolver(_ layout: KeyboardLayout) -> MappingResolver {
        MappingResolver(layout: layout, layers: firmwareLayers, firmware: boardMappings,
                        macros: boardMacros, socdPairs: boardSOCDPairs, system: hidutilMappings,
                        config: remapConfig, running: demo || (tapRunning && inputMonitoringIssue == nil),
                        postingDenied: !demo && postingDenied, frontmostBundleID: frontmostBundleID)
    }

    @discardableResult
    func reportMapping(_ result: MappingApplyResult) -> MappingApplyResult {
        mappingResult = result
        message = result.title
        return result
    }

    func setMapping(key: KeyDescriptor, layer: KeyLayer, action: FirmwareAction) {
        guard let mapper = capability((any FirmwareKeymap).self),
              firmwareLayers.contains(where: { $0.index == layer.index }) else {
            reportMapping(.failed("当前无法应用键盘映射"))
            return
        }
        if case let .macro(id, _) = action, !boardMacros.contains(where: { $0.id == id }) {
            reportMapping(.failed("请先在当前配置中保存该宏"))
            return
        }
        if boardSOCDPairs.contains(where: { $0.layer == layer && ($0.keyA == key.id || $0.keyB == key.id) }) {
            switch action {
            case .socd, .restoreDefault: break
            default:
                reportMapping(.failed("请先在高级键中移除当前层的 SOCD 键对"))
                return
            }
        }
        let mapping = FirmwareMapping(keyID: key.id, layer: layer, action: action)
        applyKeymapChange { try await mapper.setMapping(mapping) } warning: { resolver in
            let result = resolver.resolve(key, layer: layer)
            if let warning = result.advancedConflict { return warning }
            if result.outputs.contains(where: { $0.finalAction != nil || $0.systemKey != $0.key }) {
                return "输出还会被 Mac 映射修改"
            }
            return nil
        }
    }

    private func applyKeymapChange(_ operation: @escaping @MainActor () async throws -> Void,
                                   warning: @escaping @MainActor (MappingResolver) -> String? = { _ in nil }) {
        guard canWriteHardware else {
            reportMapping(.failed("当前无法应用键盘映射"))
            return
        }
        perform(allowed: Self.switchable) {
            do {
                try await self.stopLiveModesForBoardWrite()
                try await operation()
                await self.refreshStatus()
                if let layout = self.template?.layout, let detail = warning(self.resolver(layout)) {
                    let applied = self.demo ? "仅在演示中生效" : "已应用到键盘"
                    self.reportMapping(.shadowed("\(applied)，\(detail)"))
                } else {
                    self.reportMapping(self.demo ? .simulated : .appliedToKeyboardRAM)
                }
            } catch {
                let detail = (error as? DeviceError).map { String(describing: $0) } ?? error.localizedDescription
                self.reportMapping(.failed(detail))
                throw error
            }
        }
    }

    func setMacros(_ macros: [MacroDefinition]) {
        guard let control = capability((any AdvancedKeyControl).self),
              control.advancedKeyCapability?.supportedModes.contains(.macro) == true else {
            reportMapping(.failed("当前键盘不支持宏"))
            return
        }
        let ids = Set(macros.map(\.id))
        for mapping in boardMappings {
            if case let .macro(id, _) = mapping.action, !ids.contains(id) {
                reportMapping(.failed("请先解除 \(mapping.keyID) 的宏绑定"))
                return
            }
        }
        applyKeymapChange { try await control.setMacros(macros) }
    }

    func saveMacro(_ macro: MacroDefinition) {
        var macros = boardMacros
        if let index = macros.firstIndex(where: { $0.id == macro.id }) { macros[index] = macro }
        else { macros.append(macro) }
        setMacros(macros)
    }

    func removeMacro(_ id: String) {
        setMacros(boardMacros.filter { $0.id != id })
    }

    func setSOCDPairs(_ pairs: [SOCDPair]) {
        guard let control = capability((any AdvancedKeyControl).self),
              control.advancedKeyCapability?.supportedModes.contains(.socd) == true else {
            reportMapping(.failed("当前键盘不支持 SOCD 键对"))
            return
        }
        if let issue = validateSOCDPairs(pairs).first {
            reportMapping(.failed(issue))
            return
        }
        applyKeymapChange { try await control.setSOCDPairs(pairs) }
    }

    func saveSOCDPair(_ pair: SOCDPair) {
        var pairs = boardSOCDPairs
        if let index = pairs.firstIndex(where: { $0.id == pair.id }) { pairs[index] = pair }
        else { pairs.append(pair) }
        setSOCDPairs(pairs)
    }

    func removeSOCDPair(_ id: String) {
        setSOCDPairs(boardSOCDPairs.filter { $0.id != id })
    }

    var knobs: [KnobDescriptor] {
        guard capability((any KnobControl).self) != nil else { return [] }
        return template?.layout.resolvedKnobs ?? []
    }

    func knobAction(knobID: String, position: UInt8) -> UInt16? {
        if let knob = simulatedKnobs[knobID] { return knob.actions[position] }
        // Older single-knob mirrors stored the two halves of the action separately.
        guard knobs.first?.id == knobID,
              let low = boardProfileSettings["knobBinding.\(position).low"],
              let high = boardProfileSettings["knobBinding.\(position).high"] else { return nil }
        return (UInt16(high) << 8) | UInt16(low)
    }

    func knobMode(knobID: String) -> UInt8? {
        if let knob = simulatedKnobs[knobID] { return knob.mode }
        return knobs.first?.id == knobID ? status.knobMode : nil
    }

    func setKnobAction(position: UInt8, action: UInt16) {
        guard let primary = knobs.first else { return }
        setKnobAction(knobID: primary.id, position: position, action: action)
    }

    func setKnobAction(knobID: String, position: UInt8, action: UInt16) {
        guard let control = capability((any KnobControl).self), knobs.contains(where: { $0.id == knobID }),
              control.options(for: knobID).directions.indices.contains(Int(position)) else {
            reportMapping(.failed("当前旋钮不支持该方向"))
            return
        }
        applyKeymapChange { try await control.setKnobAction(knobID: knobID, position: position, action: action) }
    }

    func setKnobMode(_ mode: UInt8) {
        guard let primary = knobs.first else { return }
        setKnobMode(knobID: primary.id, mode: mode)
    }

    func setKnobMode(knobID: String, mode: UInt8) {
        guard let control = capability((any KnobControl).self), knobs.contains(where: { $0.id == knobID }),
              control.options(for: knobID).knobModes.indices.contains(Int(mode)) else {
            reportMapping(.failed("当前旋钮不支持该模式"))
            return
        }
        applyKeymapChange { try await control.setKnobMode(knobID: knobID, mode: mode) }
    }

    func refreshPermission(manual: Bool = true) {
        guard !demo, !quitting else { return }
        let trusted = axTrusted
        let issue = inputMonitoringIssue
        updateTap(prompt: false, restartIfDegraded: manual)
        if hasPendingMacRules && (manual || trusted != axTrusted || issue != inputMonitoringIssue) {
            reportMacStatus()
        }
    }

    func setL2Enabled(_ enabled: Bool) {
        var config = remapConfig
        config.l2Enabled = enabled
        if setRemap(config, prompt: enabled) { reportMacStatus() }
    }

    func setFunctionRow(_ enabled: Bool) {
        var config = remapConfig
        config.macFunctionRowEnabled = enabled
        if enabled { config.l2Enabled = true }
        if setRemap(config, prompt: enabled && !remapConfig.l2Enabled) { reportMacStatus() }
    }

    private func reportMacStatus() {
        if !remapConfig.l2Enabled { reportMapping(.savedButDisabled) }
        else if demo { reportMapping(.simulated) }
        else if let inputMonitoringIssue { reportMapping(.failed(inputMonitoringIssue)) }
        else if !axTrusted { reportMapping(.savedAwaitingPermission) }
        else if !tapRunning { reportMapping(.failed("Mac 增强未启动")) }
        else if postingDenied && (remapConfig.macFunctionRowEnabled ||
            remapConfig.customRules.contains { $0.enabled && $0.action.needsPostAccess }) {
            reportMapping(.failed("macOS 拒绝发送替换事件"))
        }
        else { reportMapping(.activeOnMac) }
    }

    func readiness(for rule: HostRemapRule) -> MappingApplyResult {
        if remapConfig.l2Enabled && rule.enabled, let inputMonitoringIssue {
            return .failed(inputMonitoringIssue)
        }
        if !demo && postingDenied && tapRunning && rule.enabled && rule.action.needsPostAccess {
            return .failed("macOS 拒绝发送替换事件，请检查辅助功能权限")
        }
        return MappingResolver.readiness(for: rule, config: remapConfig, frontmostBundleID: frontmostBundleID,
                                  trusted: axTrusted, running: tapRunning, demo: demo)
    }

    func saveRule(input: KeyCombo, action: MacAction, scope: [String]?) {
        saveRule(HostRemapRule(input: input, action: action, appScope: scope))
    }

    func conflicts(for rule: HostRemapRule) -> [RuleConflict] {
        if let layout = template?.layout { return resolver(layout).conflicts(for: rule) }
        return RuleConflictChecker.check(candidate: rule, existing: remapConfig.customRules,
                                         macFunctionRowEnabled: remapConfig.macFunctionRowEnabled)
    }

    @discardableResult
    func saveRule(_ rule: HostRemapRule) -> MappingApplyResult {
        var config = remapConfig
        config.customRules.removeAll { $0.id == rule.id }
        let replaced = Set(conflicts(for: rule).compactMap {
            if case let .replacesExisting(existing) = $0 { return existing.id }
            return nil
        })
        config.customRules = config.customRules.compactMap { existing in
            guard replaced.contains(existing.id) else { return existing }
            guard let scope = existing.appScope, let newScope = rule.appScope else { return nil }
            var remaining = existing
            remaining.appScope = scope.filter { !newScope.contains($0) }
            return remaining.appScope?.isEmpty == false ? remaining : nil
        }
        config.customRules.append(rule)
        let enable = !config.l2Enabled && rule.enabled
        if enable { config.l2Enabled = true }
        guard setRemap(config, prompt: enable) else { return mappingResult ?? .failed("保存失败") }
        return reportMapping(readiness(for: rule))
    }

    func toggleRule(_ id: UUID) {
        var config = remapConfig
        guard let index = config.customRules.firstIndex(where: { $0.id == id }) else { return }
        config.customRules[index].enabled.toggle()
        if setRemap(config) { reportMapping(readiness(for: config.customRules[index])) }
    }

    func recordCombo(target: RecordingTarget = .input, _ receive: @escaping @MainActor (KeyCombo?) -> Void) {
        cancelRecording()
        let token = UUID()
        recordingToken = token
        recordingTarget = target
        let handle: @Sendable (RecordingEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, recordingToken == token else { return }
                switch event {
                case let .modifiersChanged(flags): recordingModifiers = flags
                case let .captured(combo): cancelRecording(); receive(combo)
                case .cancelled: cancelRecording(); receive(nil)
                case let .unavailable(reason): cancelRecording(); message = reason; receive(nil)
                }
            }
        }
        if demo || target == .output {
            // A running tap sees shortcuts before AppKit and must not execute their old rules.
            // The local monitor also works with no tap or permissions.
            if target == .output && tapRunning { tap.setRecordingHandler(handle) }
            var tracking = ModifierTrackingState()
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
                let flags = event.type == .flagsChanged
                let raw = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
                if flags { _ = tracking.physicalChange(event.keyCode, flags: raw) }
                let modifiers = tracking.effectiveMacModifiers(for: event.keyCode, flags: raw, hardwareFnHeld: false)
                if let value = RecordingEvent.input(keyCode: event.keyCode, modifiers: modifiers,
                                                     flagsChanged: flags, isRepeat: !flags && event.isARepeat) {
                    handle(value)
                }
                return flags ? event : nil
            }
            return
        }
        tap.setRecordingHandler(handle)
        updateTap(prompt: true)
        if !axTrusted { handle(.unavailable("录制需要辅助功能权限")) }
        else if let inputMonitoringIssue { handle(.unavailable(inputMonitoringIssue)) }
    }

    func cancelRecording() {
        recordingToken = UUID()
        recordingTarget = nil
        recordingModifiers = []
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        tap.setRecordingHandler(nil)
        if tapRunning && !remapConfig.l2Enabled { updateTap(prompt: false) }
    }

    @discardableResult
    func removeRule(_ id: UUID, undoManager: UndoManager? = nil) -> Bool {
        var config = remapConfig
        guard let index = config.customRules.firstIndex(where: { $0.id == id }) else { return false }
        let rule = config.customRules.remove(at: index)
        guard setRemap(config) else { return false }
        message = undoManager == nil ? "已删除规则" : "已删除规则 · ⌘Z 撤销"
        if let undoManager {
            let inDemo = demo
            undoManager.registerUndo(withTarget: self) { [weak undoManager] studio in
                MainActor.assumeIsolated {
                    guard studio.demo == inDemo else { return }
                    studio.restoreRule(rule, at: index, undoManager: undoManager)
                }
            }
            undoManager.setActionName("删除规则")
        }
        return true
    }

    private func restoreRule(_ rule: HostRemapRule, at index: Int, undoManager: UndoManager?) {
        var config = remapConfig
        guard !config.customRules.contains(where: { $0.id == rule.id }) else { return }
        guard !conflicts(for: rule).contains(where: { if case .replacesExisting = $0 { true } else { false } }) else {
            message = "已有同输入规则，无法恢复"
            return
        }
        config.customRules.insert(rule, at: min(index, config.customRules.count))
        guard setRemap(config) else { return }
        message = "已恢复规则 · ⇧⌘Z 重做删除"
        if let undoManager {
            let inDemo = demo
            undoManager.registerUndo(withTarget: self) { [weak undoManager] studio in
                MainActor.assumeIsolated {
                    guard studio.demo == inDemo else { return }
                    studio.removeRule(rule.id, undoManager: undoManager)
                }
            }
            undoManager.setActionName("删除规则")
        }
    }

    @discardableResult
    func setRemap(_ config: MacRemapConfig, prompt: Bool = false) -> Bool {
        do {
            if !demo { try remapStore.save(config) }
            remapConfig = config
            updateTap(prompt: prompt)
            return true
        } catch {
            reportMapping(.failed(error.localizedDescription))
            present(error)
            return false
        }
    }

    func handleTap(_ event: TapRuntimeEvent) {
        switch event {
        case .disabled:
            tapRunning = false
            diagnostic?.status = "监听已暂停"
            reportMapping(.failed("Mac 键盘监听已暂停"))
        case .restarted:
            tapRunning = true
            if hasPendingMacRules { reportMacStatus() }
            message = inputMonitoringIssue ?? "Mac 键盘监听已恢复"
        case .keyEventsDegraded, .keyEventsRestored:
            tapKeyEventsDegraded = event != .keyEventsRestored
            syncInputStatus()
            if hasPendingMacRules { reportMacStatus() }
        case .postAccessDenied:
            postingDenied = true
            if case let .perform(action) = diagnostic?.decision, action.needsPostAccess {
                diagnostic?.status = "macOS 拒绝派发"
            }
            reportMapping(.failed("macOS 拒绝发送替换事件，请检查辅助功能权限"))
        case .postAccessRestored:
            postingDenied = false
            message = "Mac 事件发送权限已恢复"
        case let .failed(reason, timestamp):
            if timestamp == nil || diagnostic?.inputTimestamp == timestamp { diagnostic?.status = reason }
            reportMapping(.failed(reason))
        case let .diagnostic(input, decision, rawFlags, timestamp):
            guard testingInput else { return }
            if diagnostic?.input != nil || diagnostic?.matches(input) != true {
                diagnostic = InputDiagnostic(status: "")
            }
            diagnostic?.input = input
            diagnostic?.decision = decision
            diagnostic?.rawFlags = rawFlags
            diagnostic?.inputTimestamp = timestamp
            switch decision {
            case .passThrough: diagnostic?.status = "系统透传"
            case let .perform(action):
                diagnostic?.status = postingDenied && action.needsPostAccess ? "macOS 拒绝派发" : "等待派发"
            }
        case let .performKeyboard(control, timestamp):
            performKeyboardControl(control, inputTimestamp: timestamp)
        case let .submitted(action):
            if diagnostic?.decision == .perform(action) { diagnostic?.status = "已提交派发" }
        }
    }

    func isKeyboardControlSupported(_ control: KeyboardControlAction) -> Bool {
        switch control {
        case .backlightToggle, .backlightBrightnessUp, .backlightBrightnessDown:
            !dynamicEffectDescriptors.isEmpty
        case .nextLightingEffect, .previousLightingEffect:
            dynamicEffectDescriptors.count > 1
        case .stopMacLighting:
            directMaxFPS != nil
        case .cycleOledDisplay:
            capability((any OledSlots).self) != nil && template?.oled != nil
        case .toggleOledSpectrum:
            capability((any OledSpectrum).self) != nil && capability((any KeyEventSource).self) != nil
        case .nextProfile, .previousProfile:
            capability((any ProfileSwitching).self) != nil && (template?.capabilities.profileCount ?? 0) > 1
        }
    }

    func performKeyboardControl(_ control: KeyboardControlAction, inputTimestamp: UInt64? = nil) {
        func feedback(_ detail: String) {
            message = detail
            if testingInput, inputTimestamp == nil || diagnostic?.inputTimestamp == inputTimestamp {
                diagnostic?.status = detail
            }
        }
        guard isKeyboardControlSupported(control) else {
            feedback("当前键盘不支持「\(control.title)」")
            return
        }
        switch control {
        case .backlightToggle:
            if editingDynamicEffect != nil { toggleEditorBrightness() }
            else if let first = dynamicEffectDescriptors.first {
                applyDynamicEffectLive(newDynamicEffect(first), immediate: true)
            }
        case .backlightBrightnessUp, .backlightBrightnessDown:
            guard var effect = editingDynamicEffect ?? boardDynamicEffect ?? dynamicEffectDescriptors.first.map(newDynamicEffect)
            else { return }
            let step = control == .backlightBrightnessUp ? 20 : -20
            effect.brightness = UInt8(max(0, min(100, Int(effect.brightness) + step)))
            editDynamicEffect(effect, immediate: true)
        case .nextLightingEffect, .previousLightingEffect:
            let effects = dynamicEffectDescriptors
            let current = editingDynamicEffect?.effectID ?? reportedDynamicEffect?.id
            let forward = control == .nextLightingEffect
            let index = effects.firstIndex { $0.id == current } ?? (forward ? -1 : 0)
            selectDynamicEffect(effects[(index + (forward ? 1 : -1) + effects.count) % effects.count])
        case .stopMacLighting:
            if isDirect { stopLighting() }
            else { feedback("当前已使用板载灯效") }
        case .cycleOledDisplay:
            guard let spec = template?.oled else { return }
            let slots = spec.slots.map(\.id).filter { isOledSynced($0) }
            let count = slots.count + spec.nativePresets
            guard count > 0 else { feedback("请先同步屏幕素材"); return }
            let current = activeNativePreset.map { slots.count + $0 } ?? slots.firstIndex { $0 == activeOledSlot }
            let next = ((current ?? -1) + 1) % count
            if next < slots.count { showSlot(slots[next]) }
            else if let index = UInt8(exactly: next - slots.count) { showNative(index) }
        case .toggleOledSpectrum:
            guard let spectrum = capability((any OledSpectrum).self) else { return }
            setInteraction(isSpectrumActive ? nil : .spectrum(style: spectrum.defaultStyle))
        case .nextProfile, .previousProfile:
            guard let count = template?.capabilities.profileCount, count > 1 else { return }
            let current = Int(activeProfile ?? 1)
            let next = (current - 1 + (control == .nextProfile ? 1 : count - 1)) % count + 1
            if let profile = UInt8(exactly: next) { switchProfile(profile, saving: false) }
        }
    }

    private func syncInputStatus() {
        if diagnostic?.physical != nil, diagnostic?.input == nil, diagnostic?.status != physicalInputStatus {
            diagnostic?.status = physicalInputStatus
        }
        if !quitting && needsMacPermissionHelp {
            if permissionPoll == nil {
                permissionPoll = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        guard let self else { return }
                        refreshPermission(manual: false)
                    }
                }
            }
        } else {
            permissionPoll?.cancel()
            permissionPoll = nil
        }
    }

    private func stopTap() {
        tapSession = UUID()
        postingDenied = false
        tap.setEventCallback(nil)
        tap.stop()
        tapRunning = false
    }

    private func inspectRunningTap() {
        let health = tapHealthCheck()
        if health.hasActiveTap { tapKeyEventsDegraded = !health.receivesKeyEvents }
    }

    func updateTap(prompt: Bool, restartIfDegraded: Bool = false) {
        let previouslyGranted = inputMonitoringGranted
        axTrusted = demo || trustCheck(prompt)
        inputMonitoringGranted = demo || listenCheck()
        defer { syncInputStatus() }
        if quitting || demo || (!remapConfig.l2Enabled && recordingTarget != .input) || !axTrusted {
            stopTap()
            tapKeyEventsDegraded = false
            if !axTrusted && recordingTarget == .input && !prompt { cancelRecording() }
            return
        }
        tap.update(remapConfig)
        tap.setFrontmostBundleID(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if tapRunning {
            inspectRunningTap()
            // A running tap can retain the restricted mask after the user grants access.
            if tapKeyEventsDegraded && (restartIfDegraded || (!previouslyGranted && inputMonitoringGranted)) {
                stopTap()
            }
        }
        if !tapRunning {
            let session = UUID()
            tapSession = session
            tap.setEventCallback { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, tapSession == session, !demo, !quitting else { return }
                    handleTap(event)
                }
            }
            do {
                try tap.start()
                tapRunning = true
                inspectRunningTap()
            } catch { present(error) }
        }
    }

    var hidutilTarget: HidutilTarget? {
        guard let identity = device?.identity,
              identity.link != .receiver || identity.receiverTopology == .dedicatedSingleDevice else { return nil }
        let target = HidutilTarget(identity: identity)
        guard demo || (!identity.isBuiltIn && target.vendorID != 0 && target.productID != 0) else { return nil }
        return target
    }

    var hidutilMappings: [HidutilMapping] {
        demo ? storedSystemMappings : verifiedSystemMappings
    }

    var storedSystemMappings: [HidutilMapping] {
        guard let hidutilTarget else { return [] }
        return rules(in: remapConfig, for: hidutilTarget)
    }

    func rules(in config: MacRemapConfig, for target: HidutilTarget) -> [HidutilMapping] {
        let candidates = config.hidutilRules.filter { matchesStoredTarget($0.target, target) }
        return (candidates.last { $0.target == target } ?? candidates.last)?.mappings ?? []
    }

    func matchesStoredTarget(_ stored: HidutilTarget, _ target: HidutilTarget) -> Bool {
        // Two dedicated receivers can have the same model ID. Only restore or
        // replace the entry for this USB location. Preserve wired port migration.
        device?.identity.link == .receiver ? stored == target : stored.matchesDevice(target)
    }

    func replaceRules(_ config: inout MacRemapConfig, target: HidutilTarget, mappings: [HidutilMapping]) {
        config.hidutilRules.removeAll { matchesStoredTarget($0.target, target) }
        if !mappings.isEmpty { config.hidutilRules.append(.init(target: target, mappings: mappings)) }
    }

    func applySystem(_ mappings: [HidutilMapping], to target: HidutilTarget,
                             replacing old: [HidutilMapping]) async throws {
        guard !demo else { return }
        do {
            verifiedSystemMappings = try await hidutil.apply(mappings, to: target, replacing: old)
        } catch {
            let actual = try? await hidutil.readback(target)
            if let actual { verifiedSystemMappings = actual }
            let detail = actual == nil ? "回读失败，保留上次确认的状态" : "已重新读取当前系统映射"
            let failure = HidutilError.commandFailed("\(error.localizedDescription) · \(detail)")
            reportMapping(.failed(failure.localizedDescription))
            throw failure
        }
    }

    func setHidutil(source: UInt16, destination: UInt16?) {
        setHidutilMappings(replacing: [source], with: destination.map {
            [HidutilMapping(sourceUsage: source, destinationUsage: $0)]
        } ?? [])
    }

    func setHidutilPair(_ first: UInt16, _ second: UInt16, enabled: Bool) {
        setHidutilMappings(replacing: [first, second], with: enabled ? [
            HidutilMapping(sourceUsage: first, destinationUsage: second),
            HidutilMapping(sourceUsage: second, destinationUsage: first),
        ] : [])
    }

    private func setHidutilMappings(replacing sources: Set<UInt16>, with replacements: [HidutilMapping]) {
        guard let target = hidutilTarget, canWriteHardware else {
            reportMapping(.failed("当前无法应用系统映射"))
            return
        }
        perform(allowed: Self.switchable) {
            let mappings = self.storedSystemMappings.filter { !sources.contains($0.sourceUsage) } + replacements
            try await self.applySystem(mappings, to: target, replacing: self.storedSystemMappings)
            var config = self.remapConfig
            self.replaceRules(&config, target: target, mappings: mappings)
            guard self.setRemap(config) else {
                self.reportMapping(.failed("系统已应用，但本地配置保存失败"))
                return
            }
            if let layout = self.template?.layout {
                let resolver = self.resolver(layout)
                for layer in resolver.layers {
                    for key in layout.keys {
                        let result = resolver.resolve(key, layer: .layer(layer.index))
                        if result.outputs.contains(where: { $0.hidUsage.map(sources.contains) == true && $0.finalAction != nil }) {
                            let applied = self.demo ? "仅在演示中生效" : "系统已应用"
                            self.reportMapping(.shadowed("\(applied)，输出还会被 Mac 增强修改"))
                            return
                        }
                    }
                }
            }
            self.reportMapping(self.demo ? .simulated : .appliedToSystem)
        }
    }

    var boardMappings: [FirmwareMapping] { mirror?.mappings(for: activeProfile) ?? [] }
    var boardProfileSettings: [String: UInt8] { mirror?.settings(for: activeProfile) ?? [:] }
}
