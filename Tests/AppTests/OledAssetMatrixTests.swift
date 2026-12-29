import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

struct FixedRotationRNG: RandomNumberGenerator {
    let value: UInt64
    mutating func next() -> UInt64 { value }
}

@MainActor
struct OledAssetMatrixTests {
    @Test func automaticDrawsCanRepeatAndManualDrawsSkipOnlyCurrent() throws {
        let json = Data(#"{"scope":"a","random":true,"minutes":5}"#.utf8)
        let legacy = try JSONDecoder().decode(OledMatrixRotationSettings.self, from: json)
        #expect(legacy == .init(scope: .a, random: true))
        for count in [2, 3] {
            let items = Array(0..<count)
            let choices = items.map { OledRotationChoice.standby(String($0)) }
            for index in items {
                // Sample the midpoint of each equal interval in the generator's range.
                var rng = FixedRotationRNG(value: (UInt64.max / UInt64(2 * count)) * UInt64(2 * index + 1))
                let draw = TrueRandomPicker.pick(from: items, currentIndex: index, random: true,
                                                 avoidCurrent: false, using: &rng)
                #expect(draw == index)
                for avoid in [false, true] {
                    let next = OledRotationChoice.choose(choices, slots: ("A", "B"), current: ["A": String(index)],
                                                         random: true, avoidCurrent: avoid, using: &rng)
                    #expect(avoid ? next != choices[index] : next == choices[index])
                }
            }
        }
    }

    @Test func visibleRotationPlanUsesRunningSnapshotAndExplainsBlockedStart() throws {
        let draft = OledMatrixRotationSettings(scope: .a, random: true, minutes: 15)
        let active = OledMatrixRotationSettings(scope: .pair, random: false, minutes: 10)
        #expect(OledMatrixRotationSettings.visible(draft: draft, running: nil) == draft)
        #expect(OledMatrixRotationSettings.visible(draft: draft, running: active) == active)
        let saved = try JSONEncoder().encode(["demo": draft])
        let decoded = try JSONDecoder().decode([String: OledMatrixRotationSettings].self, from: saved)
        #expect(decoded["demo"] == draft)
        #expect(OledMatrixRotationSettings.timerBlocker(candidateCount: 0, canWrite: true) != nil)
        #expect(OledMatrixRotationSettings.timerBlocker(candidateCount: 1, canWrite: true)?.contains("再加一项") == true)
        #expect(OledMatrixRotationSettings.timerBlocker(candidateCount: 2, canWrite: false) != nil)
        #expect(OledMatrixRotationSettings.timerBlocker(candidateCount: 2, canWrite: true) == nil)
    }

    @Test func pairsOnlyUniqueSidesInEachFolder() {
        let rows = OledMatrixSelection.suggestions([
            ("02-A", "a", "/one"), ("02-b", "b", "/one"),
            ("02-A", "otherA", "/two"), ("02-B", "otherB", "/two"),
            ("03-A", "x", "/one"), ("03-A", "y", "/one"), ("03-B", "z", "/one"),
            ("04-A", "orphanA", "/one"), ("04-B", "orphanB", "/two"),
            ("05-A preview", "preview", "/one"), ("05-B", "single", "/one")
        ])
        #expect(rows.map(\.name) == ["02", "02"])
        #expect(rows.map(\.a) == ["a", "otherA"])
        #expect(rows.map(\.b) == ["b", "otherB"])
        #expect(rows[0].remapping(["a": "retained"]).a == "retained")
        #expect(rows[0].remapping(["a": "retained"]).id == rows[0].id)
    }

    @Test func queueTraversalUsesOnlyPlayableDistinctClipsAndAcknowledgedPosition() {
        let slots = (a: "A", b: "B")
        let first = OledAssetPair(name: "one", a: "a1", b: "b1")
        let second = OledAssetPair(name: "two", a: "a1", b: "b2")
        let third = OledAssetPair(name: "three", a: "a2", b: "b2")
        let rows = [first, second, third, .init(name: "copy", a: "a1", b: "b1")]
        let eligible: Set<String> = ["a1", "a2", "b1", "b2", "unpaired"]
        let pairs = OledRotationChoice.pairs(rows, eligible: eligible)
        #expect(pairs == [.pair(first), .pair(second), .pair(third)])
        #expect(OledRotationChoice.pairs(rows, eligible: ["a1", "b1"]) == [.pair(first)])
        let queue = OledRotationChoice.clips(["a2", "unpaired", "a2", "missing"], scope: .a, eligible: eligible)
        #expect(queue == [.standby("a2"), .standby("unpaired")])
        #expect(OledRotationChoice.clips(["b2", "b1"], scope: .b, eligible: eligible) == [.trigger("b2"), .trigger("b1")])
        var rng = SystemRandomNumberGenerator()
        func choose(_ choices: [OledRotationChoice], _ current: [String: String], random: Bool = false) -> OledRotationChoice? {
            OledRotationChoice.choose(choices, slots: slots, current: current, random: random, avoidCurrent: true, using: &rng)
        }
        #expect(choose([], [:]) == nil)
        #expect(choose(pairs, [:]) == .pair(first))
        #expect(choose(pairs, ["A": "a1", "B": "b1"]) == .pair(second))
        #expect(choose(pairs, ["A": "a2", "B": "b2"]) == .pair(first))
        #expect(choose(queue, ["A": "a2"], random: true) == .standby("unpaired"))
        #expect(choose(queue, ["A": "unpaired"], random: true) == .standby("a2"))
        for _ in 0..<32 {
            let draw = choose(pairs, ["A": "a1", "B": "b2"], random: true)
            #expect(draw == .pair(first) || draw == .pair(third))
        }
    }

    @Test func pairRosterResolvesOnlyExplicitIDsInQueueOrder() throws {
        let one = OledAssetPair(name: "One", a: "idle1", b: "active1")
        let two = OledAssetPair(name: "Two", a: "idle2", b: "active2")
        let three = OledAssetPair(name: "Unselected", a: "idle3", b: "active3")
        let library = [one, two, three]
        let ids = [two.id, UUID(), one.id, two.id]
        #expect(OledPairQueue.resolve([], in: library).isEmpty)
        #expect(OledPairQueue.resolve(ids, in: library) == [two, one])
        #expect(OledPairQueue.resolve(ids, in: [three, two]) == [two])

        let saved = try JSONEncoder().encode(["device": ids])
        let restored = try JSONDecoder().decode([String: [UUID]].self, from: saved)
        #expect(OledPairQueue.resolve(restored["device"] ?? [], in: library) == [two, one])
        let repaired = two.remapping(["idle2": "retained"])
        #expect(OledPairQueue.resolve(ids, in: [repaired, one]) == [repaired, one])

        var repeated = ["first", "same", "middle", "same"]
        #expect(OledQueueOrder.move(&repeated, at: 3, by: -3))
        #expect(repeated == ["same", "first", "same", "middle"])
        #expect(!OledQueueOrder.move(&repeated, at: 0, by: -1))
        #expect(!OledQueueOrder.move(&repeated, at: 1, by: Int.max))
        #expect(repeated == ["same", "first", "same", "middle"])
    }

    @Test func appliesAndRotatesSlotContentWithoutChangingOtherColumn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "Matrix.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let template = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.id == "asus.rog.azoth-extreme-se.ansi"
        })
        let device = try SimulatedDevice(template: template, uploadStepDelay: .zero)
        let library = OledAssetRepository(directory: root)
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: library)
        studio.demo = true
        studio.choices = [.init(id: UUID(), device: device)]
        studio.selection = studio.choices.first?.id
        studio.assets = OledAssetRepository.builtIns
        defer { studio.statusTask?.cancel(); studio.stopMatrixRotation() }

        let a = studio.assets[0], b = studio.assets[1], other = studio.assets[2]
        let first = OledAssetPair(name: "First", a: a.id, b: b.id)
        let second = OledAssetPair(name: "Second", a: other.id, b: a.id)
        #expect(studio.addMatrixPairs([first, second, first]) == 2)
        let availability = studio.matrixEligibleAssets([a.id, b.id, other.id, "missing"])
        #expect(availability == [a.id, b.id, other.id])
        let broken = OledAssetPair(name: "Broken", a: a.id, b: "missing")
        #expect(OledMatrixScope.a.includes(broken, in: availability))
        #expect(!OledMatrixScope.b.includes(broken, in: availability))
        #expect(!OledMatrixScope.pair.includes(broken, in: availability))
        studio.applyMatrixPair(first, scope: .pair)
        await studio.matrixRotationTask?.value
        let initial = await device.snapshot()
        #expect(initial.oledSlots["A"]?.receipt == a.receipt)
        #expect(initial.oledSlots["B"]?.receipt == b.receipt)
        #expect(studio.matrixLastRow[.pair] == first.id)
        #expect(studio.oledSlotPresentation("A") == .synced)
        #expect(studio.oledSlotPresentation("B") == .synced)
        #expect(studio.oledSlotAssetName("A") == a.name)

        studio.applyMatrixPair(second, scope: .a)
        await studio.matrixRotationTask?.value
        let changed = await device.snapshot()
        #expect(changed.oledSlots["A"]?.receipt == other.receipt)
        #expect(changed.oledSlots["B"] == initial.oledSlots["B"])
        #expect(changed.flashSaves == initial.flashSaves)

        let missing = OledAssetPair(name: "Missing", a: a.id, b: "deleted")
        studio.applyMatrixPair(missing, scope: .pair)
        await studio.matrixRotationTask?.value
        #expect(await device.snapshot().oledSlots == changed.oledSlots)
        #expect(studio.matrixLastRow[.pair] == first.id)
        // Simulate the recovery marker persisted by a partial upload; A's receipt remains valid.
        studio.mirror?.interruptedOledSlots = ["B"]
        #expect(studio.oledSlotPresentation("A") == .synced)
        #expect(studio.oledSlotPresentation("B") == .interrupted)
        #expect(!studio.oledSlotPresentation("B").allowsDisplaySelection)
        #expect(studio.oledSlotPresentation("A").allowsDisplaySelection)
        let restored = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: library)
        #expect(restored.oledAssetPairs == [first, second])
        #expect(!restored.matrixRotating)
    }
}
