import Foundation
import KeyboardKit
import Testing

struct VgnAndBoundaryTemplateTests {
    private let registry = TemplateRegistry(
        overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    )

    @Test func nestedTemplatesLoadAndFitTheirLayouts() throws {
        let snapshot = try registry.load()
        #expect(snapshot.issues.isEmpty)
        let vgn = snapshot.templates(vendor: "VGN", formFactor: "98% 100-key ANSI", driver: "vgn.vhub.v1")
        let sims = snapshot.templates(driver: "sim.v1")
        #expect(Set(vgn.map(\.id)).isSuperset(of: ["vgn.v98pro-v4-1k.ansi", "vgn.v98pro-v4-8k.ansi"]))
        #expect(Set(sims.map(\.id)).isSuperset(of: ["sim.alice-dual-knob", "sim.qmk-8layer-mono", "sim.hall-effect-65"]))
        for template in vgn + sims where template.schema == 2 {
            try TemplateValidator.validate(template)
            let layout = template.layout
            let box = layout.boundingBox
            #expect(box.x >= 0 && box.y >= 0 && box.w > 0 && box.h > 0)
            #expect(box.x + box.w <= layout.width && box.y + box.h <= layout.height)
            #expect(try JSONDecoder().decode(KeyboardTemplate.self, from: JSONEncoder().encode(template)) == template)
        }
    }

    @Test func v98ANSIAndDisplay() throws {
        let templates = try registry.load().templates
        let board = try #require(templates.first { $0.id == "vgn.v98pro-v4-1k.ansi" })
        let dual = try #require(templates.first { $0.id == "vgn.v98pro-v4-8k.ansi" })
        #expect(dual.layout == board.layout)
        #expect(dual.oled == board.oled)
        let keys = board.layout.keys
        #expect(keys.count == 100)
        let mainRows = ["number", "upper", "home", "lower", "bottom"]
        #expect(mainRows.map { row in keys.filter { $0.group == row }.count } == [14, 14, 13, 12, 8])
        #expect(Set(keys.compactMap(\.ledId)).count == 100)
        // Until capture, matrix positions are logical (physical row/column),
        // and fwCode follows the keyboard usage, reserving 0x100 for Fn.
        #expect(Set(keys.compactMap(\.matrix)).count == 100)
        #expect(Set(keys.compactMap(\.fwCode)).count == 100)
        #expect(keys.allSatisfy { $0.fwCode == ($0.hidUsage ?? 0x100) })
        #expect(Set(keys.compactMap(\.macKeyCode)).count == 100)
        #expect(keys.allSatisfy { $0.group?.isEmpty == false })
        // The firmware-only Fn key has no standard keyboard-page HID usage.
        #expect(keys.filter { $0.hidUsage == nil }.map(\.id) == ["Fn"])
        #expect(keys.filter(\.fnReserved).map(\.id) == ["Fn"])
        #expect(Set(keys.compactMap(\.hidUsage)).count == 99)
        let functionRow = ["Escape"] + (1...12).map { "F\($0)" } + ["Delete", "Home", "PageUp", "PageDown"]
        #expect(keys.filter { $0.y == 0 }.map(\.id) == functionRow)
        let byID = Dictionary(uniqueKeysWithValues: keys.map { ($0.id, $0) })
        #expect(byID["KeyA"]?.hidUsage == 4 && byID["KeyA"]?.macKeyCode == 0)
        #expect(byID["ArrowDown"]?.x == byID["ArrowUp"]?.x)
        #expect(keys.filter { $0.group == "arrows" }.map(\.id) == ["ArrowUp", "ArrowLeft", "ArrowDown", "ArrowRight"])
        #expect(keys.filter { $0.group == "numpad" }.compactMap(\.hidUsage).sorted() == Array(0x53...0x63))
        #expect(byID["Numpad0"]?.w == 2 && byID["Numpad0"]?.macKeyCode == 82)
        #expect(byID["NumpadAdd"]?.h == 2 && byID["NumpadEnter"]?.h == 2)
        #expect(byID["NumpadEnter"]?.hidUsage == 0x58 && byID["NumpadEnter"]?.macKeyCode == 76)
        #expect(board.layout.knobs == [] && board.layout.resolvedKnobs.isEmpty)
        let screen = try #require(board.layout.oledRect)
        #expect(screen.y == 0 && screen.x + screen.w == board.layout.width)
        let display = try #require(board.oled)
        #expect(display.kind == .dotMatrix && display.pixelFormat == .rgb888)
        #expect(display.width == 7 && display.height == 7 && display.maxFrames == 60 && display.minFrameMs == 50)
        #expect(display.supportsNativePresets == true && display.nativePresets == 7)
        let presets = try #require(display.nativePresetInfo)
        #expect(presets.map(\.id) == Array(0...6))
        #expect(presets.map(\.title) == ["微笑", "开心", "酷", "闪电", "爱心", "音乐", "睡觉"])
        #expect(presets.allSatisfy { !$0.symbol.isEmpty && $0.subtitle?.isEmpty == false })
        #expect(display.slots.map(\.id) == ["emotion-a", "emotion-b"])
        #expect(Set(display.slots.map(\.page)).count == 2)
    }

    @Test(arguments: ["1k", "8k"])
    func v98VariantAndCapabilities(version: String) throws {
        let id = "vgn.v98pro-v4-\(version).ansi"
        let board = try #require(registry.load().templates.first { $0.id == id })
        #expect(board.schema == 2 && !board.capabilities.knob && board.capabilities.oledSlots)
        #expect(board.capabilities.firmwareKeymap && board.capabilities.onboardEffects && board.capabilities.perKeyDirect)
        let variant = version == "1k" ? "1k" : "dual8k"
        #expect(board.matches.map(\.link) == [.wired, .receiver])
        for rule in board.matches {
            #expect(rule.variantId == variant && rule.vid == 0xffff && rule.pid == 0xffff)
            let token = "__LUTHIER_PENDING_CAPTURE_VGN_V98PRO_V4_\(variant.uppercased())_\(rule.link.rawValue.uppercased())__"
            #expect(rule.productNameContains == [token])
            #expect(rule.endpoints.map(\.role) == [.command] && rule.pairedPid == nil)
            if rule.link == .receiver { #expect(rule.resolvedReceiverTopology == .dedicatedSingleDevice) }
        }
        let rates = try #require(board.capabilities.pollingRates)
        var expected: [Int] = [125, 250, 500, 1_000]
        if version != "1k" { expected += [2_000, 4_000, 8_000] }
        #expect(rates.map(\.hz) == expected)
        #expect(rates.allSatisfy { $0.supports(.wired) && $0.supports(.receiver) })
        let settings = try #require(board.dynamicSettings)
        #expect(Set(settings.map(\.id)).isSuperset(of: ["idleSleep", "powerSaving", "socdMode", "osMode"]))
        guard case let .picker(options) = settings.first(where: { $0.id == "pollingCode" })?.control,
              case let .slider(debounce) = settings.first(where: { $0.id == "debounceMs" })?.control else {
            Issue.record("Missing polling picker or debounce slider")
            return
        }
        #expect(options.compactMap(\.code) == rates.map { Int($0.code) })
        #expect(options.map(\.label) == expected.map { "\($0) Hz" })
        #expect(debounce.min == 1 && debounce.max == 16 && debounce.step == 1 && debounce.unit == "ms")
        let effects = try #require(board.dynamicEffects)
        #expect(effects.map(\.title) == ["常亮", "呼吸", "波浪", "跟随", "涟漪", "星光", "光谱循环", "霓虹", "音乐律动"])
        #expect(effects.allSatisfy { !$0.params.isEmpty } && Set(effects.map(\.id)).count == effects.count)
        let layers = try #require(board.firmwareLayers)
        #expect(layers.map(\.name) == ["基础层", "Fn层", "游戏层", "自定义层"])
        #expect(layers.map(\.index) == [0, 1, 2, 3])
        #expect(layers.filter(\.isFnSemantic).map(\.index) == [1])
        #expect(board.advancedKeys?.supportedModes == [.modTap, .rapidSelect, .dks, .toggle, .socd, .macro])
    }

    @Test func simulatedBoundaryFeatures() throws {
        let sims = try registry.load().templates(driver: "sim.v1")
        let alice = try #require(sims.first { $0.id == "sim.alice-dual-knob" })
        let qmk = try #require(sims.first { $0.id == "sim.qmk-8layer-mono" })
        let hall = try #require(sims.first { $0.id == "sim.hall-effect-65" })
        #expect([alice, qmk, hall].allSatisfy { $0.schema == 2 && $0.matches.isEmpty })
        let spaces = alice.layout.keys.filter { $0.shape == .spacebar }
        #expect(spaces.count == 2 && spaces.allSatisfy { $0.rx != nil && $0.ry != nil })
        #expect(spaces.contains { ($0.rotation ?? 0) < 0 } && spaces.contains { ($0.rotation ?? 0) > 0 })
        let knobs = alice.layout.resolvedKnobs
        #expect(alice.capabilities.knob && knobs.count == 2)
        #expect(Set(knobs.compactMap(\.name)).count == 2)
        #expect(Set(knobs.compactMap { $0.rect?.x }).count == 2)
        #expect(qmk.firmwareLayers?.map(\.index) == Array(0...7))
        let display = try #require(qmk.oled)
        #expect(display.kind == .oled && display.pixelFormat == .mono1Bit)
        #expect(display.width == 128 && display.height == 64 && qmk.capabilities.oledSlots)
        #expect(qmk.layout.keys.contains { $0.resolvedLedIds.count > 1 && $0.resolvedLedIds.allSatisfy { $0 > 255 } })
        #expect(hall.formFactor.contains("65%") && hall.capabilities.pollingRates?.last?.hz == 8_000)
        let modes = try #require(hall.advancedKeys?.supportedModes)
        #expect(modes.contains(.dks) && modes.contains(.socd))
        for id in ["actuationPoint", "rapidTrigger"] {
            let setting = try #require(hall.dynamicSettings?.first { $0.id == id })
            guard case let .slider(spec) = setting.control, case .double = setting.defaultValue else {
                Issue.record("Expected decimal slider for \(id)")
                continue
            }
            #expect(spec.min == 0.1 && spec.max == 4 && spec.step == 0.1 && spec.unit == "mm")
        }
    }
}
