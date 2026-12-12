import Foundation
import KeyboardKit
import LightingEngine
import Testing
@testable import LuthierApp

struct FrameEditingTests {
    @Test func fillAndMirrorUseTemplateGeometry() throws {
        let templates = try TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)).load().templates
        try #require(!templates.isEmpty)
        for template in templates {
            let layout = template.layout
            let first = try #require(layout.keys.min { ($0.y, $0.x) < ($1.y, $1.x) })
            let last = try #require(layout.keys.filter { $0.y == first.y }.max { $0.x < $1.x })
            var differentRow = first
            differentRow.y += 1
            var differentGroup = first
            differentGroup.group = UUID().uuidString
            #expect(!FillScope.row.includes(differentRow, from: first))
            #expect(FillScope.row.includes(differentGroup, from: first))
            #expect(!FillScope.group.includes(differentGroup, from: first))
            #expect(FillScope.all.includes(differentGroup, from: first))
            let original = [first.id: RGB(255, 0, 0)]
            let flipped = FramePattern.mirror(original, layout: layout, horizontal: true)
            #expect(flipped == [last.id: RGB(255, 0, 0)])
            for horizontal in [true, false] {
                let once = FramePattern.mirror(original, layout: layout, horizontal: horizontal)
                #expect(FramePattern.mirror(once, layout: layout, horizontal: horizontal) == original)
            }
        }
    }

    @Test func transitionUsesBlackForMissingKeysAndCreatesANewFrame() {
        let a = Keyframe(holdMs: 121, colors: ["a": RGB(120, 60, 0), "b": RGB(100, 0, 0)])
        let b = Keyframe(colors: ["a": RGB(0, 0, 100), "c": RGB(0, 160, 0)])
        let mid = FramePattern.transition(from: a, to: b)
        #expect(mid.id != a.id && mid.id != b.id)
        #expect(mid.holdMs == a.holdMs)
        #expect(mid.colors == ["a": RGB(60, 30, 50), "b": RGB(50, 0, 0), "c": RGB(0, 80, 0)])
    }
}
