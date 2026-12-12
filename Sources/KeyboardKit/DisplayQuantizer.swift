/// Converts row-major RGBA into preview pixels representable by a display.
/// Packing, byte order and row/column traversal belong to the device driver.
public enum DisplayQuantizer {
    static func validate(_ rgba: [UInt8], width: Int, height: Int) throws {
        guard width > 0, height > 0, width <= Int.max / 4 / height, rgba.count == width * height * 4 else {
            throw DeviceError.invalidArgument("OLED RGBA dimensions")
        }
    }

    public static func pixels(_ rgba: [UInt8], width: Int, height: Int, recipe: OledRecipe = .init(),
                              format: DisplayPixelFormat = .rgb565, monoThreshold: UInt8 = 128) throws -> [UInt8] {
        try validate(rgba, width: width, height: height)
        try Task.checkCancellation()
        let brightness = recipe.brightness.isFinite ? min(1.5, max(0.5, recipe.brightness)) : 1
        let contrast = recipe.contrast.isFinite ? min(1.6, max(0.6, recipe.contrast)) : 1
        if format == .rgb888, brightness == 1, contrast == 1 { return rgba }
        let lut = (0..<256).map { min(255, max(0, ((Double($0) - 127.5) * contrast + 127.5) * brightness)) }
        if format == .rgb888 {
            var result = rgba
            for i in stride(from: 0, to: rgba.count, by: 4) {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                for channel in 0..<3 { result[i + channel] = UInt8(lut[Int(rgba[i + channel])]) }
            }
            return result
        }

        var result = [UInt8](repeating: 255, count: rgba.count)
        if format == .rgb565, !recipe.dither {
            // Bit expansion round-trips through the RGB565 wire encoder without a second quantization.
            for i in stride(from: 0, to: rgba.count, by: 4) {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let alpha = Double(rgba[i + 3]) / 255
                let r = UInt8(lut[Int(rgba[i])] * alpha) >> 3
                let g = UInt8(lut[Int(rgba[i + 1])] * alpha) >> 2
                let b = UInt8(lut[Int(rgba[i + 2])] * alpha) >> 3
                result[i] = (r << 3) | (r >> 2)
                result[i + 1] = (g << 2) | (g >> 4)
                result[i + 2] = (b << 3) | (b >> 2)
            }
            return result
        }

        // Floyd–Steinberg uses one error channel for luminance or three for RGB.
        let mono = format == .mono1Bit
        let channels = mono ? 1 : 3
        var current = [Double](repeating: 0, count: (width + 2) * channels)
        var next = [Double](repeating: 0, count: current.count)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let pixel = (y * width + x) * 4
                let alpha = Double(rgba[pixel + 3]) / 255
                for channel in 0..<channels {
                    let errorIndex = (x + 1) * channels + channel
                    let adjusted: Double
                    if mono {
                        let red = lut[Int(rgba[pixel])]
                        let green = lut[Int(rgba[pixel + 1])]
                        let blue = lut[Int(rgba[pixel + 2])]
                        adjusted = (299 * red + 587 * green + 114 * blue) / 1_000 * alpha
                    } else {
                        adjusted = lut[Int(rgba[pixel + channel])] * alpha
                    }
                    let value = min(255, max(0, adjusted + current[errorIndex]))
                    let expanded: Int
                    if mono {
                        expanded = value >= Double(monoThreshold) ? 255 : 0
                        result[pixel + 1] = UInt8(expanded)
                        result[pixel + 2] = UInt8(expanded)
                    } else {
                        let bits = channel == 1 ? 6 : 5
                        let maximum = (1 << bits) - 1
                        let bin = Int((value * Double(maximum) / 255).rounded())
                        expanded = (bin << (8 - bits)) | (bin >> (2 * bits - 8))
                    }
                    result[pixel + channel] = UInt8(expanded)
                    guard recipe.dither else { continue }
                    let error = (value - Double(expanded)) / 16
                    current[errorIndex + channels] += 7 * error
                    next[errorIndex - channels] += 3 * error
                    next[errorIndex] += 5 * error
                    next[errorIndex + channels] += error
                }
            }
            swap(&current, &next)
            next.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
        return result
    }
}
