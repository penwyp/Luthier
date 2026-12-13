import AppKit
@preconcurrency import ApplicationServices
import Carbon
import IOKit.hidsystem
import Foundation
import KeyboardKit

public func accessibilityTrusted(prompt: Bool = false) -> Bool {
    let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([option: prompt] as CFDictionary)
}

@MainActor
public func openAccessibilitySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
        NSWorkspace.shared.open(url)
    }
}

public func inputMonitoringTrusted() -> Bool { CGPreflightListenEventAccess() }

@discardableResult
public func requestInputMonitoring() -> Bool { CGRequestListenEventAccess() }

@MainActor
public func openInputMonitoringSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
        NSWorkspace.shared.open(url)
    }
}

public struct TapHealth: Sendable, Equatable {
    public let hasActiveTap: Bool
    public let receivesKeyEvents: Bool
    public let eventsOfInterest: UInt64
    public let tapEnabled: Bool

    public init(hasActiveTap: Bool, receivesKeyEvents: Bool, eventsOfInterest: UInt64, tapEnabled: Bool) {
        self.hasActiveTap = hasActiveTap
        self.receivesKeyEvents = receivesKeyEvents
        self.eventsOfInterest = eventsOfInterest
        self.tapEnabled = tapEnabled
    }

    private static let keyMask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
    fileprivate static let requestedMask = keyMask | (1 << CGEventType.flagsChanged.rawValue)
    public static let healthy = TapHealth(hasActiveTap: true, receivesKeyEvents: true,
                                          eventsOfInterest: requestedMask, tapEnabled: true)
    fileprivate static let inactive = TapHealth(hasActiveTap: false, receivesKeyEvents: false,
                                                eventsOfInterest: 0, tapEnabled: false)

    init(taps: some Sequence<CGEventTapInformation>, pid: pid_t) {
        var registered = false
        var enabled = false
        var mask: CGEventMask = 0
        for tap in taps where tap.tappingProcess == pid {
            registered = true
            guard tap.enabled else { continue }
            enabled = true
            mask |= tap.eventsOfInterest
        }
        self.init(hasActiveTap: registered, receivesKeyEvents: mask & Self.keyMask == Self.keyMask,
                  eventsOfInterest: mask, tapEnabled: enabled)
    }
}

public func inspectProcessEventTapHealth(pid: pid_t = getpid()) -> TapHealth {
    var count: UInt32 = 0
    guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return .inactive }
    var taps = Array(repeating: CGEventTapInformation(), count: Int(count))
    var actual: UInt32 = 0
    guard CGGetEventTapList(count, &taps, &actual) == .success else { return .inactive }
    return TapHealth(taps: taps.prefix(Int(actual)), pid: pid)
}

public enum EventTapError: Error, LocalizedError {
    case accessibilityRequired, creationFailed

    public var errorDescription: String? {
        switch self {
        case .accessibilityRequired: "Mac 增强需要辅助功能权限"
        case .creationFailed: "macOS 无法启用键盘事件改键"
        }
    }
}

public enum RecordingEvent: Sendable, Equatable {
    case modifiersChanged(MacModifiers), captured(KeyCombo), cancelled, unavailable(String)

    public static func input(keyCode: UInt16, modifiers: MacModifiers, flagsChanged: Bool,
                             isRepeat: Bool) -> RecordingEvent? {
        if flagsChanged { return .modifiersChanged(modifiers) }
        if isRepeat { return nil }
        return keyCode == MacKeyCode.escape ? .cancelled : .captured(.init(keyCode: keyCode, modifiers: modifiers))
    }
}

public enum TapRuntimeEvent: Sendable, Equatable {
    case disabled, restarted, failed(String, inputTimestamp: UInt64? = nil), postAccessDenied, postAccessRestored
    case keyEventsDegraded(eventsOfInterest: UInt64), keyEventsRestored
    case diagnostic(KeyCombo, RemapDecision, rawFlags: String, timestamp: UInt64)
    case submitted(MacAction)
    case performKeyboard(KeyboardControlAction, inputTimestamp: UInt64)
}

package struct ModifierTrackingState {
    private(set) var heldPhysicalModifiers: [UInt16: CGEventFlags] = [:]
    private(set) var suppressedSourceFlags: [UInt16: CGEventFlags] = [:]
    private(set) var targetModifierCounts: [UInt64: Int] = [:]

    package init() {}

    package func effectiveMacModifiers(for keyCode: UInt16, flags: CGEventFlags,
                                       hardwareFnHeld: Bool) -> MacModifiers {
        // Quartz also sets SecondaryFn for the key itself, independently of a held Fn.
        var modifiers = MacModifiers(flags).intersection(.standard)
        if hardwareFnHeld || heldPhysicalModifiers[UInt16(kVK_Function)] != nil ||
            (flags.contains(.maskSecondaryFn) && !MacKeyCode.hasImplicitFunctionFlag(keyCode)) {
            modifiers.insert(.function)
        }
        return modifiers
    }

    func ruleInput(for code: UInt16, flags: CGEventFlags, hardwareFnHeld: Bool, includeTargets: Bool = true) -> KeyCombo {
        let physical = physicalFlags(flags).subtracting(Self.modifier(for: code))
        var modifiers = effectiveMacModifiers(for: code, flags: physical, hardwareFnHeld: hardwareFnHeld)
        // Like other modifiers, Fn cannot modify itself or survive a rule that consumed it.
        let fn = UInt16(kVK_Function)
        if !hardwareFnHeld && (code == fn || suppressedSourceFlags[fn] != nil) { modifiers.remove(.function) }
        // Held replacement modifiers are explicit, even on an implicit-Fn key.
        if includeTargets { modifiers.formUnion(MacModifiers(targets)) }
        return .init(keyCode: code, modifiers: modifiers)
    }

    // flagsChanged carries an aggregate flag even when one of two sides is released.
    package mutating func physicalChange(_ code: UInt16, flags: CGEventFlags) -> Bool {
        let flag = Self.modifier(for: code)
        guard !flag.isEmpty else { return false }
        let up = heldPhysicalModifiers[code] != nil || !flags.contains(flag)
        if up { release(code) }
        else { heldPhysicalModifiers[code] = flag }
        return up
    }

    mutating func suppress(_ code: UInt16) {
        suppressedSourceFlags[code] = heldPhysicalModifiers[code]
    }

    mutating func unsuppress(_ code: UInt16) {
        suppressedSourceFlags[code] = nil
    }

    mutating func release(_ code: UInt16) {
        heldPhysicalModifiers[code] = nil
        unsuppress(code)
    }

    mutating func target(_ flag: CGEventFlags, down: Bool) {
        guard !flag.isEmpty else { return }
        let count = (targetModifierCounts[flag.rawValue] ?? 0) + (down ? 1 : -1)
        targetModifierCounts[flag.rawValue] = count > 0 ? count : nil
    }

    func physicalFlags(_ flags: CGEventFlags) -> CGEventFlags {
        var result = flags
        for (code, flag) in suppressedSourceFlags {
            result.subtract(Self.sideMask(code))
            if !heldPhysicalModifiers.contains(where: { $0.value == flag && suppressedSourceFlags[$0.key] == nil }) {
                result.subtract(flag)
            }
        }
        return result
    }

    var targets: CGEventFlags {
        targetModifierCounts.keys.reduce(into: CGEventFlags()) { $0.formUnion(CGEventFlags(rawValue: $1)) }
    }

    func effective(_ flags: CGEventFlags, sessionFlags: CGEventFlags? = nil) -> CGEventFlags {
        var result = physicalFlags(flags).union(targets)
        // A Caps Lock transition is a pulse. Never cache its toggle for later keystrokes.
        if let sessionFlags {
            result.subtract(.maskAlphaShift)
            result.formUnion(sessionFlags.intersection(.maskAlphaShift))
        }
        return result
    }

    static func sideMask(_ code: UInt16) -> CGEventFlags {
        let mask: Int32 = switch Int(code) {
        case kVK_Control: NX_DEVICELCTLKEYMASK
        case kVK_RightControl: NX_DEVICERCTLKEYMASK
        case kVK_Option: NX_DEVICELALTKEYMASK
        case kVK_RightOption: NX_DEVICERALTKEYMASK
        case kVK_Shift: NX_DEVICELSHIFTKEYMASK
        case kVK_RightShift: NX_DEVICERSHIFTKEYMASK
        case kVK_Command: NX_DEVICELCMDKEYMASK
        case kVK_RightCommand: NX_DEVICERCMDKEYMASK
        default: 0
        }
        return CGEventFlags(rawValue: UInt64(mask))
    }

    static func modifier(for keyCode: UInt16) -> CGEventFlags {
        switch Int(keyCode) {
        case kVK_Control, kVK_RightControl: .maskControl
        case kVK_Option, kVK_RightOption: .maskAlternate
        case kVK_Shift, kVK_RightShift: .maskShift
        case kVK_Command, kVK_RightCommand: .maskCommand
        case kVK_Function: .maskSecondaryFn
        default: []
        }
    }
}

/// Session-wide shortcuts. Only the tap thread handles key state and emits replacement events.
public final class CGEventTapEngine: Sendable {
    private let worker = TapWorker()

    public init() {}

    public func update(_ config: MacRemapConfig) { worker.update { $0.evaluator.config = config } }

    public func setHardwareFnHeld(_ held: Bool, functionKeys: Set<UInt16> = []) {
        worker.updateHardwareFn(held, keys: held ? functionKeys : [])
    }

    public func setFrontmostBundleID(_ id: String?) { worker.update { $0.frontmostBundleID = id } }

    public func setRecordingHandler(_ handler: (@Sendable (RecordingEvent) -> Void)?) {
        worker.update { $0.recordingHandler = handler }
    }

    public func setEventCallback(_ callback: (@Sendable (TapRuntimeEvent) -> Void)?) {
        worker.update { $0.callback = callback }
    }

    public func setDiagnosticsEnabled(_ enabled: Bool) { worker.update { $0.diagnostics = enabled } }

    public func currentHealth() -> TapHealth { inspectProcessEventTapHealth() }

    public func start() throws {
        do {
            guard accessibilityTrusted() else { throw EventTapError.accessibilityRequired }
            try worker.start()
        } catch {
            StudioLogger.shared.log("tap.startFailed", ["error": error.localizedDescription])
            worker.unavailable(error.localizedDescription)
            throw error
        }
    }

    public func stop() { worker.stop() }

    deinit { worker.stop() }
}

final class TapWorker: @unchecked Sendable {
    struct Input {
        var evaluator = RuleEvaluator(config: MacRemapConfig())
        var hardwareFnHeld = false
        var frontmostBundleID: String?
        var callback: (@Sendable (TapRuntimeEvent) -> Void)?
        var diagnostics = false
        var recordingHandler: (@Sendable (RecordingEvent) -> Void)?
    }

    private let notifications = DispatchQueue(label: "Luthier.MacRemap.notifications")

    func unavailable(_ reason: String) {
        update { input in
            if let handler = input.recordingHandler {
                notifications.async { handler(.unavailable(reason)) }
                input.recordingHandler = nil
            }
        }
    }

    private func report(_ event: TapRuntimeEvent) {
        condition.lock()
        // A restart may already have installed the next session's callback while this tap drains.
        let callback = lifecycle == .stopping ? nil : input.callback
        condition.unlock()
        if let callback { notifications.async { callback(event) } }
    }

    private var postDenied = false
    private let postAccess: @Sendable () -> Bool
    private let postMedia: @Sendable (CGEvent) -> Void

    init(postAccess: @escaping @Sendable () -> Bool = { CGPreflightPostEventAccess() },
         postMedia: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.postAccess = postAccess
        self.postMedia = postMedia
    }

    private func canPost() -> Bool {
        guard postAccess() else {
            if !postDenied {
                StudioLogger.shared.log("tap.postAccessDenied")
                report(.postAccessDenied)
            }
            postDenied = true
            return false
        }
        if postDenied {
            StudioLogger.shared.log("tap.postAccessRestored")
            report(.postAccessRestored)
        }
        postDenied = false
        return true
    }

    private enum Lifecycle { case idle, starting, running, stopping }
    private struct HeldAction {
        let action: MacAction
        let consumed: CGEventFlags
        let outputModifiers: CGEventFlags
    }

    private static let marker: Int64 = 0x4b465247
    private let condition = NSCondition()
    private var input = Input()
    private var lifecycle = Lifecycle.idle
    private var runLoop: CFRunLoop?
    private var hardwareKeys = Set<UInt16>()

    // The following properties are confined to the event tap's thread.
    private var tap: CFMachPort?
    private var keyEventsDegraded = false
    private var held: [UInt16: HeldAction] = [:]
    private var hardwareOwned = Set<UInt16>()
    private var passed = Set<UInt16>()
    private var recorded = Set<UInt16>()
    private var tracking = ModifierTrackingState()
    private var pendingReleases: [HeldAction] = []

    func update(_ change: (inout Input) -> Void) {
        condition.lock()
        change(&input)
        condition.unlock()
    }

    func updateHardwareFn(_ fn: Bool, keys: Set<UInt16>) {
        condition.lock()
        defer { condition.unlock() }
        input.hardwareFnHeld = fn
        guard lifecycle == .running, let runLoop, hardwareKeys != keys else { return }
        let previous = hardwareKeys
        hardwareKeys = keys
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            processFunctionRow(from: previous, to: keys)
        }
        CFRunLoopWakeUp(runLoop)
    }

    // Run on the tap thread. The local events only enter the rule engine. Never
    // post a source key, since firmware may have intentionally consumed it.
    func processFunctionRow(from previous: Set<UInt16>, to keys: Set<UInt16>) {
        for code in previous.subtracting(keys) where hardwareOwned.remove(code) != nil {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { continue }
            _ = handle(nil, type: .keyUp, event: event, hardwareFn: true)
        }
        for code in keys.subtracting(previous).sorted() {
            guard held[code] == nil, !recorded.contains(code), !passed.contains(code),
                  let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { continue }
            if handle(nil, type: .keyDown, event: event, hardwareFn: true) { hardwareOwned.insert(code) }
        }
    }

    func start() throws {
        condition.lock()
        defer { condition.unlock() }
        while lifecycle == .stopping { condition.wait() }
        if lifecycle == .idle {
            lifecycle = .starting
            let thread = Thread { self.run() }
            thread.name = "Luthier Mac Remap"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
        while lifecycle == .starting { condition.wait() }
        guard lifecycle == .running else { throw EventTapError.creationFailed }
    }

    func stop() {
        condition.lock()
        while lifecycle == .starting { condition.wait() }
        if lifecycle == .running, let runLoop {
            lifecycle = .stopping
            StudioLogger.shared.log("tap.stopRequested")
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                self.releaseAll()
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(runLoop)
        }
        condition.unlock()
    }

    private func checkKeyEvents(_ event: String) {
        let health = inspectProcessEventTapHealth()
        let mask = "0x" + String(health.eventsOfInterest, radix: 16)
        StudioLogger.shared.log(event, [
            "eventsOfInterest": mask, "receivesKeyEvents": String(health.receivesKeyEvents),
            "listenAccess": String(inputMonitoringTrusted()), "postAccess": String(CGPreflightPostEventAccess())
        ])
        if !health.receivesKeyEvents {
            StudioLogger.shared.log("tap.keyEventsDegraded", ["eventsOfInterest": mask])
            report(.keyEventsDegraded(eventsOfInterest: health.eventsOfInterest))
        } else if keyEventsDegraded {
            StudioLogger.shared.log("tap.keyEventsRestored")
            report(.keyEventsRestored)
        }
        keyEventsDegraded = !health.receivesKeyEvents
    }

    private func run() {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: TapHealth.requestedMask,
                                          callback: Self.callback, userInfo: pointer),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            condition.lock()
            lifecycle = .idle
            condition.broadcast()
            condition.unlock()
            return
        }
        postDenied = false
        self.tap = tap
        let loop = CFRunLoopGetCurrent()!
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        checkKeyEvents("tap.started")
        condition.lock()
        runLoop = loop
        lifecycle = .running
        condition.broadcast()
        condition.unlock()

        CFRunLoopRun()

        releaseAll()
        CFMachPortInvalidate(tap)
        CFRunLoopRemoveSource(loop, source, .commonModes)
        self.tap = nil
        StudioLogger.shared.log("tap.stopped")
        condition.lock()
        runLoop = nil
        hardwareKeys.removeAll()
        lifecycle = .idle
        condition.broadcast()
        condition.unlock()
    }

    private static let callback: CGEventTapCallBack = { proxy, type, event, pointer in
        guard let pointer else { return Unmanaged.passUnretained(event) }
        let worker = Unmanaged<TapWorker>.fromOpaque(pointer).takeUnretainedValue()
        return worker.handle(proxy, type: type, event: event) ? nil : Unmanaged.passUnretained(event)
    }

    func handle(_ proxy: CGEventTapProxy?, type: CGEventType, event: CGEvent, hardwareFn: Bool = false) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            StudioLogger.shared.log("tap.disabled", ["reason": type == .tapDisabledByTimeout ? "timeout" : "userInput"])
            releaseAll()
            report(.disabled)
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) {
                    report(.restarted)
                    checkKeyEvents("tap.restarted")
                } else {
                    StudioLogger.shared.log("tap.restartFailed")
                    unavailable("键盘监听已停止")
                    report(.failed("键盘监听重启失败"))
                    CFRunLoopStop(CFRunLoopGetCurrent())
                }
            }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.marker,
              let keyCode = UInt16(exactly: event.getIntegerValueField(.keyboardEventKeycode)) else { return false }

        let isCapsEvent = type == .flagsChanged && keyCode == UInt16(kVK_CapsLock)
        if !pendingReleases.isEmpty && canPost() { flushReleases() }
        let isUp = type == .keyUp || (type == .flagsChanged && tracking.physicalChange(keyCode, flags: event.flags))
        if type == .keyUp { tracking.release(keyCode) }
        let repeatKey = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // If Quartz also reports this press, it owns the release. The shared
        // held/recorded sets below suppress the second keyDown in either order.
        if !hardwareFn, type == .keyDown, !repeatKey { hardwareOwned.remove(keyCode) }
        condition.lock()
        var snapshot = input
        if type == .keyDown, !repeatKey, snapshot.recordingHandler != nil { input.recordingHandler = nil }
        condition.unlock()
        // Fn may already be up by the time a queued bitmap reaches this thread.
        if hardwareFn { snapshot.hardwareFnHeld = true }

        func normalized(_ flags: CGEventFlags) -> KeyCombo {
            let modifiers = tracking.effectiveMacModifiers(for: keyCode, flags: flags, hardwareFnHeld: snapshot.hardwareFnHeld)
            return KeyCombo(keyCode: keyCode, modifiers: modifiers)
        }
        let tracing = snapshot.diagnostics || StudioLogger.debugEvents
        func trace(_ combo: KeyCombo, decision: String, action: MacAction? = nil) {
            StudioLogger.shared.log("tap.input", [
                "type": type == .flagsChanged ? "flagsChanged" : isUp ? "keyUp" : repeatKey ? "repeat" : "keyDown",
                "inputTimestamp": String(event.timestamp), "keyCode": String(keyCode), "rawFlags": event.flags.hex,
                "modifiers": combo.modifiers.isEmpty ? "none" : combo.modifiers.label,
                "hardwareFnHeld": String(snapshot.hardwareFnHeld), "frontmostBundleID": snapshot.frontmostBundleID ?? "",
                "decision": decision, "action": action?.logName ?? "", "source": hardwareFn ? "hardware" : "quartz"
            ])
        }
        let recording = snapshot.recordingHandler != nil && type != .keyUp
        if tracing && (recording || isUp || repeatKey || held[keyCode] != nil || passed.contains(keyCode)) {
            let action = held[keyCode]?.action
            let decision = recording || recorded.contains(keyCode) ? "record" : action == nil ? "passThrough" : "held"
            trace(normalized(recording ? event.flags : tracking.effective(event.flags)), decision: decision, action: action)
        }
        if let handler = snapshot.recordingHandler, recording {
            let modifiers = normalized(event.flags).modifiers
            if let value = RecordingEvent.input(keyCode: keyCode, modifiers: modifiers,
                                                flagsChanged: type == .flagsChanged, isRepeat: repeatKey) {
                notifications.async { handler(value) }
            }
            if type == .keyDown {
                if !repeatKey { recorded.insert(keyCode) }
                return true
            }
            if !isUp { forwardFlags(event); return false }
        }
        if isUp {
            if recorded.remove(keyCode) != nil { return true }
            passed.remove(keyCode)
            guard let replacement = held.removeValue(forKey: keyCode) else {
                forwardFlags(event)
                return false
            }
            guard replacement.action.needsRelease else { return true }
            let flags = tracking.physicalFlags(event.flags).subtracting(replacement.consumed)
            if !canPost() || !emit(replacement.action, down: false, flags: flags, repeatKey: false, proxy: proxy) {
                pendingReleases.append(replacement)
                releaseTarget(replacement.action)
            }
            return true
        }

        if repeatKey {
            if recorded.contains(keyCode) { return true }
            guard let replacement = held[keyCode] else {
                forwardFlags(event)
                return false
            }
            guard replacement.action.needsRelease, canPost() else { return true }
            let flags = tracking.physicalFlags(event.flags).subtracting(replacement.consumed)
            _ = emit(replacement.action, down: true, flags: flags, repeatKey: true, proxy: proxy)
            return true
        }
        if held[keyCode] != nil { return true }
        if passed.contains(keyCode) { forwardFlags(event); return false }
        var combo = tracking.ruleInput(for: keyCode, flags: event.flags, hardwareFnHeld: snapshot.hardwareFnHeld)
        func evaluate(_ input: KeyCombo) -> RemapDecision {
            snapshot.evaluator.evaluate(input, frontmostBundleID: snapshot.frontmostBundleID)
        }
        var decision = evaluate(combo)
        // A second binding to an already-held target must still acquire its own hold.
        if decision == .passThrough, !tracking.targets.isEmpty {
            let original = tracking.ruleInput(for: keyCode, flags: event.flags, hardwareFnHeld: snapshot.hardwareFnHeld,
                                              includeTargets: false)
            if case let .perform(.key(target)) = evaluate(original), !ModifierTrackingState.modifier(for: target.keyCode).isEmpty {
                combo = original
                decision = .perform(.key(target))
            }
        }
        if snapshot.diagnostics {
            report(.diagnostic(combo, decision, rawFlags: event.flags.summary, timestamp: event.timestamp))
        }
        guard snapshot.evaluator.config.l2Enabled, case let .perform(action) = decision else {
            if tracing { trace(combo, decision: "passThrough") }
            if !hardwareFn && !isCapsEvent { passed.insert(keyCode) }
            forwardFlags(event)
            return false
        }
        guard !action.needsPostAccess || canPost() else {
            trace(combo, decision: "postAccessDenied", action: action)
            if !hardwareFn && !isCapsEvent { passed.insert(keyCode) }
            forwardFlags(event)
            return false
        }
        trace(combo, decision: "perform", action: action)
        // Suppress this side before constructing the replacement, leaving a passed peer intact.
        tracking.suppress(keyCode)
        let session = isCapsEvent ? CGEventSource.flagsState(.combinedSessionState) : nil
        // The source key's implicit flag must not leak into a replacement letter, even on repeat/up.
        let consumed = combo.eventFlags
        let outputFlags = tracking.effective(event.flags, sessionFlags: session)
            .subtracting(consumed).subtracting(tracking.targets)
        if action.needsPostAccess {
            let emitted = isCapsEvent || !action.needsRelease
                ? emitPulse(action, flags: isCapsEvent ? outputFlags : [], proxy: proxy)
                : emit(action, down: true, flags: outputFlags, repeatKey: false, proxy: proxy)
            guard emitted else {
                tracking.unsuppress(keyCode)
                forwardFlags(event)
                report(.failed("无法创建替换事件", inputTimestamp: event.timestamp))
                return false
            }
        }
        if snapshot.diagnostics { report(.submitted(action)) }
        if !action.needsPostAccess { schedule(action, inputTimestamp: event.timestamp) }
        if !isCapsEvent { held[keyCode] = HeldAction(action: action, consumed: consumed, outputModifiers: outputFlags) }
        return true
    }

    private func forwardFlags(_ event: CGEvent) {
        event.flags = tracking.effective(event.flags)
    }

    private func releaseTarget(_ action: MacAction) {
        if case let .key(combo) = action {
            tracking.target(ModifierTrackingState.modifier(for: combo.keyCode), down: false)
        }
    }

    private func emit(_ action: MacAction, down: Bool, flags: CGEventFlags, repeatKey: Bool,
                      proxy: CGEventTapProxy?) -> Bool {
        guard let event = replacement(action, down: down, flags: flags, repeatKey: repeatKey) else { return false }
        if case let .key(combo) = action, !repeatKey {
            tracking.target(ModifierTrackingState.modifier(for: combo.keyCode), down: down)
        }
        post(event, proxy: proxy, action: action)
        return true
    }

    private func emitPulse(_ action: MacAction, flags: CGEventFlags, proxy: CGEventTapProxy?) -> Bool {
        let destination: MacAction
        switch action {
        case let .system(preset): destination = .key(preset.combo)
        case .missionControl: destination = .key(KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: .control))
        case .spotlight: destination = .key(KeyCombo(keyCode: UInt16(kVK_Space), modifiers: .command))
        default: destination = action
        }
        guard let down = replacement(destination, down: true, flags: flags, repeatKey: false),
              let up = replacement(destination, down: false, flags: flags, repeatKey: false) else { return false }
        post(down, proxy: proxy, action: action)
        post(up, proxy: proxy, action: action)
        return true
    }

    private func replacement(_ action: MacAction, down: Bool, flags: CGEventFlags, repeatKey: Bool) -> CGEvent? {
        guard let event = action.replacement(down: down, flags: flags, repeatKey: repeatKey) else {
            StudioLogger.shared.log("tap.createEventFailed", ["action": action.logName, "down": String(down)])
            return nil
        }
        return event
    }

    private func post(_ event: CGEvent, proxy: CGEventTapProxy?, action: MacAction) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        if case .media = action { postMedia(event) }
        else {
            if case let .system(preset) = action { event.flags = preset.combo.eventFlags }
            else { event.flags.formUnion(tracking.targets) }
            if let proxy { event.tapPostEvent(proxy) }
            else { event.post(tap: .cgSessionEventTap) }
        }
        StudioLogger.shared.log("tap.posted", ["action": action.logName, "flags": event.flags.hex,
                                              "eventType": String(event.type.rawValue)])
    }

    private func flushReleases() {
        for item in pendingReleases {
            if let event = replacement(item.action, down: false, flags: item.outputModifiers, repeatKey: false) {
                post(event, proxy: nil, action: item.action)
            }
        }
        pendingReleases.removeAll()
    }

    private func releaseAll() {
        pendingReleases.append(contentsOf: held.values.filter { $0.action.needsRelease })
        tracking = ModifierTrackingState()
        flushReleases()
        held.removeAll()
        hardwareOwned.removeAll()
        passed.removeAll()
        recorded.removeAll()
    }

    private func schedule(_ action: MacAction, inputTimestamp: UInt64) {
        @Sendable func log(_ event: String, _ fields: [String: String]) {
            var fields = fields
            fields["inputTimestamp"] = String(inputTimestamp)
            StudioLogger.shared.log(event, fields)
        }
        switch action {
        case let .keyboard(control):
            log("tap.keyboardAction", ["action": control.rawValue])
            report(.performKeyboard(control, inputTimestamp: inputTimestamp))
        case let .openApp(bundleID, name):
            Task { @MainActor [self] in
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) ?? running?.bundleURL else {
                    log("openApp.notFound", ["bundleID": bundleID])
                    report(.failed("找不到应用 \(name)", inputTimestamp: inputTimestamp))
                    return
                }
                if let app = running {
                    let unhidden = app.unhide()
                    let activated = app.activate(options: [])
                    log("openApp.activate", [
                        "bundleID": bundleID, "pid": String(app.processIdentifier),
                        "unhide": String(unhidden), "activate": String(activated)
                    ])
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do {
                    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                    log("openApp.opened", ["bundleID": bundleID, "path": url.path,
                                           "pid": String(app.processIdentifier), "active": String(app.isActive)])
                } catch {
                    log("openApp.failed", ["bundleID": bundleID, "path": url.path, "error": String(describing: error)])
                    report(.failed("无法打开应用 · \(error.localizedDescription)", inputTimestamp: inputTimestamp))
                }
            }
        case let .shortcut(name):
            Task.detached(priority: .utility) { [self] in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                process.arguments = ["run", name]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                process.terminationHandler = {
                    log("shortcut.exited", ["name": name, "status": String($0.terminationStatus),
                                            "reason": String(describing: $0.terminationReason)])
                    if $0.terminationStatus != 0 {
                        self.report(.failed("快捷指令「\(name)」退出状态 \($0.terminationStatus)", inputTimestamp: inputTimestamp))
                    }
                }
                do { try process.run() }
                catch {
                    log("shortcut.failed", ["name": name, "error": String(describing: error)])
                    report(.failed("无法运行快捷指令 · \(error.localizedDescription)", inputTimestamp: inputTimestamp))
                }
            }
        default:
            break
        }
    }
}

extension KeyCombo {
    var eventFlags: CGEventFlags {
        modifiers.eventFlags.union(MacKeyCode.hasImplicitFunctionFlag(keyCode) ? .maskSecondaryFn : [])
    }
}

extension MacAction {
    func replacement(down: Bool, flags: CGEventFlags, repeatKey: Bool) -> CGEvent? {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        switch self {
        case let .key(combo):
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: down) else { return nil }
            let modifier = ModifierTrackingState.modifier(for: combo.keyCode)
            event.flags = flags.union(combo.eventFlags)
            if !modifier.isEmpty {
                event.type = .flagsChanged
                if down { event.flags.formUnion(modifier) }
                else if !flags.contains(modifier) { event.flags.subtract(modifier) }
            }
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
            return event
        case let .media(key):
            let transition = down ? 0x0a : 0x0b
            let modifiers = NSEvent.ModifierFlags(rawValue: UInt(transition) << 8)
            let data = Int(key.rawValue) << 16 | transition << 8 | (repeatKey ? 1 : 0)
            let event = autoreleasepool {
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                   windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent
            }
            event?.setSource(source)
            return event
        case .system, .keyboard, .missionControl, .spotlight, .openApp, .shortcut, .disabled:
            return nil
        }
    }
}

private extension CGEventFlags {
    var hex: String { "0x" + String(rawValue, radix: 16) }

    var summary: String {
        let label = MacModifiers(self).label
        return label.isEmpty ? hex : "\(hex) \(label)"
    }
}

private extension MacAction {
    var logName: String {
        switch self {
        case let .key(combo): "key(\(combo.modifiers.label)\(combo.keyCode))"
        case let .media(key): "media(\(key))"
        case let .system(preset): "system(\(preset.rawValue))"
        case let .keyboard(control): "keyboard(\(control.rawValue))"
        case .missionControl: "missionControl"
        case .spotlight: "spotlight"
        case let .openApp(bundleID, _): "openApp(\(bundleID))"
        case let .shortcut(name): "shortcut(\(name))"
        case .disabled: "disabled"
        }
    }

    var needsRelease: Bool {
        switch self {
        case .key, .media: true
        default: false
        }
    }
}

private extension MacModifiers {
    static let quartz: [(Self, CGEventFlags)] = [
        (.control, .maskControl), (.option, .maskAlternate), (.command, .maskCommand),
        (.shift, .maskShift), (.function, .maskSecondaryFn),
    ]

    init(_ flags: CGEventFlags) {
        self = Self.quartz.reduce(into: []) { result, pair in
            if flags.contains(pair.1) { result.insert(pair.0) }
        }
    }

    var eventFlags: CGEventFlags {
        Self.quartz.reduce(into: []) { result, pair in
            if contains(pair.0) { result.insert(pair.1) }
        }
    }
}
