import DriverASUSRog
import Foundation
import KeyboardKit
import Testing
@testable import LuthierApp

@MainActor
struct OnboardLightingTests {
    @Test func allTenEditorDefaultsEncodeForTheKeyboard() throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        #expect(EffectKind.allCases.count == 10)
        for kind in EffectKind.allCases {
            let effect = studio.newEffect(kind)
            #expect(effect.kind == kind)
            #expect(effect.direction == (kind.descriptor.directionOptions.first ?? 0))
            let frames = try RogFrame.lighting(effect)
            #expect(!frames.isEmpty)
        }
    }

    @Test func repairingAndSwitchingPreserveColorsAndBrightness() throws {
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        let draft = LightingEffect(kind: .quicksand, color: RGB(32, 52, 11), secondaryColor: RGB(23, 5, 74),
                                   brightness: 31, direction: 0)
        studio.draftEffect = draft
        var effect = try #require(studio.editingEffect)
        #expect(effect.direction == 2)
        _ = try RogFrame.lighting(effect)
        effect.direction = 6
        effect.palette = Array(repeating: RGB(100, 90, 20), count: 6)
        studio.editEffect(effect)
        #expect(studio.editingEffect == effect)

        effect.brightness = 0
        studio.editEffect(effect)
        #expect(studio.restoreBrightness == 31)
        let switched = studio.quickEffect(.rainbow)
        #expect(switched.brightness == 0)
        #expect(switched.color == draft.color && switched.secondaryColor == draft.secondaryColor)
        #expect(switched.direction == 0)
        #expect(studio.editingEffect == effect)
        _ = try RogFrame.lighting(switched)
        studio.draftEffect = switched
        let restored = studio.quickEffect(.quicksand)
        #expect(restored.palette == effect.palette)
        _ = try RogFrame.lighting(restored)
    }
}
