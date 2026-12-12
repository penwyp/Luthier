import Carbon
import CoreGraphics
import Foundation
import Testing
@testable import MacRemap

struct MacRemapReliabilityTests {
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
