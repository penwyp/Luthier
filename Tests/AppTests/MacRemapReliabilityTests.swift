import AppKit
import Carbon
import CoreGraphics
import Foundation
import IOKit.hidsystem
import KeyboardKit
import DriverASUSRog
import os
import Testing
@testable import MacRemap
@testable import LuthierApp

struct MacRemapReliabilityTests {
    @Test func fnRowDispatchesBrightnessOnceWithOrWithoutQuartz() throws {
        let template = try #require(TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)).load().templates.first { $0.id == "asus.rog.azoth-extreme-se.ansi" })
        let parser = RogEventParser(template: template)
        var resolver = MappingResolver(layout: template.layout)
        let output = OSAllocatedUnfairLock(initialState: [Int]())
        let worker = TapWorker(postAccess: { true }, postMedia: { event in
            let data = NSEvent(cgEvent: event)?.data1 ?? -1
            output.withLock { $0.append(data) }
        })
        let f1 = UInt16(kVK_F1), f2 = UInt16(kVK_F2)
        worker.update {
            $0.evaluator.config.l2Enabled = true
            $0.evaluator.config.customRules = [
                .init(input: .init(keyCode: f1), action: .disabled),
                .init(input: .init(keyCode: f2), action: .disabled),
                .init(input: .init(keyCode: f1, modifiers: .function), action: .media(.brightnessDown)),
                .init(input: .init(keyCode: f2, modifiers: .function), action: .media(.brightnessUp)),
            ]
        }
        var previous = Set<UInt16>()
        func report(_ bytes: [UInt8]) {
            guard case let .keys(layer, pressed) = parser.parse(bytes) else {
                Issue.record("Invalid key report")
                return
            }
            let current = resolver.hardwareFunctionKeys(Set(pressed), layer: layer)
            worker.processFunctionRow(from: previous, to: current)
            previous = current
        }
        report([0x71, 0, 2])
        report([0x61, 0, 1])
        #expect(previous.isEmpty)
        report([0x61, 0, 3])
        report([0x61, 0, 3])
        report([0x61, 0, 1])
        report([0x61, 0, 1, 4])
        report([0x71, 0])
        report([0x61, 0, 3])
        report([0x61, 0])
        #expect(output.withLock { $0 } == [0x30a00, 0x30b00, 0x20a00, 0x20b00, 0x30a00, 0x30b00])
        worker.update { $0.hardwareFnHeld = true }
        for hardwareFirst in [true, false] {
            output.withLock { $0.removeAll() }
            let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: f1, keyDown: true))
            let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: f1, keyDown: false))
            if hardwareFirst { report([0x61, 0, 3]) }
            #expect(worker.handle(nil, type: .keyDown, event: down))
            if !hardwareFirst { report([0x61, 0, 3]) }
            report([0x61, 0, 1])
            #expect(worker.handle(nil, type: .keyUp, event: up))
            #expect(output.withLock { $0 } == [0x30a00, 0x30b00])
        }
        resolver.firmware = [.init(keyID: "F1", layer: .fn, action: .key(113))]
        report([0x61, 0, 3])
        #expect(previous.isEmpty)
    }

    @Test @MainActor func outputRecorderCapturesLocallyWithoutStartingTap() async throws {
        let app = NSApplication.shared
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), trustCheck: { _ in false },
                                 listenCheck: { false })
        defer { studio.cancelRecording() }
        for demo in [false, true] {
            studio.demo = demo
            for (code, flags, expected): (Int, NSEvent.ModifierFlags, MacModifiers) in [
                (kVK_F1, .function, []), (kVK_Space, .option, .option), (kVK_ANSI_4, [.command, .shift], [.command, .shift]),
                (kVK_Escape, [], []),
            ] {
                var captured: KeyCombo?
                studio.recordCombo(target: .output) { captured = $0 }
                try #require(studio.recording && !studio.tapRunning)
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                         isARepeat: false, keyCode: UInt16(code)))
                app.sendEvent(event)
                for _ in 0..<20 where studio.recording { await Task.yield() }
                #expect(!studio.recording && studio.localKeyMonitor == nil)
                #expect(captured == (code == kVK_Escape ? nil : KeyCombo(keyCode: UInt16(code), modifiers: expected)))
            }
        }
    }

    @Test @MainActor func presetSymbolsAndOutputFlags() throws {
        for symbol in SystemPresetAction.allCases.map(\.symbol) + KeyboardControlAction.allCases.map(\.symbol) {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
        #expect(SystemPresetAction.screenshotArea.combo == KeyCombo(keyCode: UInt16(kVK_ANSI_4), modifiers: [.shift, .command]))
        #expect(SystemPresetAction.spaceLeft.combo.eventFlags == [.maskControl, .maskSecondaryFn])
        #expect(SystemPresetAction.lockScreen.shortcutHint == "⌃⌘Q")
    }

    @Test func tapHealthRequiresBothKeyEventsFromEnabledTapsOfThisProcess() {
        func tap(_ type: CGEventType, pid: pid_t = 7, enabled: Bool = true) -> CGEventTapInformation {
            var info = CGEventTapInformation()
            info.tappingProcess = pid
            info.enabled = enabled
            info.eventsOfInterest = 1 << type.rawValue
            return info
        }
        var taps = [tap(.flagsChanged), tap(.keyUp, pid: 8), tap(.keyDown, enabled: false)]
        #expect(!TapHealth(taps: taps, pid: 9).hasActiveTap)
        #expect(!TapHealth(taps: taps, pid: 7).receivesKeyEvents)
        taps.append(tap(.keyDown))
        let partial = TapHealth(taps: taps, pid: 7)
        #expect(partial.hasActiveTap && partial.tapEnabled && !partial.receivesKeyEvents)
        #expect(partial.eventsOfInterest == tap(.flagsChanged).eventsOfInterest | tap(.keyDown).eventsOfInterest)
        taps.append(tap(.keyUp))
        #expect(TapHealth(taps: taps, pid: 7) == .healthy)
    }

    @Test func functionRowUsesOnlyExplicitFnForMatchingAndRecording() {
        let code = UInt16(kVK_F1)
        let bare = KeyCombo(keyCode: code)
        let fn = KeyCombo(keyCode: code, modifiers: .function)
        var tracking = ModifierTrackingState()
        func input(hardware: Bool = false) -> KeyCombo {
            tracking.ruleInput(for: code, flags: .maskSecondaryFn, hardwareFnHeld: hardware)
        }
        var config = MacRemapConfig()
        config.l2Enabled = true
        config.macFunctionRowEnabled = true
        func decision(_ combo: KeyCombo) -> RemapDecision {
            RuleEvaluator(config: config).evaluate(combo, frontmostBundleID: nil)
        }
        #expect(input() == bare)
        #expect(decision(input()) == .perform(.media(.brightnessDown)))
        #expect(input(hardware: true) == fn)
        #expect(decision(input(hardware: true)) == .passThrough)
        let launch = MacAction.openApp(bundleID: "com.example.editor", name: "Editor")
        config.customRules = [.init(input: bare, action: launch), .init(input: fn, action: .spotlight)]
        #expect(decision(input()) == .perform(launch))
        #expect(decision(input(hardware: true)) == .perform(.spotlight))
        _ = tracking.physicalChange(UInt16(kVK_Function), flags: .maskSecondaryFn)
        #expect(input() == fn)
        _ = tracking.physicalChange(UInt16(kVK_Function), flags: [])
        #expect(input() == bare)
        let flags = tracking.effectiveMacModifiers(for: code, flags: [.maskSecondaryFn, .maskCommand], hardwareFnHeld: false)
        #expect(RecordingEvent.input(keyCode: code, modifiers: flags, flagsChanged: false, isRepeat: false)
                == .captured(.init(keyCode: code, modifiers: .command)))
    }

    @Test func fnCanItselfBeARuleSourceOrHeldTarget() {
        var tracking = ModifierTrackingState()
        let fn = UInt16(kVK_Function)
        let f1 = UInt16(kVK_F1)
        _ = tracking.physicalChange(fn, flags: .maskSecondaryFn)
        #expect(tracking.ruleInput(for: fn, flags: .maskSecondaryFn, hardwareFnHeld: false) == KeyCombo(keyCode: fn))
        tracking.suppress(fn)
        #expect(tracking.ruleInput(for: f1, flags: .maskSecondaryFn, hardwareFnHeld: false).modifiers.isEmpty)
        tracking.release(fn)
        tracking.target(.maskSecondaryFn, down: true)
        #expect(tracking.ruleInput(for: f1, flags: .maskSecondaryFn, hardwareFnHeld: false).modifiers == .function)
    }

    @Test func implicitFnIsKeySpecific() {
        let state = ModifierTrackingState()
        for code in [kVK_F1, kVK_F12, kVK_F13, kVK_F20, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
                     kVK_ForwardDelete, kVK_Home, kVK_End, kVK_Help, kVK_PageUp, kVK_PageDown] {
            #expect(MacKeyCode.hasImplicitFunctionFlag(UInt16(code)))
            #expect(state.effectiveMacModifiers(for: UInt16(code), flags: .maskSecondaryFn, hardwareFnHeld: false).isEmpty)
        }
        let letter = UInt16(kVK_ANSI_A)
        #expect(!MacKeyCode.hasImplicitFunctionFlag(letter))
        #expect(state.effectiveMacModifiers(for: letter, flags: .maskSecondaryFn, hardwareFnHeld: false) == .function)
    }

    @Test func onlySyntheticEventsRequirePostAccess() {
        for action: MacAction in [.disabled, .openApp(bundleID: "app", name: "App"), .shortcut(name: "Run")] {
            #expect(!action.needsPostAccess)
        }
        for action: MacAction in [.key(.init(keyCode: 0)), .media(.mute), .missionControl, .spotlight] {
            #expect(action.needsPostAccess)
        }
    }

    @Test func replacementFlagsFollowTheDestinationKey() {
        let letter = UInt16(kVK_ANSI_A)
        #expect(KeyCombo(keyCode: UInt16(kVK_F1)).eventFlags == .maskSecondaryFn)
        #expect(KeyCombo(keyCode: letter).eventFlags.isEmpty)
        #expect(KeyCombo(keyCode: letter, modifiers: .function).eventFlags == .maskSecondaryFn)
        let arrow = KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: .control)
        #expect(arrow.eventFlags == [.maskSecondaryFn, .maskControl])
    }

    @Test func legacyMediaKeysProduceTrackEventsWithNXTransitions() throws {
        for (legacy, key, nx) in [("19", MediaKey.next, NX_KEYTYPE_NEXT), ("20", .previous, NX_KEYTYPE_PREVIOUS)] {
            #expect(try JSONDecoder().decode(MediaKey.self, from: Data(legacy.utf8)) == key)
            #expect(try JSONEncoder().encode(key) == Data(String(nx).utf8))
            for (down, repeated) in [(true, false), (true, true), (false, false)] {
                let event = try #require(MacAction.media(key).replacement(down: down, flags: [], repeatKey: repeated))
                let media = try #require(NSEvent(cgEvent: event))
                let transition = down ? 0xA00 : 0xB00
                #expect(media.type == .systemDefined && media.subtype.rawValue == 8)
                // NSEvent(cgEvent:) masks low device bits. Check the actual event sent to Quartz.
                #expect(event.flags.rawValue == UInt64(transition))
                #expect(event.getIntegerValueField(.eventSourceStateID) == CGEventSourceStateID.hidSystemState.rawValue)
                #expect(media.data1 == (Int(nx) << 16 | transition | (repeated ? 1 : 0)))
            }
        }
    }

    @Test func leftAndRightSourcesRemainIndependent() {
        let pairs: [(Int, Int, CGEventFlags)] = [
            (kVK_Control, kVK_RightControl, .maskControl),
            (kVK_Option, kVK_RightOption, .maskAlternate),
            (kVK_Shift, kVK_RightShift, .maskShift),
            (kVK_Command, kVK_RightCommand, .maskCommand),
        ]
        for (leftCode, rightCode, flag) in pairs {
            let left = UInt16(leftCode)
            let right = UInt16(rightCode)
            var state = ModifierTrackingState()
            func change(_ code: UInt16, _ flags: CGEventFlags) -> Bool {
                state.physicalChange(code, flags: flags)
            }
            #expect(change(left, flag) == false)
            state.suppress(left)
            #expect(state.effective(flag.union(ModifierTrackingState.sideMask(left))).isEmpty)
            #expect(change(right, flag) == false)
            #expect(state.effective(flag) == flag)
            #expect(change(right, flag))
            #expect(state.effective(flag).isEmpty)
            #expect(change(left, []))
            #expect(state.suppressedSourceFlags.isEmpty && state.heldPhysicalModifiers.isEmpty)

            #expect(change(right, flag) == false)
            #expect(change(left, flag) == false)
            state.suppress(left)
            #expect(change(left, flag))
            #expect(state.effective(flag) == flag)
            #expect(change(right, []))
        }
    }

    @Test func targetHoldsAreReferenceCountedAndIndependentFromSourceSuppression() {
        var state = ModifierTrackingState()
        let source = UInt16(kVK_Control)
        _ = state.physicalChange(source, flags: .maskControl)
        state.suppress(source)
        state.target(.maskCommand, down: true)
        state.target(.maskCommand, down: true)
        #expect(state.effective(.maskControl) == .maskCommand)
        state.target(.maskCommand, down: false)
        #expect(state.effective(.maskControl) == .maskCommand)
        state.release(source)
        #expect(state.effective([]) == .maskCommand)
        state.target(.maskCommand, down: false)
        #expect(state.effective([]).isEmpty)
        #expect(state.targetModifierCounts.isEmpty)
    }

    @Test func capsLockPulseDoesNotChangeLaterTyping() {
        let state = ModifierTrackingState()
        #expect(state.effective(.maskAlphaShift, sessionFlags: []).isEmpty)
        #expect(state.effective(.maskAlphaShift) == .maskAlphaShift)
        #expect(state.effective([], sessionFlags: .maskAlphaShift) == .maskAlphaShift)
        #expect(state.effective([]).isEmpty)
    }

    @Test func mergingPreservesExternalPagesAndRemovesOnlyManagedValues() throws {
        let page: UInt64 = 7 << 32
        let external: [UInt64: UInt64] = [page + 4: page + 5, (12 << 32) + 7: page + 6]
        let original = HidutilMapping(sourceUsage: 7, destinationUsage: 8)
        let updated = HidutilMapping(sourceUsage: 7, destinationUsage: 9)
        let added = try HidutilRemapper.merged(external, replacing: [], with: [original])
        let changed = try HidutilRemapper.merged(added, replacing: [original], with: [updated])
        #expect(changed[page + 7] == page + 9)
        #expect(try HidutilRemapper.merged(changed, replacing: [updated], with: []) == external)
        #expect(try HidutilRemapper.merged(changed, replacing: [original], with: []) == changed)
        #expect(HidutilRemapper.parse(Data("invalid output".utf8)) == nil)
        let rows = "[{\"HIDKeyboardModifierMappingSrc\":51539607559,\"HIDKeyboardModifierMappingDst\":30064771078}]"
        #expect(HidutilRemapper.parse(Data(rows.utf8)) == [(12 << 32) + 7: page + 6])
    }

    @Test func deviceMatchUsesModelButLiveMatchKeepsLocation() throws {
        let first = HidutilTarget(vendorID: 11, productID: 33, locationID: 55)
        let second = HidutilTarget(vendorID: 11, productID: 33, locationID: 88)
        #expect(first.matchesDevice(second))
        #expect(!first.matchesDevice(.init(vendorID: 11, productID: 44, locationID: 55)))
        #expect(try HidutilRemapper.matchingJSON(for: first) != HidutilRemapper.matchingJSON(for: second))
    }

    @Test func globalRuleOnlyWarnsForEnabledScopedOverrides() {
        let input = KeyCombo(keyCode: 4)
        let global = HostRemapRule(input: input, action: .disabled)
        let scoped = HostRemapRule(input: input, action: .spotlight, appScope: ["editor"])
        let disabled = HostRemapRule(input: input, action: .missionControl, appScope: ["mail"], enabled: false)
        #expect(RuleConflictChecker.check(candidate: global, existing: [disabled, scoped],
                                          macFunctionRowEnabled: false) == [.shadowedByScoped(scoped)])
    }
}
