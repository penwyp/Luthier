import AppKit
import KeyboardKit
import SwiftUI

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private let images = NSCache<NSString, NSImage>()

    func icon(_ bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        let key = url.path as NSString
        if let image = images.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(image, forKey: key)
        return image
    }

    func name(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID.split(separator: ".").last.map(String.init) ?? "未安装的 App"
        }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

struct KeyboardStage: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let template: KeyboardTemplate
    let canvas: KeycapCanvas

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(template.model)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(1.4).lineLimit(1)
                Text(template.formFactor).font(.caption2.monospaced())
                Spacer()
                if let firmware = studio.status.firmware { Text("FW \(firmware)").font(.caption2.monospaced()) }
                Capsule().fill(theme.accent).frame(width: 12, height: 3).shadow(color: theme.accent, radius: 5)
            }
            .foregroundStyle(theme.muted)
            .padding(.horizontal, 4)
            canvas
                .padding(5)
                .background(theme.plate, in: RoundedRectangle(cornerRadius: 13))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(theme.line) }
        }
        .padding(13)
        .background {
            RoundedRectangle(cornerRadius: theme.isDark ? 19 : 23)
                .fill(LinearGradient(colors: theme.chassis, startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
            RoundedRectangle(cornerRadius: theme.isDark ? 19 : 23).strokeBorder(theme.line)
        }
        .shadow(color: (theme.isDark ? Color.black : theme.pink).opacity(theme.isDark ? 0.57 : 0.22),
                radius: 22, y: 16)
        .frame(maxWidth: 920)
        .padding(.horizontal, 9)
    }
}

struct KeycapCanvas: View {
    enum Mode { case lightingPreview, paint, keymapSelect }

    struct MappingLabel {
        enum Glyph { case text(String), symbol(String), app(bundleID: String, name: String) }
        enum Origin { case keyboard, mac }
        let glyph: Glyph
        let origin: Origin
        let accessibilityText: String
    }

    @Environment(\.studioTheme) private var theme
    let layout: KeyboardLayout
    let mode: Mode
    var colors: [String: RGB] = [:]
    var mappings: [String: MappingLabel] = [:]
    var selectedKey: String?
    var pressedKeys: Set<String> = []
    var comboKeys: Set<String> = []
    var oledPreview: OledPreviewPlayer?
    var nativePreset: OledPresetDescriptor?
    var slotLabel: String?
    var oledSelected = false
    var knobSelected = false
    var onOLED: (() -> Void)?
    var onOLEDDoubleTap: (() -> Void)?
    var onKnob: (() -> Void)?
    var onPaintFinished: () -> Void = {}
    var onKey: (KeyDescriptor) -> Void = { _ in }

    @State private var lastPainted: String?
    @State private var paintLocation: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            let unit = min(geometry.size.width / layout.width, geometry.size.height / layout.height)
            let origin = CGPoint(x: (geometry.size.width - layout.width * unit) / 2,
                                 y: (geometry.size.height - layout.height * unit) / 2)

            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for key in layout.keys {
                        let rect = pixelRect(key.rect, unit: unit, origin: origin).insetBy(dx: 1.8, dy: 1.8)
                        draw(key, in: rect, unit: unit, context: context)
                    }
                }
                .accessibilityHidden(true)
                if mode == .paint {
                    Color.clear.contentShape(Rectangle())
                        .gesture(paintGesture(unit: unit, origin: origin))
                }
                if mode == .keymapSelect {
                    ForEach(layout.keys, id: \.id) { key in
                        let rect = pixelRect(key.rect, unit: unit, origin: origin)
                        Button { onKey(key) } label: { Color.clear.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                            .accessibilityLabel(key.macLegend ?? key.label)
                            .accessibilityValue(mappings[key.id]?.accessibilityText ?? "")
                            .help(mappings[key.id]?.accessibilityText ?? "")
                    }
                }
                if let oled = layout.oledRect { screen(in: pixelRect(oled, unit: unit, origin: origin)) }
                if let knob = layout.knob?.rect { dial(in: pixelRect(knob, unit: unit, origin: origin)) }
            }
        }
        .aspectRatio(layout.width / layout.height, contentMode: .fit)
    }

    private func draw(_ key: KeyDescriptor, in rect: CGRect, unit: CGFloat, context: GraphicsContext) {
        let radius = min(theme.isDark ? 7.0 : 9.0, unit * 0.17)
        let pressed = pressedKeys.contains(key.id)
        let active = selectedKey == key.id
        let combo = comboKeys.contains(key.id)
        let special = key.group == "accent" || key.group == "modifier" || key.fnReserved
        let rgb = colors[key.id]
        let light = pressed ? theme.accent : rgb.flatMap { $0 == RGB(0, 0, 0) ? nil : Color(rgb: $0) }
        let shell = Path(roundedRect: rect, cornerRadius: radius)
        let face = CGRect(x: rect.minX + 2, y: rect.minY + (pressed ? 3 : 1.4),
                          width: max(0, rect.width - 4), height: max(0, rect.height - (pressed ? 4.5 : 6)))
        let top = Path(roundedRect: face, cornerRadius: max(2, radius - 1.5))
        context.fill(shell, with: .color(theme.skirt))
        if let light {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: light.opacity(pressed ? 0.85 : 0.46), radius: 5))
                layer.stroke(shell, with: .color(light.opacity(pressed ? 0.95 : 0.57)), lineWidth: 1.4)
            }
        }
        context.fill(top, with: .linearGradient(Gradient(colors: theme.keyFace(special: special)),
                                                startPoint: CGPoint(x: face.midX, y: face.minY),
                                                endPoint: CGPoint(x: face.midX, y: face.maxY)))
        if let light { context.fill(top, with: .color(light.opacity(pressed ? 0.40 : (theme.isDark ? 0.34 : 0.24)))) }
        context.stroke(top, with: .color(.white.opacity(theme.isDark ? 0.16 : 0.91)), lineWidth: 0.8)
        if active || combo { context.stroke(shell, with: .color(combo ? theme.accent : theme.pink), lineWidth: 2) }

        let mapping = mappings[key.id]
        let label = mode == .keymapSelect ? (key.macLegend ?? key.label) : key.label
        let size = min(12, unit * 0.25)
        context.draw(Text(label).font(.system(size: size, weight: .semibold)).foregroundStyle(theme.text),
                     at: CGPoint(x: face.midX, y: face.midY - (mapping == nil ? 0 : unit * 0.12)))
        guard let mapping else { return }
        let dot = Path(ellipseIn: CGRect(x: face.maxX - 7.5, y: face.minY + 3, width: 4.5, height: 4.5))
        if mapping.origin == .keyboard { context.fill(dot, with: .color(theme.accent)) }
        else { context.stroke(dot, with: .color(theme.accent), lineWidth: 1) }
        let center = CGPoint(x: face.midX, y: face.midY + face.height * 0.23)
        let iconSize = min(face.height * 0.42, 16)
        func symbol(_ name: String, color: Color) {
            let image = Text(Image(systemName: name)).font(.system(size: iconSize * 0.8, weight: .semibold))
            context.draw(image.foregroundStyle(color), at: center)
        }
        switch mapping.glyph {
        case let .app(bundleID, _):
            guard let image = AppIconCache.shared.icon(bundleID) else {
                symbol("app.dashed", color: theme.muted)
                return
            }
            let wide = face.width >= iconSize + 28
            let rect = CGRect(x: center.x - iconSize / 2 + (wide ? 11 : 0), y: center.y - iconSize / 2,
                              width: iconSize, height: iconSize)
            if wide {
                context.draw(Text("打开").font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.accentText),
                             at: CGPoint(x: rect.minX - 4, y: center.y), anchor: .trailing)
            }
            var iconContext = context
            if theme.isDark { iconContext.addFilter(.shadow(color: .black.opacity(0.55), radius: 1.2, y: 1)) }
            iconContext.draw(context.resolve(Image(nsImage: image)), in: rect)
        case let .symbol(name):
            symbol(name, color: theme.accentText)
        case let .text(title):
            let limit = max(3, Int(face.width / max(4, unit * 0.13)))
            let caption = title.count > limit ? String(title.prefix(limit - 1)) + "…" : title
            context.draw(Text(caption).font(.system(size: min(9, unit * 0.19), weight: .semibold)).foregroundStyle(theme.accentText),
                         at: center)
        }
    }

    private func screen(in bounds: CGRect) -> some View {
        let rect = bounds.insetBy(dx: 2, dy: 3)
        return ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 7).fill(Color.black)
            if let nativePreset { NativePresetArtwork(preset: nativePreset) }
            else { OledScreenSurface(player: oledPreview) }
            if let slotLabel {
                Text(slotLabel).font(.system(size: 7, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                    .padding(3).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3)).padding(4)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(oledSelected ? theme.pink : theme.line, lineWidth: 1.5) }
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded {
            switch $0 {
            case .first: onOLEDDoubleTap?()
            case .second: onOLED?()
            }
        })
        .accessibilityLabel("OLED 小屏")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOLED?() }
        .accessibilityAction(named: Text("切换 OLED 槽位")) { onOLEDDoubleTap?() }
        .position(x: rect.midX, y: rect.midY)
    }

    private func dial(in bounds: CGRect) -> some View {
        let diameter = min(bounds.width, bounds.height) * 0.84
        return Button { onKnob?() } label: {
            Circle()
                .fill(RadialGradient(colors: theme.chassis, center: .topLeading, startRadius: 0, endRadius: diameter))
                .overlay { Circle().strokeBorder(knobSelected ? theme.pink : .white.opacity(0.29), lineWidth: 1.5) }
                .overlay(alignment: .top) {
                    Capsule().fill(theme.pink).frame(width: 3, height: diameter * 0.18).padding(.top, diameter * 0.17)
                }
                .frame(width: diameter, height: diameter)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 3)
        }
        .buttonStyle(.plain)
        .disabled(onKnob == nil)
        .accessibilityLabel("三向旋钮")
        .position(x: bounds.midX, y: bounds.midY)
    }

    private func paintGesture(unit: CGFloat, origin: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { value in
            let start = paintLocation ?? value.location
            let distance = hypot(value.location.x - start.x, value.location.y - start.y)
            let steps = max(1, Int(ceil(distance / max(1, unit / 3))))
            for step in 1...steps {
                let fraction = Double(step) / Double(steps)
                let point = CGPoint(x: start.x + (value.location.x - start.x) * fraction,
                                    y: start.y + (value.location.y - start.y) * fraction)
                if let key = layout.keys.first(where: { pixelRect($0.rect, unit: unit, origin: origin).contains(point) }),
                   key.id != lastPainted {
                    lastPainted = key.id
                    onKey(key)
                }
            }
            paintLocation = value.location
        }.onEnded { _ in
            lastPainted = nil
            paintLocation = nil
            onPaintFinished()
        }
    }

    private func pixelRect(_ rect: RectU, unit: Double, origin: CGPoint) -> CGRect {
        CGRect(x: origin.x + rect.x * unit, y: origin.y + rect.y * unit, width: rect.w * unit, height: rect.h * unit)
    }
}

extension Color {
    init(rgb: RGB) {
        self.init(.sRGB, red: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255)
    }

    var rgb: RGB {
        let color = NSColor(self).usingColorSpace(.sRGB) ?? .black
        func byte(_ value: CGFloat) -> UInt8 { UInt8(clamping: Int((value * 255).rounded())) }
        return RGB(byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
    }
}

private struct OledScreenSurface: View {
    let player: OledPreviewPlayer?

    var body: some View {
            if let oledPreview = player?.image {
                Image(decorative: oledPreview, scale: 1).resizable().interpolation(.none).scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(2)
            } else {
                Text("OLED").font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
    }
}
