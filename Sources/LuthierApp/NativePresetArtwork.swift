import KeyboardKit
import SwiftUI

struct NativePresetArtwork: View {
    let preset: OledPresetDescriptor
    var large = false
    var animating: Bool = true

    var body: some View {
        let interval = large ? 1.0 / 15 : 1.0 / 10
        TimelineView(.animation(minimumInterval: interval, paused: !animating)) { timeline in
            // Keep a representative pose when motion is disabled, even on the first render.
            let time = animating ? timeline.date.timeIntervalSinceReferenceDate : 1.4
            Canvas(opaque: true) { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                let pitch = min(size.width / CGFloat(PresetPixels.width + 2), size.height / CGFloat(PresetPixels.height + 2))
                guard pitch > 0 else { return }
                let frame = PresetPixels(id: preset.id, time: time)
                frame.draw(in: &context, size: size, pitch: pitch)
            }
        }
        .accessibilityHidden(true)
    }
}

// Rasterize at one sample per diode. The same bitmap drives both the sharp
// foreground and the soft bloom, independent of screen size and backing scale.
private struct PresetPixels {
    static let width = 46
    static let height = 24
    private typealias Ink = SIMD3<Double>
    private let cyan = Ink(44, 229, 255)
    private let blue = Ink(28, 93, 255)
    private let purple = Ink(139, 58, 255)
    private let pink = Ink(255, 32, 112)
    private let amber = Ink(255, 148, 28)
    private let white = Ink(255, 252, 246)
    private let time: Double
    private var pixels = Array(repeating: Ink(4, 7, 14), count: width * height)

    init(id: Int, time: Double) {
        self.time = time
        switch id % 6 {
        case 0: crest()
        case 1: city()
        case 2: monolith()
        case 3: plasma()
        case 4: fireworks()
        default: crystal()
        }
    }

    func draw(in context: inout GraphicsContext, size: CGSize, pitch: CGFloat) {
        let rgba = pixels.map { color in
            SIMD4<UInt8>(UInt8(clamping: Int(color.x)), UInt8(clamping: Int(color.y)),
                         UInt8(clamping: Int(color.z)), 255)
        }
        let bytes = rgba.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let bitmap = CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: Self.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return }
        let image = Image(decorative: bitmap, scale: 1).interpolation(.none)
        let width = CGFloat(Self.width) * pitch, height = CGFloat(Self.height) * pitch
        context.translateBy(x: (size.width - width) / 2, y: (size.height - height) / 2)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)
        context.drawLayer { glow in
            glow.blendMode = .plusLighter
            glow.opacity = 0.34
            glow.addFilter(.blur(radius: pitch))
            glow.draw(image, in: bounds)
        }
        var grid = Path()
        for x in 0...Self.width {
            grid.move(to: CGPoint(x: CGFloat(x) * pitch, y: 0))
            grid.addLine(to: CGPoint(x: CGFloat(x) * pitch, y: height))
        }
        for y in 0...Self.height {
            grid.move(to: CGPoint(x: 0, y: CGFloat(y) * pitch))
            grid.addLine(to: CGPoint(x: width, y: CGFloat(y) * pitch))
        }
        context.stroke(grid, with: .color(.black.opacity(0.82)), lineWidth: pitch * 0.14)
    }

    private func phase(_ period: Double, offset: Double = 0) -> Double {
        (time / period + offset).truncatingRemainder(dividingBy: 1)
    }

    private mutating func light(_ x: Int, _ y: Int, _ color: Ink) {
        guard (0..<Self.width).contains(x), (0..<Self.height).contains(y) else { return }
        pixels[y * Self.width + x] += color
    }

    private mutating func star(_ x: Int, _ y: Int, _ color: Ink) {
        let power = 0.52 + 0.48 * sin(time * 3.7 + Double(x + y * 3))
        light(x, y, color * power)
        for d in [-1, 1] {
            light(x + d, y, color * max(0, power - 0.62))
            light(x, y + d, color * max(0, power - 0.52))
        }
    }

    private mutating func crest() {
        let pulse = 0.82 + 0.18 * sin(time * 3.5)
        let sweep = phase(2.8) * 64 - 9
        for y in 2...21 {
            for x in 3...42 {
                let span = abs(Double(x) - 22.5)
                let depth = Double(y) + span * 0.48
                let wing = depth >= 12 && depth < min(16.5, 33 - span)
                let stripe = span < 12 && depth >= 18 && depth < 20.5
                let core = span + abs(Double(y - 7)) * 0.85 < 3.2
                guard wing || stripe || core else { continue }
                let edge = depth < 13 || core
                let color = stripe ? purple : pink + (edge ? amber * 0.47 : .zero)
                let laser = max(0, 1 - abs(Double(x) + Double(y - 12) * 0.64 - sweep) / 3)
                light(x, y, color * pulse + white * laser)
            }
        }
        for (x, y) in [(4, 3), (39, 4), (10, 14), (33, 16), (23, 3)] { star(x, y, white) }
    }

    private mutating func city() {
        // Two independently scrolling rows of towers, with a neon street below.
        for x in 0..<Self.width {
            let far = (x + Int(time * 2)) / 4
            let near = x + Int(time * 5)
            let tower = near / 6, column = near % 6
            let roof = 7 + (tower * 17 + 3) % 9
            for y in 0..<19 {
                if y >= roof && column != 5 {
                    if column == 0 { light(x, y, purple * 0.44) }
                    if y == roof { light(x, y, (tower.isMultiple(of: 2) ? cyan : pink) * 0.78) }
                    if column.isMultiple(of: 2) && column > 0 && (y - roof).isMultiple(of: 2) && y > roof {
                        let power = 0.46 + 0.44 * sin(Double(near * 3 + y * 5) + time * 2.4)
                        light(x, y, (tower.isMultiple(of: 3) ? amber : cyan) * power)
                    }
                } else if y >= 4 + (far * 7) % 9 {
                    light(x, y, blue * (0.21 + Double(y) * 0.013))
                } else {
                    let sunset = max(0, 1 - hypot(Double(x - 31), Double(y - 9)) / 7)
                    light(x, y, purple * (Double(y) * 0.046) + pink * sunset)
                }
            }
            if column == 2 && tower.isMultiple(of: 2) {
                light(x, roof - 1, cyan * 0.45)
                light(x, roof - 2, pink * (0.6 + 0.4 * sin(time * 5)))
            }
            light(x, 18, pink * 0.68)
            light(x, 19, purple * 0.45)
            let right = (Int(time * 30) - x + 48) % 24
            let left = (Int(time * 41) + x) % 29
            light(x, 21, cyan * max(0, 1 - Double(right) / 11))
            light(x, 23, pink * max(0, 1 - Double(left) / 14))
        }
    }

    private mutating func monolith() {
        let scan = phase(3.1) * 50 - 2
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                if x % 5 == 2 || y % 5 == 1 { light(x, y, blue * 0.19) }
                light(x, y, cyan * max(0, 1 - abs(scan - Double(x)) / 2.8) * 0.28)
            }
        }
        // Project the four corners of the rotating roof. Only front-facing
        // edges extend down into glass facades.
        let height = 13 + Int((1.4 * sin(time * 2.1)).rounded())
        let corners = (0..<4).map { index in
            let angle = time * 0.71 + Double(index) * .pi / 2
            return SIMD2(22.5 + 9 * cos(angle), 18 + 3 * sin(angle))
        }
        for index in corners.indices {
            let a = corners[index], b = corners[(index + 1) % 4]
            let steps = max(1, Int(ceil(abs(b.x - a.x))))
            for column in 0...steps {
                let point = a + (b - a) * (Double(column) / Double(steps))
                let x = Int(point.x.rounded()), base = Int(point.y.rounded())
                light(x, base - height, cyan)
                guard b.x < a.x else { continue }
                let glint = max(0, 1 - abs(scan - point.x) / 2.2)
                for row in 0..<height {
                    let edge = column == 0 || column == steps || row == 0
                    let color = point.y > 18 ? blue : purple
                    let glass = color * (row.isMultiple(of: 3) ? 0.7 : 0.31)
                    light(x, base - row, (edge ? cyan * 0.72 : glass) + white * glint * 0.72)
                }
            }
        }
    }

    private mutating func plasma() {
        let cycle = phase(2.8, offset: 0.1)
        let burst = max(0, (cycle - 0.4) / 0.6)
        let charge = cycle < 0.4 ? cycle / 0.4 : max(0, 1 - burst * 3.5)
        let radius = 2 + 19 * burst
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let distance = hypot(Double(x) - 22.5, Double(y) - 11.5)
                let core = max(0, 1 - distance / (3 + charge * 5))
                let ring = max(0, 1 - abs(distance - radius) / 1.35)
                let glow = (pink + amber * charge) * core + white * (core * core * charge)
                light(x, y, glow + (pink + amber) * ring * (1 - burst))
            }
        }
        for i in 0..<26 {
            let angle = Double(i) * 2.4 + time * 0.28
            let speed = Double(11 + i * 7 % 19)
            let reach = cycle < 0.4 ? 2 + (1 - charge) * speed : 2 + burst * speed
            for tail in 0..<3 {
                let distance = reach - Double(tail) * 0.92
                let x = Int((22.5 + distance * cos(angle)).rounded())
                let y = Int((11.5 + distance * sin(angle)).rounded())
                let energy = (1 - burst) * (1 - Double(tail) * 0.36)
                light(x, y, (i.isMultiple(of: 3) ? white : amber) * energy)
            }
        }
    }

    private mutating func fireworks() {
        for x in 0..<Self.width {
            let roof = 19 + (x / 3 * 7) % 4
            for y in roof..<Self.height {
                let window = y > roof && (x + y * 3) % 7 == 1
                light(x, y, window ? amber * 0.7 : blue * 0.28)
            }
        }
        for (i, color) in [pink, cyan, amber].enumerated() {
            let t = phase(2.65, offset: Double(i) / 3)
            let x = 9 + i * 14, y = i == 1 ? 6 : 9
            if t < 0.32 {
                let tip = y + Int((1 - t / 0.32) * Double(21 - y))
                for tail in 0..<6 { light(x, tip + tail, color * (1 - Double(tail) / 6)) }
                light(x, tip, white)
            } else {
                let age = (t - 0.32) / 0.68
                for spark in 0..<22 {
                    let angle = Double(spark) * 2.4 + Double(i)
                    let speed = Double(5 + spark * 7 % 6)
                    let velocity = SIMD2(cos(angle), sin(angle)) * speed
                    let twinkle = 0.5 + 0.5 * cos(Double(spark) + age * 18)
                    for trail in 0..<3 {
                        let t = max(0, age - Double(trail) * 0.055)
                        let offset = velocity * (1 - exp(-t * 4)) + SIMD2(0, 8 * t * t)
                        let power = (1 - age * age) * (1.25 - 0.45 * Double(trail))
                        let tint = color + white * (trail == 0 ? 0.52 * twinkle : 0)
                        light(x + Int(offset.x.rounded()), y + Int(offset.y.rounded()), tint * power)
                    }
                }
            }
        }
    }

    private mutating func crystal() {
        let sweep = phase(2.7) * 48 - 2
        let angle = time * 0.96
        let sine = sin(angle), cosine = cos(angle)
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let dx = Double(x) - 22.5, dy = Double(y - 10)
                let span = abs(dx)
                let width = dy < 0 ? 11 + dy : 11 - dy
                if dy >= -5 && span <= width {
                    let seam = dy < 0 ? 5.5 - dy * 0.7 : width * 0.44
                    let edge = dy == 0 || dy == -5 || span > width - 1 || abs(span - seam) < 0.52
                    let facet = span > seam ? purple : (dx < 0 ? cyan : blue)
                    let shine = max(0, 1 - abs(Double(x) + dy * 0.68 - sweep) / 3.6)
                    let color = edge ? cyan + white * 0.24 : facet * (0.65 + 0.22 * sin(time * 3 + dx * 0.2))
                    light(x, y, color + white * shine)
                } else {
                    let beam = min(abs(dx * sine - dy * cosine), abs(dx * cosine + dy * sine))
                    light(x, y, purple * max(0, 1 - beam / 2.8) * 0.52)
                }
            }
        }
        for (x, y) in [(4, 13), (10, 5), (14, 18), (31, 3), (39, 9), (35, 18)] { star(x, y, white) }
    }
}
