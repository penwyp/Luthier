import Testing
@testable import LuthierApp

struct OledRotationRosterTests {
    @Test func searchMatchesAcrossBothNamesAndHandlesEmptyInput() {
        let names = ["56-03-Knead", "待机：56-Knead-A · 触发：Cat-Trigger-B"]
        #expect(OledRotationRosterFilter.matches("", names: names))
        #expect(OledRotationRosterFilter.matches("   Knead  CAT  ", names: names))
        #expect(!OledRotationRosterFilter.matches("Knead Umbrella", names: names))
        #expect(!OledRotationRosterFilter.matches("59", names: names))
    }

    @Test func bulkAddPreservesVisibleOrderAndSkipsExistingItems() {
        let source = ["01-Wake", "02-Pounce", "03-Knead", "04-Midnight", "03-Knead", "08-Umbrella"]
        let visible = source.filter { OledRotationRosterFilter.matches("nead", names: [$0]) }
        #expect(OledRotationRosterFilter.additions(visible, queued: []) == ["03-Knead"])
        #expect(OledRotationRosterFilter.additions(source, queued: ["02-Pounce", "04-Midnight"]) ==
                ["01-Wake", "03-Knead", "08-Umbrella"])
        #expect(OledRotationRosterFilter.additions(visible, queued: ["03-Knead"]).isEmpty)
    }
}
