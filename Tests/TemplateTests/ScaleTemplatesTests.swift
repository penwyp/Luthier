import Foundation
import KeyboardKit
import Testing

struct ScaleTemplatesTests {
    @Test func loads120SchemaV2TemplatesAndIsolatesTwoBrokenFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = TemplateRegistry(overrideDirectory: root)
        let bundled = try registry.load().templates
        func board(_ id: String) throws -> KeyboardTemplate {
            try #require(bundled.first { $0.id == id })
        }
        let compact = try board("sim.generic-60")
        let azoth = try board("asus.rog.azoth-extreme.ansi")
        let v98 = try board("vgn.v98pro-v4-1k.ansi")
        let mono = try board("sim.qmk-8layer-mono")
        let layouts: [(String, KeyboardLayout)] = [
            ("60%", compact.layout), ("65%", try board("sim.hall-effect-65").layout),
            ("75%", azoth.layout), ("80%", expanded(v98.layout, numpad: false)),
            ("98%", v98.layout), ("100%", expanded(v98.layout, numpad: true)),
            ("Alice", try board("sim.alice-dual-knob").layout),
        ]
        let displays = [azoth.oled, v98.oled, mono.oled, nil]
        let modes: [AdvancedKeyCapability?] = [
            nil, .init(supportedModes: [.modTap, .macro]), .init(supportedModes: [.dks, .socd]),
        ]
        let encoder = JSONEncoder()
        var expected = [KeyboardTemplate]()
        for brand in 0..<10 {
            let vendor = "Brand\(brand)"
            let directory = root.appendingPathComponent(vendor)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Each brand covers every display and knob-count pairing.
            for variant in 0..<12 {
                var template = compact
                template.schema = 2
                template.id = "scale.\(brand).\(variant)"
                template.vendor = vendor
                template.model = "Series \(variant)"
                (template.formFactor, template.layout) = layouts[(brand * 12 + variant) % layouts.count]
                template.oled = displays[variant % displays.count]
                template.advancedKeys = modes[(brand + variant) % modes.count]
                let y = template.layout.height
                template.layout.height += 1
                template.layout.oledRect = template.oled == nil ? nil : RectU(x: 0, y: y, w: 3, h: 1)
                template.layout.knob = nil
                template.layout.knobs = (0..<(variant % 3)).map { i in
                    KnobDescriptor(id: "dial\(i)", rect: .init(x: 4 + Double(i), y: y, w: 1, h: 1), kind: .encoderPress)
                }
                template.capabilities.knob = !template.layout.resolvedKnobs.isEmpty
                template.capabilities.oledSlots = template.oled != nil
                try encoder.encode(template).write(to: directory.appendingPathComponent("\(variant).json"))
                expected.append(template)
            }
        }

        try Data("{".utf8).write(to: root.appendingPathComponent("Brand0/truncated.json"))
        var broken = expected[0]
        broken.id = "scale.invalid"
        broken.layout.keys.append(broken.layout.keys[0])
        try encoder.encode(broken).write(to: root.appendingPathComponent("Brand5/duplicate-key.json"))

        let start = ContinuousClock.now
        let snapshot = try registry.load()
        let elapsed = start.duration(to: .now)
        #expect(elapsed < .seconds(3))
        #expect(snapshot.issues.count == 2)
        #expect(snapshot.issues.contains { $0.hasPrefix("Brand0/truncated.json:") })
        #expect(snapshot.issues.contains { $0.hasPrefix("Brand5/duplicate-key.json:") && $0.contains("duplicate key ID") })
        let loaded = snapshot.templates.filter { $0.id.hasPrefix("scale.") }
        #expect(loaded.count == 120)
        #expect(loaded == expected.sorted { $0.id < $1.id })
        #expect(snapshot.templates.count == bundled.count + 120)
    }

    // Expand the compact 98% navigation section into a 3×3 block for 87- and 104-key boards.
    private func expanded(_ source: KeyboardLayout, numpad: Bool) -> KeyboardLayout {
        var keys = source.keys.filter { $0.group != "navigation" && (numpad || $0.group != "numpad") }
        for i in keys.indices where keys[i].group == "numpad" { keys[i].x += 2.25 }
        let navigation = ["PrintScreen", "ScrollLock", "Pause", "Insert", "Home", "PageUp", "Delete", "End", "PageDown"]
        for (i, id) in navigation.enumerated() {
            keys.append(.init(id: id, label: id, x: 15.25 + Double(i % 3), y: Double(i / 3),
                              group: "navigation", ledIds: [UInt16(512 + i)]))
        }
        return KeyboardLayout(width: numpad ? 22.75 : 18.25, height: source.height, keys: keys)
    }
}
