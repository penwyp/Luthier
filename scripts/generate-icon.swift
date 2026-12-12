#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates a macOS HIG-compliant 1024x1024 app icon PNG and multi-resolution .icns for Luthier.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let assetsDir = root.appendingPathComponent("Assets", isDirectory: true)
try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

func squirclePath(in rect: CGRect, radiusRatio: CGFloat = 0.2237) -> CGPath {
    // Matches Apple's macOS Big Sur / Sequoia continuous rounded-rectangle squircle geometry.
    let r = min(rect.width, rect.height) * radiusRatio
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r / 255, g / 255, b / 255, a])!
}

func renderIcon(size: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let s = CGFloat(size)
    // Flip to top-down coordinates for intuitive layout
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    // macOS HIG icon grid: 824x824 squircle centered in 1024x1024
    let tileSize = s * 0.805
    let tileOrigin = (s - tileSize) / 2
    let tileRect = CGRect(x: tileOrigin, y: tileOrigin - s * 0.004, width: tileSize, height: tileSize)
    let tilePath = squirclePath(in: tileRect, radiusRatio: 0.2237)

    // 1. Soft Dock drop shadow under the squircle
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.022), blur: s * 0.042, color: color(0, 0, 0, 0.50))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(12, 15, 24, 1))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped squircle interior: deep brushed obsidian aluminum base
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let bgGrad = CGGradient(colorsSpace: cs,
                            colors: [color(28, 34, 52), color(14, 18, 28), color(8, 10, 17)] as CFArray,
                            locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(bgGrad,
                           start: CGPoint(x: tileRect.midX, y: tileRect.minY),
                           end: CGPoint(x: tileRect.midX, y: tileRect.maxY), options: [])

    // Smooth atmospheric dual-color glow in opposite corners (no hard cutoff)
    let magentaGlow = CGGradient(colorsSpace: cs,
                                 colors: [color(255, 46, 147, 0.32), color(255, 46, 147, 0.11), color(255, 46, 147, 0.0)] as CFArray,
                                 locations: [0.0, 0.48, 1.0])!
    ctx.drawRadialGradient(magentaGlow,
                           startCenter: CGPoint(x: tileRect.minX + tileSize * 0.20, y: tileRect.minY + tileSize * 0.20),
                           startRadius: 0,
                           endCenter: CGPoint(x: tileRect.minX + tileSize * 0.20, y: tileRect.minY + tileSize * 0.20),
                           endRadius: tileSize * 0.82, options: [])

    let cyanGlow = CGGradient(colorsSpace: cs,
                              colors: [color(0, 229, 255, 0.28), color(0, 229, 255, 0.10), color(0, 229, 255, 0.0)] as CFArray,
                              locations: [0.0, 0.48, 1.0])!
    ctx.drawRadialGradient(cyanGlow,
                           startCenter: CGPoint(x: tileRect.maxX - tileSize * 0.18, y: tileRect.maxY - tileSize * 0.18),
                           startRadius: 0,
                           endCenter: CGPoint(x: tileRect.maxX - tileSize * 0.18, y: tileRect.maxY - tileSize * 0.18),
                           endRadius: tileSize * 0.85, options: [])

    // Fine anodized machined plate recessed groove
    let plateRect = tileRect.insetBy(dx: tileSize * 0.088, dy: tileSize * 0.088)
    let platePath = squirclePath(in: plateRect, radiusRatio: 0.215)
    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.setFillColor(color(7, 9, 15, 0.56))
    ctx.fillPath()
    ctx.addPath(platePath)
    ctx.setStrokeColor(color(255, 255, 255, 0.08))
    ctx.setLineWidth(s * 0.003)
    ctx.strokePath()
    ctx.restoreGState()

    // 3. Vibrant RGB underglow ring radiating from beneath the mechanical keycap
    let keySize = tileSize * 0.625
    let keyRect = CGRect(x: tileRect.midX - keySize / 2, y: tileRect.midY - keySize / 2, width: keySize, height: keySize)

    // Bottom-right cyan underglow bloom
    let underCyan = CGGradient(colorsSpace: cs,
                               colors: [color(0, 229, 255, 0.65), color(0, 229, 255, 0.20), color(0, 229, 255, 0.0)] as CFArray,
                               locations: [0.0, 0.52, 1.0])!
    ctx.drawRadialGradient(underCyan,
                           startCenter: CGPoint(x: keyRect.maxX - keySize * 0.18, y: keyRect.maxY - keySize * 0.16),
                           startRadius: keySize * 0.05,
                           endCenter: CGPoint(x: keyRect.maxX - keySize * 0.18, y: keyRect.maxY - keySize * 0.16),
                           endRadius: keySize * 0.72, options: [])

    // Top-left magenta underglow bloom
    let underPink = CGGradient(colorsSpace: cs,
                               colors: [color(255, 46, 147, 0.70), color(255, 46, 147, 0.22), color(255, 46, 147, 0.0)] as CFArray,
                               locations: [0.0, 0.52, 1.0])!
    ctx.drawRadialGradient(underPink,
                           startCenter: CGPoint(x: keyRect.minX + keySize * 0.18, y: keyRect.minY + keySize * 0.18),
                           startRadius: keySize * 0.05,
                           endCenter: CGPoint(x: keyRect.minX + keySize * 0.18, y: keyRect.minY + keySize * 0.18),
                           endRadius: keySize * 0.72, options: [])

    // Crisp luminous switch diffuser ring around keycap base
    ctx.saveGState()
    ctx.setLineWidth(s * 0.015)
    ctx.addPath(squirclePath(in: keyRect.insetBy(dx: -s * 0.004, dy: -s * 0.004), radiusRatio: 0.21))
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let neonGrad = CGGradient(colorsSpace: cs,
                              colors: [color(255, 46, 147, 0.95), color(168, 85, 247, 0.90), color(0, 229, 255, 0.95)] as CFArray,
                              locations: [0.0, 0.5, 1.0])!
    ctx.drawLinearGradient(neonGrad,
                           start: CGPoint(x: keyRect.minX, y: keyRect.minY),
                           end: CGPoint(x: keyRect.maxX, y: keyRect.maxY), options: [])
    ctx.restoreGState()

    // 4. Sculpted 3D mechanical keycap skirt (base body)
    let skirtPath = squirclePath(in: keyRect, radiusRatio: 0.21)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.024), blur: s * 0.036, color: color(0, 0, 0, 0.72))
    ctx.addPath(skirtPath)
    ctx.setFillColor(color(15, 18, 27, 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(skirtPath)
    ctx.clip()
    let skirtGrad = CGGradient(colorsSpace: cs,
                               colors: [color(42, 49, 68), color(21, 25, 37), color(12, 15, 23)] as CFArray,
                               locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(skirtGrad,
                           start: CGPoint(x: keyRect.midX, y: keyRect.minY),
                           end: CGPoint(x: keyRect.midX, y: keyRect.maxY), options: [])
    // Subtle skirt inner highlight
    ctx.addPath(skirtPath)
    ctx.setStrokeColor(color(255, 255, 255, 0.14))
    ctx.setLineWidth(s * 0.004)
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Raised concave keycap top face (shifted slightly up for 3D perspective)
    let topInsetX = keySize * 0.115
    let topInsetY = keySize * 0.11
    let topRect = CGRect(x: keyRect.minX + topInsetX,
                         y: keyRect.minY + topInsetY * 0.65,
                         width: keySize - topInsetX * 2,
                         height: keySize - topInsetY * 2.1)
    let topPath = squirclePath(in: topRect, radiusRatio: 0.20)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.014, color: color(0, 0, 0, 0.45))
    ctx.addPath(topPath)
    ctx.setFillColor(color(30, 36, 51, 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(topPath)
    ctx.clip()
    let faceGrad = CGGradient(colorsSpace: cs,
                              colors: [color(48, 56, 78), color(28, 33, 47), color(36, 43, 61)] as CFArray,
                              locations: [0.0, 0.58, 1.0])!
    ctx.drawLinearGradient(faceGrad,
                           start: CGPoint(x: topRect.midX, y: topRect.minY),
                           end: CGPoint(x: topRect.midX, y: topRect.maxY), options: [])

    // Subtle concave dish shading across the center of the keycap face
    let dishGrad = CGGradient(colorsSpace: cs,
                              colors: [color(10, 13, 21, 0.34), color(255, 255, 255, 0.04)] as CFArray,
                              locations: [0.0, 1.0])!
    ctx.drawRadialGradient(dishGrad,
                           startCenter: CGPoint(x: topRect.midX, y: topRect.midY + topRect.height * 0.05),
                           startRadius: 0,
                           endCenter: CGPoint(x: topRect.midX, y: topRect.midY),
                           endRadius: topRect.width * 0.62, options: [])

    // Top specular lip highlight
    ctx.addPath(topPath)
    ctx.setStrokeColor(color(255, 255, 255, 0.22))
    ctx.setLineWidth(s * 0.0045)
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Iconic Luthier Artisan Emblem: Precision acoustic/tuning waveform + glowing OLED bar
    let cx = topRect.midX
    let cy = topRect.midY - topRect.height * 0.03
    let waveW = topRect.width * 0.66
    let waveH = topRect.height * 0.36

    // Build smooth symmetrical artisan tuning wave path (5 precision vertical/curved resonance crests)
    let wavePath = CGMutablePath()
    let samples = 120
    for i in 0...samples {
        let u = CGFloat(i) / CGFloat(samples) // 0...1
        let t = (u - 0.5) * 2.0 // -1...1
        let env = pow(cos(t * .pi / 2), 1.65)
        let yOff = -sin(t * .pi * 2.5) * env * waveH * 0.72 - cos(t * .pi * 1.0) * env * waveH * 0.25
        let x = cx + t * (waveW / 2)
        let y = cy + yOff
        if i == 0 { wavePath.move(to: CGPoint(x: x, y: y)) }
        else { wavePath.addLine(to: CGPoint(x: x, y: y)) }
    }

    // Soft bloom pass behind waveform
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.026, color: color(0, 229, 255, 0.85))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(s * 0.024)
    ctx.addPath(wavePath)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let glyphGrad = CGGradient(colorsSpace: cs,
                               colors: [color(255, 70, 165), color(255, 240, 250), color(0, 238, 255)] as CFArray,
                               locations: [0.0, 0.52, 1.0])!
    ctx.drawLinearGradient(glyphGrad,
                           start: CGPoint(x: cx - waveW / 2, y: cy),
                           end: CGPoint(x: cx + waveW / 2, y: cy), options: [])
    ctx.restoreGState()

    // Crisp specular core of the waveform
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(s * 0.011)
    ctx.addPath(wavePath)
    ctx.setStrokeColor(color(255, 255, 255, 0.92))
    ctx.strokePath()
    ctx.restoreGState()

    // Sleek homing bar / OLED indicator pill beneath the wave (tactile F/J keycap homing bar motif!)
    let barW = topRect.width * 0.34
    let barH = s * 0.014
    let barRect = CGRect(x: cx - barW / 2, y: topRect.maxY - topRect.height * 0.20, width: barW, height: barH)
    let barPath = CGPath(roundedRect: barRect, cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.015, color: color(255, 46, 147, 0.75))
    ctx.addPath(barPath)
    ctx.clip()
    ctx.drawLinearGradient(neonGrad,
                           start: CGPoint(x: barRect.minX, y: barRect.midY),
                           end: CGPoint(x: barRect.maxX, y: barRect.midY), options: [])
    ctx.restoreGState()

    // 7. Outer squircle top glass rim bevel
    ctx.addPath(tilePath)
    ctx.setStrokeColor(color(255, 255, 255, 0.16))
    ctx.setLineWidth(s * 0.004)
    ctx.strokePath()

    ctx.restoreGState() // end squircle clip

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "LuthierIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    try data.write(to: url, options: .atomic)
}

let master = renderIcon(size: 1024)
try savePNG(master, to: assetsDir.appendingPathComponent("AppIcon.png"))

let iconsetDir = assetsDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let slots: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in slots {
    let img = px == 1024 ? master : renderIcon(size: px)
    try savePNG(img, to: iconsetDir.appendingPathComponent(name))
}

let icnsURL = assetsDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    throw NSError(domain: "LuthierIcon", code: Int(proc.terminationStatus),
                  userInfo: [NSLocalizedDescriptionKey: "iconutil failed"])
}
try FileManager.default.removeItem(at: iconsetDir)
print("Generated \(assetsDir.appendingPathComponent("AppIcon.png").path) and \(icnsURL.path)")
