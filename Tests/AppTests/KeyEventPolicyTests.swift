import AppKit
import Carbon
import Testing
@testable import LuthierApp

struct KeyEventPolicyTests {
    private func swallow(_ modifiers: NSEvent.ModifierFlags = [], code: Int = kVK_ANSI_A, text: Bool = false, recording: Bool = false,
                         frames: Bool = false, spectrum: Bool = false, interaction: Bool = false,
                         testing: Bool = false, preview: Bool = false, keymapActive: Bool = false) -> Bool {
        KeyEventPolicy.shouldSwallowForLivePreview(
            keyCode: UInt16(code), modifiers: modifiers, isEditingText: text, recording: recording, frameEditorActive: frames,
            spectrum: spectrum, interaction: interaction, testingInput: testing, preview: preview, keymapActive: keymapActive
        )
    }

    @Test func keymapSilencesPlainKeysWithoutTakingOverNavigationOrEditing() {
        #expect(swallow(keymapActive: true))
        #expect(swallow(.function, code: kVK_F1, keymapActive: true))
        #expect(swallow(.shift, keymapActive: true))
        #expect(!swallow(code: kVK_Escape, keymapActive: true))
        #expect(!swallow(code: kVK_Tab, keymapActive: true))
        #expect(!swallow(.command, code: kVK_ANSI_S, keymapActive: true))
        #expect(!swallow(.control, keymapActive: true))
        #expect(!swallow(.option, keymapActive: true))
        #expect(!swallow(text: true, keymapActive: true))
        #expect(!swallow(recording: true, keymapActive: true))
        #expect(!swallow(frames: true, keymapActive: true))
    }

    @Test func livePreviewAndInputTestingSilenceOrdinaryKeys() {
        for code in [kVK_F1, kVK_F20, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
                     kVK_ANSI_A, kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete] {
            #expect(!swallow(code: code))
            #expect(swallow(code: code, testing: true))
            #expect(swallow(code: code, spectrum: true))
            #expect(swallow(code: code, interaction: true))
            #expect(swallow(code: code, preview: true))
        }
        #expect(swallow(.shift, preview: true))
        #expect(swallow(.function, code: kVK_F1, spectrum: true))
    }

    @Test func onlyInputTestingSilencesTabAndEscapeAlwaysPassesThrough() {
        #expect(swallow(code: kVK_Tab, testing: true))
        #expect(swallow(.shift, code: kVK_Tab, testing: true, preview: true))
        #expect(!swallow(code: kVK_Tab, spectrum: true))
        #expect(!swallow(.shift, code: kVK_Tab, interaction: true, preview: true))
        #expect(!swallow(code: kVK_Escape, preview: true))
        #expect(!swallow(code: kVK_Escape, spectrum: true))
        #expect(!swallow(code: kVK_Escape, testing: true))
    }

    @Test func shortcutsEditorsAndRecordingKeepTheirEvents() {
        for modifiers: NSEvent.ModifierFlags in [.command, .control, .option, [.command, .shift]] {
            #expect(!swallow(modifiers, spectrum: true))
            #expect(!swallow(modifiers, testing: true))
        }
        #expect(!swallow(text: true, spectrum: true, testing: true))
        #expect(!swallow(recording: true, interaction: true, testing: true))
        #expect(!swallow(frames: true, spectrum: true, testing: true, preview: true))
    }
}
