import Foundation
import KeyboardKit
import Testing

struct TemplateTests {
    @Test func bundledLayoutsAndMatches() throws {
        let templates = try isolatedRegistry().load().templates
        let ids = templates.map(\.id)
        #expect(ids == Set(ids).sorted())
        for template in templates { try TemplateValidator.validate(template) }

        let se = try #require(templates.first { $0.id == "asus.rog.azoth-extreme-se.ansi" })
        let extreme = try #require(templates.first { $0.id == "asus.rog.azoth-extreme.ansi" })
        let generic = try #require(templates.first { $0.id == "generic.mac.ansi" })
        let compact = try #require(templates.first { $0.id == "sim.generic-60" })
        #expect([se, extreme, generic, compact].map { $0.layout.keys.count } == [81, 81, 73, 61])
        #expect(se.layout.keys.filter { $0.y == 0 }.map(\.ledId) == [0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80, 88, 96])
        #expect(se.layout.keys.filter { $0.y == 5 }.map(\.ledId) == [5, 13, 21, 53, 85, 93, 101, 109, 117, 125])
        #expect(se.layout.keys.first(where: { $0.id == "KeyA" })?.fwCode == 31)
        #expect(se.layout.keys.first(where: { $0.id == "KeyA" })?.macKeyCode == 0)
        #expect(se.layout.oledRect == RectU(x: 13.75, y: 0, w: 2.25, h: 1))
        #expect(se.matches.map(\.pid) == [0x1cef, 0x1ace])
        #expect(se.matches[1].pairedPid == 0x1cf1)
        #expect(se.matches[0].endpoints.map(\.reportId) == [nil, 3])
        #expect(se.matches[1].endpoints.map(\.reportId) == [1, 2, 4])
        #expect(extreme.layout == se.layout)
        #expect(extreme.matches[0].pid == 0x1b3f)
        #expect(extreme.matches[1].pairedPid == 0x1b42)
        #expect(compact.oled == nil)
        #expect(compact.layout.knob == nil)
    }

    @Test func bundledOledPresets() throws {
        let templates = try isolatedRegistry().load().templates
        let expected: [OledPresetDescriptor] = [
            .init(id: 0, title: "ROG 标志", subtitle: "Logo", symbol: "flame.fill"),
            .init(id: 1, title: "城市", subtitle: "City", symbol: "building.2.fill"),
            .init(id: 2, title: "建筑", subtitle: "Architecture", symbol: "building.columns.fill"),
            .init(id: 3, title: "爆炸", subtitle: "Explosion", symbol: "burst.fill"),
            .init(id: 4, title: "城市烟火", subtitle: "Fireworks", symbol: "fireworks"),
            .init(id: 5, title: "ROG 闪耀", subtitle: "Shine", symbol: "sparkle"),
        ]
        for id in ["asus.rog.azoth-extreme.ansi", "asus.rog.azoth-extreme-se.ansi"] {
            let oled = try #require(templates.first(where: { $0.id == id })?.oled)
            #expect(oled.nativePresets == expected.count)
            #expect((0..<oled.nativePresets).map { oled.presetDescriptor(at: $0) } == expected)
        }
    }

    @Test func oledPresetsSupportLegacyAndPartialMetadata() throws {
        let legacy = """
        {"width":184,"height":97,"maxFrames":180,"minFrameMs":40,"nativePresets":6,"slots":[]}
        """
        var oled = try JSONDecoder().decode(OledSpec.self, from: Data(legacy.utf8))
        let fallback = OledPresetDescriptor(id: 0, title: "内置 #0", symbol: "display")
        #expect(oled.presetDescriptor(at: 0) == fallback)

        let preset = OledPresetDescriptor(id: 4, title: "城市烟火", symbol: "fireworks")
        oled.nativePresetInfo = [preset]
        #expect(oled.presetDescriptor(at: 4) == preset)
        #expect(oled.presetDescriptor(at: 0) == fallback)
    }

    @Test func rejectsInvalidKeysAndMatches() throws {
        let original = try #require(try isolatedRegistry().load().templates.first { $0.id == "asus.rog.azoth-extreme-se.ansi" })
        var template = original
        template.layout.keys[1].id = template.layout.keys[0].id
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(template) }
        template = original
        template.layout.keys[1].ledId = template.layout.keys[0].ledId
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(template) }
        template = original
        template.layout.keys[1].x = template.layout.keys[0].x
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(template) }
        template = original
        template.layout.keys[1].w = 0
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(template) }
        template = original
        template.matches[1].pairedPid = nil
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(template) }
        template = original
        template.matches[0].endpoints[0].reportId = 0
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(template) }

        let data = try JSONEncoder().encode(original)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var layout = try #require(json["layout"] as? [String: Any])
        var keys = try #require(layout["keys"] as? [[String: Any]])
        keys[0]["ledId"] = 256
        layout["keys"] = keys
        json["layout"] = layout
        let invalid = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(KeyboardTemplate.self, from: invalid) }
    }

    @Test(.timeLimit(.minutes(1))) func watchesOverrideChangesAndFallsBackOnRemoval() async throws {
        let registry = isolatedRegistry()
        let directory = registry.overrideDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("override.json")
        var updates = registry.updates(every: .milliseconds(50)).makeAsyncIterator()
        let initial = try #require(try await updates.next())
        var override = try #require(initial.templates.first)
        override.model = "Test override"
        try JSONEncoder().encode(override).write(to: url, options: .atomic)
        let changed = try #require(try await updates.next())
        #expect(changed.templates.first?.model == "Test override")
        try Data("{}".utf8).write(to: url, options: .atomic)
        let invalid = try #require(try await updates.next())
        #expect(invalid.issues.count == 1)
        #expect(invalid.templates == initial.templates)
        try FileManager.default.removeItem(at: url)
        #expect(try await updates.next() == initial)
    }

    private func isolatedRegistry() -> TemplateRegistry {
        TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
}
