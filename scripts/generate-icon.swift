#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates a macOS HIG-compliant 1024x1024 app icon PNG and multi-resolution .icns for Luthier.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let assetsDir = root.appendingPathComponent("Assets", isDirectory: true)
try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

let source = root.appendingPathComponent("Sources/LuthierApp/Resources/AppIcons/023.png")
guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
      let icon = CGImageSourceCreateImageAtIndex(input, 0, nil) else {
    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: source.path])
}

func renderIcon(size: Int) -> CGImage {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(icon, in: CGRect(x: 0, y: 0, width: size, height: size))
    return context.makeImage()!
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
