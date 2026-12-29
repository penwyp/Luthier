import Foundation
import KeyboardKit

public enum PerKeyShaderMode: String, Codable, Sendable, CaseIterable {
    case paint, auroraWave, prismRainbow, breathingGlow, typingRipple, cyberRain, keyframeClip
}

public struct KeyRipple: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let time: Double

    public init(x: Double, y: Double, time: Double) {
        self.x = x
        self.y = y
        self.time = time
    }
}

public enum PerKeyShader {
    public static func renderOnboard(_ effect: LightingEffect, time: Double, layout: KeyboardLayout,
                                     events: [KeyRipple]) -> [String: RGB] {
        let time = time.isFinite ? time : 0
        let speed: Double = switch effect.speedLevel {
        case .slow: 0.6
        case .normal: 1
        case .fast: 1.6
        case nil: 50 / max(1, Double(effect.speed))
        }
        let phase = time.truncatingRemainder(dividingBy: 1_000_000) * speed
        let brightness = Double(min(100, effect.brightness)) / 100
        let black = RGB(0, 0, 0)
        let mode = effect.resolvedColorMode
        let palette = effect.resolvedPalette
        let stops = effect.resolvedGradient
        let width = 1 + Double(effect.gradientWidth)
        let angle = Double(effect.direction) * .pi / 4

        func foreground(_ seed: Double) -> RGB {
            switch mode {
            case .single: effect.color
            case .dual: mix(effect.color, effect.secondaryColor, seed)
            case .random: hue(seed + floor(phase) * 0.618)
            }
        }
        func gradient(_ offset: Double) -> RGB {
            if mode == .random { return hue(offset + floor(phase / 4) * 0.618) }
            let location = unit(offset) * 100
            var left = stops[0]
            if location <= Double(left.position) { return left.color }
            for right in stops.dropFirst() {
                if location <= Double(right.position) {
                    let distance = Double(right.position) - Double(left.position)
                    return mix(left.color, right.color, (location - Double(left.position)) / max(1, distance))
                }
                left = right
            }
            return left.color
        }
        return Dictionary(layout.keys.map { key in
            let x = key.x + key.w / 2
            let y = key.y + key.h / 2
            let seed = unit(sin(x * 12.9898 + y * 78.233) * 43758.5453)
            let color: RGB
            switch effect.kind {
            case .static: color = effect.color
            case .colorCycle: color = hue(phase / 6)
            case .breathing:
                let pulse = (1 - cos(phase * 2.3)) / 2
                color = mix(black, foreground(floor(phase * 2.3 / (2 * .pi)).truncatingRemainder(dividingBy: 2)), sqrt(pulse))
            case .reactive:
                let press = events.last { $0.x == x && $0.y == y && $0.time <= time }
                let age = press.map { (time - $0.time) * speed } ?? 1
                color = mix(black, foreground(min(1, age)), sqrt(max(0, 1 - age)))
            case .rainbow:
                let distance = effect.direction == 8 ? hypot(x - layout.width / 2, y - layout.height / 2)
                    : x * cos(angle) + y * sin(angle)
                color = gradient((distance - phase * 3) / (width * 5))
            case .ripple:
                var best = 0.0
                var ring = black
                for event in events {
                    let age = (time - event.time) * speed
                    guard age >= 0, age < 2, event.x.isFinite, event.y.isFinite else { continue }
                    let delta = hypot(x - event.x, y - event.y) - age * 9
                    let strength = (1 - abs(delta) / width) * (1 - age / 2)
                    if strength > best {
                        ring = gradient(age / 2 + delta / (width * 2))
                        best = strength
                    }
                }
                color = mix(black, ring, sqrt(best))
            case .starryNight:
                let twinkle = max(0, sin(phase * (1 + seed) * 2 + seed * 2 * .pi))
                color = mix(effect.background, foreground(seed), pow(twinkle, 4))
            case .quicksand:
                let flow = unit(((effect.direction == 6 ? -y : y) + sin(x) - phase * 3) / 6)
                let index = flow * Double(palette.count)
                let i = Int(index) % palette.count
                color = mode == .random ? hue(flow + seed) :
                    mix(palette[i], palette[(i + 1) % palette.count], index - floor(index))
            case .current:
                let wave = (1 + sin(x * 1.4 - phase * 5 + sin(y * 1.9 + phase))) / 2
                color = mix(effect.background, foreground(wave), pow(wave, 3))
            case .raindrop:
                let column = floor(x)
                let period = layout.height + 4
                let head = phase * (3.1 + unit(column * 0.618) * 2.8) + unit(column * 0.427) * period
                let glow = max(0, 1 - unit((head - y) / period) * period / 3.6)
                color = mix(effect.background, foreground(glow), glow)
            }
            return (key.id, mix(black, color, brightness))
        }, uniquingKeysWith: { first, _ in first })
    }

    public static func render(time: Double, layout: KeyboardLayout, events: [KeyRipple],
                              mode: PerKeyShaderMode, primary: RGB, secondary: RGB, speed: Double,
                              paint: [String: RGB] = [:], clip: KeyframeClip? = nil,
                              brightness: Double = 1) -> [String: RGB] {
        let time = time.isFinite ? time : 0
        let speed = speed.isFinite ? min(max(speed, 0.1), 8) : 1
        let phase = time.truncatingRemainder(dividingBy: 1_000_000) * speed
        let black = RGB(0, 0, 0)
        let brightness = brightness.isFinite ? min(1, max(0, brightness)) : 1
        let sequence = mode == .keyframeClip ? clip?.sample(at: time * 1_000, keys: layout.keys.map(\.id)) : nil
        let keys = layout.keys.map { key in
            let x = key.x + key.w / 2
            let y = key.y + key.h / 2
            let color: RGB
            switch mode {
            case .keyframeClip:
                color = sequence?[key.id] ?? black
            case .paint:
                color = paint[key.id] ?? black
            case .auroraWave:
                let crest = (1 + sin(x * 0.61 - phase * 2 + sin(y * 0.65 + phase) * 0.65)) / 2
                color = mix(secondary, primary, crest * crest)
            case .prismRainbow:
                color = hue((x + y * 1.6) / max(layout.width, 1) - phase * 0.17)
            case .breathingGlow:
                let pulse = (1 - cos(phase * 2.3)) / 2
                color = mix(black, primary, 0.04 + pulse * 0.96)
            case .typingRipple:
                var intensity = 0.0
                for event in events {
                    let age = (time - event.time) * speed
                    guard age >= 0, age < 1.4, event.x.isFinite, event.y.isFinite else { continue }
                    let distance = hypot(x - event.x, y - event.y)
                    let ring = max(0, 1 - abs(distance - age * 9) / (1.2 + age))
                    intensity += ring * pow(1 - age / 1.4, 2)
                }
                color = mix(black, mix(primary, secondary, min(0.35, intensity * 0.35)), min(1, intensity))
            case .cyberRain:
                let column = floor(x)
                let period = layout.height + 4
                let head = phase * (3.1 + unit(column * 0.618) * 2.8) + unit(column * 0.427) * period
                let tail = unit((head - y) / period) * period
                let glow = max(0, 1 - tail / 3.6)
                color = mix(black, mix(secondary, primary, glow), glow * glow)
            }
            return (key.id, Self.mix(black, color, brightness))
        }
        return Dictionary(keys, uniquingKeysWith: { first, _ in first })
    }

    static func mix(_ a: RGB, _ b: RGB, _ amount: Double) -> RGB {
        func channel(_ low: UInt8, _ high: UInt8) -> UInt8 {
            UInt8(clamping: Int((Double(low) + (Double(high) - Double(low)) * amount).rounded()))
        }
        return RGB(channel(a.red, b.red), channel(a.green, b.green), channel(a.blue, b.blue))
    }

    static func hue(_ value: Double) -> RGB {
        let stops = [RGB(255, 0, 0), RGB(255, 255, 0), RGB(0, 255, 0),
                     RGB(0, 255, 255), RGB(0, 0, 255), RGB(255, 0, 255), RGB(255, 0, 0)]
        let phase = unit(value) * 6
        let index = min(5, Int(phase))
        return mix(stops[index], stops[index + 1], phase - Double(index))
    }

    private static func unit(_ x: Double) -> Double { x - floor(x) }
}

/// Row zero is neutral gray. Each following row is one hue, from dark to pale.
public let PALETTE_256: [RGB] = (0..<16).flatMap { row -> [RGB] in
    (0..<16).map { column in
        if row == 0 {
            let gray = UInt8(column * 17)
            return RGB(gray, gray, gray)
        }
        let hue = PerKeyShader.hue(Double(row - 1) / 15)
        if column < 9 {
            return PerKeyShader.mix(RGB(0, 0, 0), hue, Double(column + 1) / 9)
        }
        return PerKeyShader.mix(hue, RGB(255, 255, 255), Double(column - 8) / 8)
    }
}
