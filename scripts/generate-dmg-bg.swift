import AppKit

guard CommandLine.arguments.count >= 2 else {
    fatalError("Usage: swift scripts/generate-dmg-bg.swift <output.png> [version]")
}
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1320, pixelsHigh: 840,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = graphics
let context = graphics.cgContext
context.scaleBy(x: 2, y: 2)
let canvas = CGRect(x: 0, y: 0, width: 660, height: 420)
let cyan = NSColor(srgbRed: 0.1, green: 0.91, blue: 1, alpha: 1)
let rose = NSColor(srgbRed: 1, green: 0.19, blue: 0.62, alpha: 1)
NSGradient(starting: NSColor(srgbRed: 0.095, green: 0.11, blue: 0.17, alpha: 1),
           ending: NSColor(srgbRed: 0.035, green: 0.043, blue: 0.072, alpha: 1))!.draw(in: canvas, angle: 65)
for (x, y, color) in [(72, 380, rose), (603, 110, cyan)] {
    let center = CGPoint(x: x, y: y)
    NSGradient(starting: color.withAlphaComponent(0.16), ending: color.withAlphaComponent(0))!
        .draw(fromCenter: center, radius: 0, toCenter: center, radius: 320, options: [])
}

// Finder coordinates start at the top left. Keep the label area below each icon clear.
func label(_ text: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineBreakMode = .byTruncatingTail
    let height = size * 1.5
    (text as NSString).draw(in: CGRect(x: 20, y: 420 - top - height, width: 620, height: height),
                            withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                             .foregroundColor: color, .paragraphStyle: style])
}
label("Luthier", top: 26, size: 36, weight: .bold, color: .white)
if let version = CommandLine.arguments.dropFirst(2).first, !version.isEmpty {
    let text = version.count > 32 ? String(version.prefix(29)) + "…" : version
    let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width + 30
    cyan.withAlphaComponent(0.1).setFill()
    NSBezierPath(roundedRect: CGRect(x: 330 - width / 2, y: 320, width: width, height: 24), xRadius: 12, yRadius: 12).fill()
    label(text, top: 80, size: 12, weight: .medium, color: cyan)
}
for x: CGFloat in [175, 485] {
    let box = NSBezierPath(roundedRect: CGRect(x: x - 83, y: 120, width: 166, height: 176), xRadius: 25, yRadius: 25)
    NSColor.white.withAlphaComponent(0.045).setFill()
    box.fill()
    NSColor.white.withAlphaComponent(0.21).setStroke()
    box.stroke()
}
context.saveGState()
context.setShadow(offset: .zero, blur: 16, color: cyan.cgColor)
context.setStrokeColor(cyan.cgColor)
context.setLineWidth(3)
context.setLineCap(.round)
context.setLineJoin(.round)
context.addLines(between: [CGPoint(x: 288, y: 215), CGPoint(x: 372, y: 215)])
context.addLines(between: [CGPoint(x: 357, y: 230), CGPoint(x: 372, y: 215), CGPoint(x: 357, y: 200)])
context.strokePath()
context.restoreGState()
label("将 Luthier 拖到「应用程序」完成安装", top: 321, size: 19, weight: .semibold, color: .white)
label("开源版首次打开如遇安全提示，请前往「系统设置 → 隐私与安全性」点击「仍要打开」",
      top: 364, size: 12, weight: .regular, color: NSColor.white.withAlphaComponent(0.72))
NSGraphicsContext.current = nil
bitmap.size = canvas.size
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
