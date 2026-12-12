import AppKit
import Carbon
import Testing
@testable import LuthierApp

struct KeyEventPolicyTests {
    private func swallow(_ modifiers: NSEvent.ModifierFlags = [], code: Int = kVK_ANSI_A, text: Bool = false, recording: Bool = false,
                         frames: Bool = false, spectrum: Bool = false, interaction: Bool = false,
                         testing: Bool = false, preview: Bool = false) -> Bool {
        KeyEventPolicy.shouldSwallowForLivePreview(
            keyCode: UInt16(code), modifiers: modifiers, isEditingText: text, recording: recording, frameEditorActive: frames,
            spectrum: spectrum, interaction: interaction, testingInput: testing, preview: preview
        )
    }

    @Test func unmodifiedLettersAndEnterAreSilentOnlyDuringObservation() {
        #expect(swallow(spectrum: true))
        #expect(swallow(interaction: true))
        #expect(swallow(testing: true))
        #expect(swallow(.shift, preview: true))
        #expect(!swallow())
    }

    @Test func navigationPassesThroughWhileTypingStaysSilent() {
        for code in [kVK_Tab, kVK_Escape, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow] {
            #expect(!swallow(code: code, spectrum: true))
            #expect(!swallow(.shift, code: code, interaction: true, preview: true))
        }
        for code in [kVK_ANSI_A, kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter] {
            #expect(swallow(code: code, spectrum: true))
            #expect(swallow(code: code, interaction: true))
            #expect(swallow(code: code, preview: true))
        }
    }

    @Test func shortcutsEditorsAndRecordingKeepTheirEvents() {
        for modifiers: NSEvent.ModifierFlags in [.command, .control, .option, [.command, .shift]] {
            #expect(!swallow(modifiers, spectrum: true))
        }
        #expect(!swallow(text: true, spectrum: true))
        #expect(!swallow(recording: true, interaction: true))
        #expect(!swallow(frames: true, spectrum: true, preview: true))
    }
}
