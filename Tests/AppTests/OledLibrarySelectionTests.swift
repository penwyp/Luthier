import Foundation
import Testing
@testable import LuthierApp

struct OledLibrarySelectionTests {
    @Test func commandClicksKeepOrderAndContextMenusRespectTheirTarget() {
        let ids = ["A", "B", "C", "D"]
        var selection = OledLibrarySelection<String>()
        selection.click("D", visible: ids, toggle: false, range: false)
        selection.click("B", visible: ids, toggle: true, range: false)
        #expect(selection.ids == ["D", "B"])
        #expect(selection.targets(for: "B") == ["D", "B"])
        #expect(selection.targets(for: "A") == ["A"])
        selection.click("B", visible: ids, toggle: true, range: false)
        #expect(selection.ids == ["D"])
        selection.click("C", visible: ids, toggle: false, range: false)
        #expect(selection.ids == ["C"])
    }

    @Test func rangesUseDisplayedOrderAndFiltersNeverRestoreHiddenSelections() {
        let ids = ["D", "C", "A", "B"]
        var selection = OledLibrarySelection<String>()
        selection.click("A", visible: ids, toggle: false, range: false)
        selection.click("D", visible: ids, toggle: false, range: true)
        #expect(selection.ids == ["D", "C", "A"])
        selection.click("B", visible: ids, toggle: true, range: true)
        #expect(selection.ids == ids)
        #expect(selection.restricted(to: ["B", "D"]).ids == ["D", "B"])
        selection.retain(["C", "B"])
        selection.retain(Set(ids))
        #expect(selection.ids == ["C", "B"])
        selection.retain([])
        #expect(selection.ids.isEmpty)
    }

    @Test func selectAllAcceptsOnlyCurrentSearchResultsAndSupportsPairIDs() {
        var selection = OledLibrarySelection<UUID>()
        let rows = [UUID(), UUID(), UUID()]
        selection.selectAll(Array(rows.prefix(2)))
        #expect(selection.ids == [rows[0], rows[1]])
        selection.click(rows[2], visible: rows, toggle: false, range: true)
        #expect(selection.ids == rows)
        selection.selectAll([])
        #expect(selection.ids.isEmpty)
    }

    @Test func existingLibraryMatchesUniqueNamesAndSkipsAmbiguousOrExistingGroups() {
        let imported = [("19-FullMoon-B", "b"), ("19-fullmoon-a", "a"),
                        ("63-Keyboard-A ", "ka"), (" 63-Keyboard-b", "kb"),
                        ("copy-A", "x"), ("COPY-a", "y"), ("copy-B", "z"),
                        ("orphan-A", "unmatched"), ("same-A", "s"), ("same-B", "s")]
        let rows = OledMatrixSelection.librarySuggestions(imported, existing: [])
        #expect(rows.map(\.a) == ["a", "ka"])
        #expect(rows.map(\.b) == ["b", "kb"])
        let hiddenDuplicate = OledMatrixSelection.librarySuggestions(imported, existing: [], scope: ["x", "z"])
        #expect(hiddenDuplicate.isEmpty)
        let reverse = OledAssetPair(name: "chosen", a: "kb", b: "ka")
        #expect(OledMatrixSelection.librarySuggestions(imported, existing: [rows[0], reverse]).isEmpty)
        #expect(OledMatrixSelection.librarySuggestions(imported, existing: [], scope: ["a", "b", "ka"]).count == 1)
    }

    @Test func manualPairUsesNamesWhenClearAndClickOrderOtherwise() {
        let inferred = OledMatrixSelection.manualPair(("FullMoon-b", "1"), ("FullMoon-A", "2"))
        #expect(inferred.name == "FullMoon")
        #expect(inferred.a == "2" && inferred.b == "1")
        let mixed = OledMatrixSelection.manualPair(("Night-B", "b"), ("Companion", "a"))
        #expect(mixed.a == "a" && mixed.b == "b")
        let manual = OledMatrixSelection.manualPair(("Idle", "2"), ("Active", "1"))
        #expect(manual.a == "2" && manual.b == "1")
    }
}
