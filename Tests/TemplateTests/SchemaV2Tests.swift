import Foundation
import KeyboardKit
import Testing

struct SchemaV2Tests {
    private let registry = TemplateRegistry(
        overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    )

    private func template() throws -> KeyboardTemplate {
        try #require(registry.load().templates.first { $0.id == "asus.rog.azoth-extreme.ansi" })
    }

    @Test func legacyDefaultsAndWideLEDs() throws {
        var board = try template()
        #expect(board.layout.keys[0].resolvedLedIds == [0])
        #expect(board.layout.resolvedKnobs.first == board.layout.knob)
        #expect(board.matches[0].endpoints[0].reportType == .output)
        #expect(board.matches[1].resolvedReceiverTopology == .sharedMultiDevice)
        #expect(board.oled?.kind == .oled)
        #expect(board.oled?.pixelFormat == .rgb565)

        board.schema = 2
        board.layout.keys = [
            .init(id: "A", label: "A", x: 0, y: 0, ledId: 3, ledIds: [256, 65_535], matrix: .init(row: 0, col: 0)),
            .init(id: "B", label: "B", x: 1, y: 0, ledId: 3),
        ]
        try TemplateValidator.validate(board)
        #expect(board.layout.keys[0].resolvedLedIds == [256, 65_535])
        #expect(try JSONDecoder().decode(KeyboardTemplate.self, from: JSONEncoder().encode(board)) == board)
        board.layout.keys[1].ledIds = [256]
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.layout.keys[0].ledIds = []
        board.layout.keys[1].ledIds = []
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
    }

    @Test func rotatedKeysAndMultipleKnobs() throws {
        var board = try template()
        board.schema = 2
        board.layout = KeyboardLayout(
            width: 6, height: 4, oledRect: .init(x: 3, y: 3, w: 1, h: 1), knob: board.layout.knob,
            keys: [
                .init(id: "A", label: "A", x: 1, y: 1, ledId: 0, rotation: 45, rx: 1, ry: 1),
                .init(id: "B", label: "B", x: 2, y: 1, ledId: 1, rotation: 45, rx: 1, ry: 1),
            ],
            knobs: [
                .init(id: "top", rect: .init(x: 3, y: 0, w: 1, h: 1), kind: .encoderPress),
                .init(id: "right", rect: .init(x: 5, y: 1, w: 1, h: 1), kind: .roller),
            ]
        )
        try TemplateValidator.validate(board)
        #expect(try JSONDecoder().decode(KeyboardTemplate.self, from: JSONEncoder().encode(board)) == board)
        #expect(board.layout.resolvedKnobs.map(\.id) == ["top", "right"])
        let box = board.layout.boundingBox
        #expect(abs(box.x - (1 - sqrt(0.5))) < 1e-9)
        #expect(box.y == 0 && box.h == 4)
        #expect(abs(box.x + box.w - 6) < 1e-9)
        board.layout.knobs?[1].rect = .init(x: 3, y: 0.5, w: 1, h: 1)
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.layout.knobs = []
        #expect(board.layout.resolvedKnobs.isEmpty)
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
    }

    @Test func dedicatedReceiverAndMatchVariants() throws {
        var board = try template()
        board.schema = 2
        let endpoint = EndpointDescriptor(role: .command, usagePage: 0xff00, usage: 1, reportId: nil, reportSize: 64,
                                          reportType: .feature, inputReportSize: 32, featureReportSize: 64, interfaceNumber: 2)
        let receiver = DeviceMatchRule(link: .receiver, vid: 1, pid: 2, endpoints: [endpoint],
                                       receiverTopology: .dedicatedSingleDevice, variantId: "1k")
        board.matches = [receiver]
        try TemplateValidator.validate(board)
        board.matches[0].receiverTopology = .sharedMultiDevice
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.matches = [receiver, receiver]
        board.matches[1].variantId = "8k"
        try TemplateValidator.validate(board)
        board.matches[1].variantId = "1k"
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.matches[1].productNameContains = ["Pro"]
        try TemplateValidator.validate(board)
        #expect(try JSONDecoder().decode(KeyboardTemplate.self, from: JSONEncoder().encode(board)) == board)
    }

    @Test func displayAndLayerLimits() throws {
        var board = try template()
        board.schema = 2
        let json = """
        {"width":7,"height":7,"maxFrames":600,"minFrameMs":10,"kind":"dotMatrix","pixelFormat":"rgb888",
         "slots":[{"id":"a"},{"id":"b","protocolMeta":{"bank":2}}],
         "spectrum":{"barCount":7,"styles":[4],"layouts":[0],"defaultStyle":4}}
        """
        board.oled = try JSONDecoder().decode(DisplaySpec.self, from: Data(json.utf8))
        #expect(board.oled?.slots[0].opcode == 0 && board.oled?.slots[0].page == 0)
        #expect(board.oled?.slots[1].protocolMeta?["bank"] == 2)
        board.firmwareLayers = [.init(id: "base", index: 0, name: "Base"), .init(id: "last", index: 7, name: "Last")]
        try TemplateValidator.validate(board)
        board.firmwareLayers?[1].index = 8
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.firmwareLayers?[1].index = 0
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.firmwareLayers = nil
        board.oled?.spectrum?.defaultStyle = 5
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
        board.oled?.spectrum = nil
        board.oled?.slots[1].id = "a"
        #expect(throws: TemplateError.self) { try TemplateValidator.validate(board) }
    }

    @Test func recursiveOverridesAreSortedAndIndexed() throws {
        var board = try template()
        board.schema = 2
        board.vendor = "Example"
        let root = registry.overrideDirectory
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["b/a.json", "a/deep/z.JSON", ".hidden/ignored.json", "a/.ignored.json"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            board.model = path
            try JSONEncoder().encode(board).write(to: file)
        }
        let snapshot = try registry.load()
        #expect(snapshot.issues.count == 1)
        #expect(snapshot.issues.first?.hasPrefix("b/a.json:") == true)
        let selected = snapshot.templates(vendor: "Example", formFactor: board.formFactor, driver: board.driver)
        #expect(selected.map(\.model) == ["a/deep/z.JSON"])
        #expect(snapshot.byVendor[board.vendor] == selected)
        #expect(snapshot.templates(driver: "unknown").isEmpty)
    }
}
