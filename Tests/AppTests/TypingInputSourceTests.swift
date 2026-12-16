import XCTest
@testable import LuthierApp

final class TypingInputSourceTests: XCTestCase {
    /// Simulate changing the user's selection without touching the host's input sources.
    @MainActor
    private final class Keyboard {
        typealias Source = TypingInputSource.Source
        let abc = Source(id: "com.apple.keylayout.ABC", languages: [])
        let pinyin = Source(id: "pinyin", languages: ["zh-Hans", "en"])
        let alternate = Source(id: "alternate", languages: ["zh_TW"])
        var current = Source(id: "initial", languages: ["ja"])
        var recent: String?
        var unavailable: Set<String> = []
        var rejected: Set<String> = []
        var selections: [String] = []

        func makeController() -> TypingInputSource {
            let all = [current, abc, pinyin, alternate]
            return TypingInputSource { _ in
                let enabled = all.filter { !self.unavailable.contains($0.id) }
                return .init(current: self.current, enabled: enabled, recentID: self.recent) { id in
                    self.selections.append(id)
                    guard !self.rejected.contains(id), let source = enabled.first(where: { $0.id == id }) else {
                        return false
                    }
                    self.current = source
                    return true
                }
            }
        }
    }

    @MainActor
    func testRecentChineseThenEnglishAndOneRestore() async {
        let keyboard = Keyboard()
        keyboard.recent = keyboard.alternate.id
        let controller = keyboard.makeController()
        XCTAssertNil(controller.activate("zh"))
        XCTAssertNil(controller.activate("zh"))
        XCTAssertNil(controller.activate("en"))
        controller.restore()
        controller.restore()
        XCTAssertEqual(keyboard.selections, ["alternate", keyboard.abc.id, "initial"])
    }

    @MainActor
    func testManualChangeWinsAndBecomesThePreferredMode() async {
        let keyboard = Keyboard()
        keyboard.recent = keyboard.pinyin.id
        let controller = keyboard.makeController()
        XCTAssertNil(controller.activate("zh"))
        keyboard.current = keyboard.alternate
        controller.restore()
        XCTAssertEqual(keyboard.current.id, "alternate")
        XCTAssertNil(controller.activate("en"))
        XCTAssertNil(controller.activate("zh"))
        XCTAssertEqual(keyboard.selections, ["pinyin", keyboard.abc.id, "alternate"])
        controller.restore()
        XCTAssertEqual(keyboard.current.id, "alternate")
    }

    @MainActor
    func testManualChangeDuringPracticeUpdatesRestoreTarget() async {
        let keyboard = Keyboard()
        let controller = keyboard.makeController()
        XCTAssertNil(controller.activate("en"))
        keyboard.current = keyboard.alternate
        XCTAssertNil(controller.activate("en"))
        controller.restore()
        XCTAssertEqual(keyboard.current.id, "alternate")
    }

    @MainActor
    func testMissingOrRejectedModesNeverClaimOwnership() async {
        let keyboard = Keyboard()
        keyboard.unavailable = ["pinyin", "alternate"]
        keyboard.recent = "pinyin"
        let controller = keyboard.makeController()
        XCTAssertNotNil(controller.activate("zh"))
        XCTAssertTrue(keyboard.selections.isEmpty)
        keyboard.unavailable = []
        keyboard.rejected = ["pinyin", "alternate"]
        XCTAssertNotNil(controller.activate("zh"))
        controller.restore()
        XCTAssertEqual(keyboard.selections, ["pinyin", "alternate"])
        XCTAssertEqual(keyboard.current.id, "initial")
    }

    @MainActor
    func testFailedRecentModeFallsBackAndDisabledOriginalIsNotRestored() async {
        let keyboard = Keyboard()
        keyboard.recent = "pinyin"
        keyboard.rejected = ["pinyin"]
        let controller = keyboard.makeController()
        XCTAssertNil(controller.activate("zh"))
        keyboard.unavailable = ["initial"]
        controller.restore()
        XCTAssertEqual(keyboard.selections, ["pinyin", "alternate"])
    }
}
