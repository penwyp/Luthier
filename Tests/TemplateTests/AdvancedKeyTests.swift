import Foundation
import KeyboardKit
import Testing

struct AdvancedKeyTests {
    @Test func layerNamesLegacyMappingsAndExtendedActionsRoundTrip() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let names = ["base", "fn", "layer2", "layer3", "layer4", "layer5", "layer6", "layer7"]
        for (index, name) in names.enumerated() {
            let data = try encoder.encode(name)
            let layer = KeyLayer.layer(UInt8(index))
            #expect(try decoder.decode(KeyLayer.self, from: data) == layer)
            #expect(try encoder.encode(layer) == data)
        }
        #expect(throws: DecodingError.self) { try decoder.decode(KeyLayer.self, from: Data(#""layer8""#.utf8)) }
        let old = #"[{"keyID":"A","layer":"base","action":0},{"keyID":"B","layer":"fn","action":0}]"#
        let decoded = try decoder.decode([FirmwareMapping].self, from: Data(old.utf8))
        #expect(decoded.map(\.action) == [.disabled, .restoreDefault])
        let actions: [FirmwareAction] = [
            .key(5), .restoreDefault, .disabled, .consumer(7), .transparent, .layerSwitch(.momentary, targetLayer: 7),
            .modTap(tapUsage: 10, holdUsage: 11, termMs: 100), .dks(.init(down1: 1, down2: 2, up1: 3, up2: 4)),
            .toggle(usage: 20), .socd(.init(partnerKeyID: "D", resolution: .lastInputPriority)),
            .rapidSelect(partnerKeyID: "A"), .macro(id: "m", name: "Test"),
        ]
        #expect(try decoder.decode([FirmwareAction].self, from: encoder.encode(actions)) == actions)
    }
}
