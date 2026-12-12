import AppKit
@preconcurrency import ApplicationServices
import Carbon
import IOKit.hidsystem
import Foundation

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
    case disabled, restarted, failed(String), postAccessDenied, postAccessRestored
    case diagnostic(KeyCombo, RemapDecision)
    case submitted(MacAction)
}

struct ModifierTrackingState {
    private(set) var heldPhysicalModifiers: [UInt16: CGEventFlags] = [:]
    private(set) var suppressedSourceFlags: [UInt16: CGEventFlags] = [:]
    private(set) var targetModifierCounts: [UInt64: Int] = [:]

    // flagsChanged carries an aggregate flag even when one of two sides is released.
    mutating func physicalChange(_ code: UInt16, flags: CGEventFlags) -> Bool {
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

    public func setHardwareFnHeld(_ held: Bool) { worker.update { $0.hardwareFnHeld = held } }

    public func setFrontmostBundleID(_ id: String?) { worker.update { $0.frontmostBundleID = id } }

    public func setRecordingHandler(_ handler: (@Sendable (RecordingEvent) -> Void)?) {
        worker.update { $0.recordingHandler = handler }
    }

    public func setEventCallback(_ callback: (@Sendable (TapRuntimeEvent) -> Void)?) {
        worker.update { $0.callback = callback }
    }

    public func setDiagnosticsEnabled(_ enabled: Bool) { worker.update { $0.diagnostics = enabled } }

    public func start() throws {
        do {
            guard accessibilityTrusted() else { throw EventTapError.accessibilityRequired }
            try worker.start()
        } catch {
            worker.unavailable(error.localizedDescription)
            throw error
        }
    }

    public func stop() { worker.stop() }

    deinit { worker.stop() }
}

private final class TapWorker: @unchecked Sendable {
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
        let callback = input.callback
        condition.unlock()
        if let callback { notifications.async { callback(event) } }
    }

    private var postDenied = false

    private func canPost() -> Bool {
        guard CGPreflightPostEventAccess() else {
            if !postDenied { report(.postAccessDenied) }
            postDenied = true
            return false
        }
        if postDenied { report(.postAccessRestored) }
        postDenied = false
        return true
    }

    private enum Lifecycle { case idle, starting, running, stopping }
    private struct HeldAction {
        let action: MacAction
        let consumed: MacModifiers
        let outputModifiers: CGEventFlags
    }

    private static let marker: Int64 = 0x4b465247
    private let condition = NSCondition()
    private var input = Input()
    private var lifecycle = Lifecycle.idle
    private var runLoop: CFRunLoop?

    // The following properties are confined to the event tap's thread.
    private var tap: CFMachPort?
    private var held: [UInt16: HeldAction] = [:]
    private var passed = Set<UInt16>()
    private var recorded = Set<UInt16>()
    private var tracking = ModifierTrackingState()
    private var pendingReleases: [HeldAction] = []

    func update(_ change: (inout Input) -> Void) {
        condition.lock()
        change(&input)
        condition.unlock()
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
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                self.releaseAll()
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(runLoop)
        }
        condition.unlock()
    }

    private func run() {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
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
        condition.lock()
        runLoop = nil
        lifecycle = .idle
        condition.broadcast()
        condition.unlock()
    }

    private static let callback: CGEventTapCallBack = { proxy, type, event, pointer in
        guard let pointer else { return Unmanaged.passUnretained(event) }
        let worker = Unmanaged<TapWorker>.fromOpaque(pointer).takeUnretainedValue()
        return worker.handle(proxy, type: type, event: event) ? nil : Unmanaged.passUnretained(event)
    }

    private func handle(_ proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            releaseAll()
            report(.disabled)
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) { report(.restarted) }
                else {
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
        let sourceModifier = ModifierTrackingState.modifier(for: keyCode)
        if !pendingReleases.isEmpty && canPost() { flushReleases() }
        let isUp = type == .keyUp || (type == .flagsChanged && tracking.physicalChange(keyCode, flags: event.flags))
        if type == .keyUp { tracking.release(keyCode) }
        let repeatKey = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        condition.lock()
        let snapshot = input
        if type == .keyDown, !repeatKey, snapshot.recordingHandler != nil { input.recordingHandler = nil }
        condition.unlock()
        if let handler = snapshot.recordingHandler, type == .keyDown || type == .flagsChanged {
            let modifiers = MacModifiers(event.flags).union(snapshot.hardwareFnHeld ? .function : [])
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
            let flags = tracking.physicalFlags(event.flags).subtracting(replacement.consumed.eventFlags)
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
            let flags = tracking.physicalFlags(event.flags).subtracting(replacement.consumed.eventFlags)
            _ = emit(replacement.action, down: true, flags: flags, repeatKey: true, proxy: proxy)
            return true
        }
        if held[keyCode] != nil { return true }
        if passed.contains(keyCode) { forwardFlags(event); return false }
        let physical = tracking.physicalFlags(event.flags).subtracting(sourceModifier)
        var modifiers = MacModifiers(physical.union(tracking.targets))
        func evaluate(_ flags: MacModifiers) -> RemapDecision {
            snapshot.evaluator.evaluate(keyCode: keyCode, flags: flags, hwFnHeld: snapshot.hardwareFnHeld,
                                        frontmostBundleID: snapshot.frontmostBundleID)
        }
        var decision = evaluate(modifiers)
        // A second binding to an already-held target must still acquire its own hold.
        if decision == .passThrough, !tracking.targets.isEmpty,
           case let .perform(.key(combo)) = evaluate(MacModifiers(physical)),
           !ModifierTrackingState.modifier(for: combo.keyCode).isEmpty {
            modifiers = MacModifiers(physical)
            decision = .perform(.key(combo))
        }
        if snapshot.diagnostics {
            let flags = modifiers.union(snapshot.hardwareFnHeld ? .function : [])
            report(.diagnostic(.init(keyCode: keyCode, modifiers: flags), decision))
        }
        guard snapshot.evaluator.config.l2Enabled, case let .perform(action) = decision,
              action == .disabled || canPost() else {
            if !isCapsEvent { passed.insert(keyCode) }
            forwardFlags(event)
            return false
        }
        // Suppress this side before constructing the replacement, leaving a passed peer intact.
        tracking.suppress(keyCode)
        let session = isCapsEvent ? CGEventSource.flagsState(.combinedSessionState) : nil
        let outputFlags = tracking.effective(event.flags, sessionFlags: session)
            .subtracting(modifiers.eventFlags).subtracting(tracking.targets)
        if isCapsEvent {
            guard emitPulse(action, flags: outputFlags, proxy: proxy) else {
                report(.failed("无法创建替换事件"))
                return false
            }
            if snapshot.diagnostics { report(.submitted(action)) }
            return true
        }
        guard emit(action, down: true, flags: outputFlags, repeatKey: false, proxy: proxy) else {
            tracking.unsuppress(keyCode)
            forwardFlags(event)
            report(.failed("无法创建替换事件"))
            return false
        }
        if snapshot.diagnostics { report(.submitted(action)) }
        held[keyCode] = HeldAction(action: action, consumed: modifiers, outputModifiers: outputFlags)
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
                      proxy: CGEventTapProxy) -> Bool {
        switch action {
        case .disabled:
            return true
        case .openApp, .shortcut:
            if down && !repeatKey { schedule(action) }
            return true
        case .missionControl, .spotlight:
            return !down || repeatKey || emitPulse(action, flags: [], proxy: proxy)
        case .key, .media:
            guard let event = replacement(action, down: down, flags: flags, repeatKey: repeatKey) else { return false }
            if case let .key(combo) = action, !repeatKey {
                tracking.target(ModifierTrackingState.modifier(for: combo.keyCode), down: down)
                event.flags.formUnion(tracking.targets)
            }
            post(event, proxy: proxy, action: action)
            return true
        }
    }

    private func emitPulse(_ action: MacAction, flags: CGEventFlags, proxy: CGEventTapProxy) -> Bool {
        let destination: MacAction
        switch action {
        case .missionControl: destination = .key(KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: .control))
        case .disabled, .openApp, .shortcut:
            return emit(action, down: true, flags: flags, repeatKey: false, proxy: proxy)
        case .spotlight: destination = .key(KeyCombo(keyCode: UInt16(kVK_Space), modifiers: .command))
        default: destination = action
        }
        guard let down = replacement(destination, down: true, flags: flags, repeatKey: false),
              let up = replacement(destination, down: false, flags: flags, repeatKey: false) else { return false }
        up.flags.formUnion(tracking.targets)
        post(down, proxy: proxy, action: destination)
        post(up, proxy: proxy, action: destination)
        return true
    }

    private func replacement(_ action: MacAction, down: Bool, flags: CGEventFlags, repeatKey: Bool) -> CGEvent? {
        switch action {
        case let .key(combo):
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: combo.keyCode, keyDown: down) else { return nil }
            let modifier = ModifierTrackingState.modifier(for: combo.keyCode)
            event.flags = flags.union(tracking.targets).union(combo.modifiers.eventFlags)
            if !modifier.isEmpty {
                event.type = .flagsChanged
                if down { event.flags.formUnion(modifier) }
                else if !flags.contains(modifier) { event.flags.subtract(modifier) }
            }
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
            return event
        case let .media(key):
            let transition = down ? 0x0a : 0x0b
            let data = Int(key.rawValue) << 16 | transition << 8 | (repeatKey ? 1 : 0)
            return NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent
        case .missionControl, .spotlight, .openApp, .shortcut, .disabled:
            return nil
        }
    }

    private func post(_ event: CGEvent, proxy: CGEventTapProxy, action: MacAction) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        if case .media = action { event.post(tap: .cghidEventTap) }
        else { event.tapPostEvent(proxy) }
    }

    private func flushReleases() {
        for item in pendingReleases {
            if let event = replacement(item.action, down: false, flags: item.outputModifiers, repeatKey: false) {
                event.flags.formUnion(tracking.targets)
                event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                if case .media = item.action { event.post(tap: .cghidEventTap) }
                else { event.post(tap: .cgSessionEventTap) }
            }
        }
        pendingReleases.removeAll()
    }

    private func releaseAll() {
        pendingReleases.append(contentsOf: held.values.filter { $0.action.needsRelease })
        tracking = ModifierTrackingState()
        flushReleases()
        held.removeAll()
        passed.removeAll()
        recorded.removeAll()
    }

    private func schedule(_ action: MacAction) {
        switch action {
        case let .openApp(bundleID, name):
            Task { @MainActor [self] in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                    report(.failed("找不到应用 \(name)"))
                    return
                }
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                    app.unhide()
                    // On macOS 14 and later activate() always requests foreground activation.
                    app.activate(options: [])
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration) }
                catch { report(.failed("无法打开应用 · \(error.localizedDescription)")) }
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
                    if $0.terminationStatus != 0 { self.report(.failed("快捷指令「\(name)」退出状态 \($0.terminationStatus)")) }
                }
                do { try process.run() }
                catch { report(.failed("无法运行快捷指令 · \(error.localizedDescription)")) }
            }
        default:
            break
        }
    }
}

private extension MacAction {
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
