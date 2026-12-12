import KeyboardKit
import Testing
@testable import LuthierApp

struct ColorPickerTests {
    @Test func hsbRoundTripsHueSectorsAndGrays() {
        let colors = [
            RGB(255, 0, 0), RGB(255, 255, 0), RGB(0, 255, 0),
            RGB(0, 255, 255), RGB(0, 0, 255), RGB(255, 0, 255),
        ]
        for (index, rgb) in colors.enumerated() {
            let color = HSBColor(rgb: rgb)
            #expect(color == HSBColor(hue: Double(index) / 6, saturation: 1, brightness: 1))
            #expect(color.rgb == rgb)
        }
        #expect(HSBColor(hue: 1, saturation: 1, brightness: 1).rgb == colors[0])
        for rgb in [RGB(0, 0, 0), RGB(127, 127, 127), RGB(255, 255, 255), RGB(211, 28, 108),
                    RGB(12, 146, 225), RGB(33, 166, 111), RGB(1, 0, 1)] {
            #expect(HSBColor(rgb: rgb).rgb == rgb)
        }
    }

    @Test func hexUsesSixDigitsAndAnOptionalHash() {
        let rgb = RGB(0, 10, 255)
        #expect(ColorHex.format(rgb) == "#000AFF")
        #expect(ColorHex.parse(" \n#000afF\t") == rgb)
        #expect(ColorHex.parse("000AFF") == rgb)
        #expect(ColorHex.parse("#000000") == RGB(0, 0, 0))
        #expect(ColorHex.parse("FFFFFF") == RGB(255, 255, 255))
        for invalid in ["", "#", "#FFF", "12345", "1234567", "#FF112233", "##FFFFFF", "ABC 12", "gg0011", "+12345"] {
            #expect(ColorHex.parse(invalid) == nil)
        }
    }
}
