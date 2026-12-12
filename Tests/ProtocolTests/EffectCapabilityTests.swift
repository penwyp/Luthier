import DriverASUSRog
import Foundation
import KeyboardKit
import LightingEngine
import Testing

struct EffectCapabilityTests {
    private func template() throws -> KeyboardTemplate {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return try #require(registry.load().templates.first { $0.driver == RogDevice.driverID })
    }

    @Test func descriptorsAndSpeedTablesAgreeWithPreview() throws {
        let template = try template()
        let policy = RogFramePolicy.make(template: template)
        let endpoint = try #require(template.matches.flatMap(\.endpoints).first { $0.role == .command })
        let names = ["Static/常亮", "Breathing/呼吸", "Color Cycle/色彩循环", "Reactive/按键响应", "Rainbow/彩虹",
                     "Ripple/涟漪", "Starry Night/星夜", "Quicksand/流沙", "Current/电流", "Raindrop/雨滴"]
        let speeds: [[UInt8]] = [[255,255,255], [42,30,15], [62,31,18], [22,15,8], [85,62,35],
                                 [120,100,80], [25,15,10], [20,15,12], [12,10,7], [27,20,14]]
        #expect(EffectKind.allCases.count == names.count)
        let key = try #require(template.layout.keys.first)
        let press = KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: 0)
        for (i, kind) in EffectKind.allCases.enumerated() {
            let d = kind.descriptor
            #expect(d.englishName + "/" + d.chineseName == names[i])
            #expect(d.hasSpeed == (i != 0))
            #expect(d.hasSingleColor == (i == 0))
            #expect(d.supportsColorMode == [1,3,6,8,9].contains(i))
            #expect(d.hasBackground == [6,8,9].contains(i))
            #expect(d.hasGradient == [4,5].contains(i))
            #expect(d.hasWidth == d.hasGradient)
            #expect(d.hasPalette == (i == 7))
            #expect(d.directionOptions == (i == 4 ? Array(0...8) : i == 7 ? [2,6] : []))
            var effect = LightingEffect(kind: kind, speedLevel: .normal)
            let normal = PerKeyShader.renderOnboard(effect, time: 0.3, layout: template.layout, events: [press])
            for (j, level) in EffectSpeed.allCases.enumerated() {
                effect.speedLevel = level
                let frames = try RogFrame.lighting(effect)
                #expect(frames[0][4] == speeds[i][j])
                for frame in frames { try policy.check(endpoint: endpoint, frame: frame) }
                let preview = PerKeyShader.renderOnboard(effect, time: 0.3 / [0.6, 1.0, 1.6][j],
                                                          layout: template.layout, events: [press])
                #expect(preview == normal)
            }
        }
    }

    @Test func explicitModesOverrideLegacyFieldsAndAllowBlack() throws {
        let color = RGB(21, 43, 65)
        var effect = LightingEffect(kind: .breathing, color: color, speed: 33, randomColor: true, dualColor: true)
        let legacy = try JSONDecoder().decode(LightingEffect.self, from: JSONEncoder().encode(effect))
        #expect(legacy.speedLevel == nil && legacy.colorMode == nil)
        #expect(try RogFrame.lighting(legacy)[0][4] == 33)
        for (mode, byte) in zip(EffectColorMode.allCases, [UInt8(0), 16, 1]) {
            effect.colorMode = mode
            let frame = try RogFrame.lighting(effect)[0]
            #expect(frame[6] == byte)
            #expect(Array(frame[9..<12]) == (mode == .random ? [0,0,0] : [21,43,65]))
            #expect(Array(frame[12..<15]) == (mode == .single ? [21,43,65] : [0,0,0]))
        }
        for kind in [EffectKind.starryNight, .current, .raindrop] {
            let frame = try RogFrame.lighting(.init(kind: kind, background: color, colorMode: .random))[0]
            #expect(Array(frame.suffix(3)) == [21,43,65])
        }
    }

    @Test func gradientChunksAndSandPaletteRespectBounds() throws {
        let stops = (0..<7).map { LightingStop(position: UInt8($0 * 16), color: RGB(UInt8($0), 1, 2)) }
        var effect = LightingEffect(kind: .rainbow, direction: 8, gradient: stops, gradientWidth: 2)
        let chunks = try RogFrame.lighting(effect)
        #expect(Array(chunks[0][7...9]) == [8,2,7])
        #expect(Array(chunks[1][4...7]) == [32,2,1,2])
        #expect(Array(chunks[2][4...7]) == [96,6,1,2])
        effect.kind = .ripple
        #expect(try RogFrame.lighting(effect)[0][7] == 255)
        effect.gradientWidth = 3
        #expect(throws: DeviceError.self) { try RogFrame.lighting(effect) }
        let colors = stops.prefix(6).map(\.color)
        for direction: UInt8 in [2,6] {
            let sand = try RogFrame.lighting(.init(kind: .quicksand, direction: direction, palette: colors))
            #expect(sand[0][7] == direction)
            #expect(Array(sand[0][9...17]) == [0,1,2,1,1,2,2,1,2])
            #expect(Array(sand[1][4...12]) == [3,1,2,4,1,2,5,1,2])
        }
        for direction: UInt8 in [0, 1, 4, 8] {
            #expect(throws: DeviceError.self) { try RogFrame.lighting(.init(kind: .quicksand, direction: direction)) }
        }
        let template = try template()
        let policy = RogFramePolicy.make(template: template)
        let endpoint = try #require(template.matches.flatMap(\.endpoints).first { $0.role == .command })
        for (offset, value) in [(3, UInt8(3)), (5, 101), (6, 2), (7, 9), (8, 3), (9, 8), (10, 101), (14, 0)] {
            var invalid = chunks[0]
            invalid[offset] = value
            #expect(throws: PolicyError.self) { try policy.check(endpoint: endpoint, frame: invalid) }
        }
        #expect(throws: DeviceError.self) { try RogFrame.lighting(.init(kind: .rainbow, direction: 9)) }
    }
}
