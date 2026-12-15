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

private extension EnvironmentValues {
    @Entry var stageDisplay: DisplaySpec?
}

struct KeyboardStage: View {
    static let maxUnit: CGFloat = 54
    @Environment(\.studioTheme) private var theme
    @Environment(\.studioWorkspaceVisible) private var workspaceVisible
    let studio: StudioModel
    let template: KeyboardTemplate
    let canvas: KeycapCanvas
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    private func scale(_ magnification: CGFloat) -> CGFloat {
        min(5, max(1, zoom * magnification))
    }

    var body: some View {
        GeometryReader { proxy in
            let padding = min(22, max(6, min(proxy.size.width, proxy.size.height) * 0.035))
            let rim = padding * 0.4
            let spacing = padding * 0.55
            let headerHeight: CGFloat = 24
            let chrome = (padding + rim) * 2
            let available = CGSize(width: max(0, proxy.size.width - chrome),
                                   height: max(0, proxy.size.height - chrome - spacing - headerHeight))
            let fit = KeyboardProjection(bounds: template.layout.boundingBox, fitting: available, maxUnit: Self.maxUnit)
            let factor = scale(pinch)
            VStack(spacing: spacing) {
                header.frame(width: fit.size.width + 2 * rim, height: headerHeight)
                // Real layout dimensions change with magnification. Native two-finger
                // scrolling pans without taking over one-finger painting or selection.
                ScrollView([.horizontal, .vertical]) {
                    canvas
                        .environment(\.stageDisplay, template.oled)
                        .environment(\.stageAnimationEnabled, workspaceVisible && studio.shouldAnimateUI)
                        .frame(width: fit.size.width * factor, height: fit.size.height * factor)
                        .padding(rim)
                }
                .defaultScrollAnchor(.center)
                .scrollIndicators(.hidden)
                .scrollDisabled(factor == 1)
                .frame(width: fit.size.width + 2 * rim, height: fit.size.height + 2 * rim)
                .background(theme.plate)
                .clipShape(.rect(cornerRadius: 13))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(theme.line).allowsHitTesting(false) }
                .contentShape(Rectangle())
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = scale($0.magnification) })
            }
            .frame(width: fit.size.width + 2 * rim, height: fit.size.height + 2 * rim + spacing + headerHeight)
            .padding(padding)
            .background(LinearGradient(colors: theme.chassis, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: .rect(cornerRadius: theme.isDark ? 19 : 23))
            .overlay { RoundedRectangle(cornerRadius: theme.isDark ? 19 : 23).strokeBorder(theme.line).allowsHitTesting(false) }
            .shadow(color: (theme.isDark ? Color.black : theme.pink).opacity(theme.isDark ? 0.57 : 0.22),
                    radius: 22, y: 16)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .onChange(of: template.id) { zoom = 1 }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(template.model)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(theme.text.opacity(0.92))
            Text(template.formFactor)
            Spacer(minLength: 0)
            if let firmware = studio.status.firmware { Text("FW \(firmware)") }
            // Some templates describe a real knob without a physical position.
            ForEach(Array(template.layout.resolvedKnobs.enumerated()), id: \.element.id) { index, knob in
                if knob.rect == nil {
                    StageKnob(knob: knob, number: index + 1, diameter: 20,
                              selected: canvas.selectedKnobID == knob.id, onKnob: canvas.onKnob)
                }
            }
            Button { zoom = 1 } label: {
                HStack(spacing: 5) {
                    Text("\(Int((scale(pinch) * 100).rounded()))%").monospacedDigit()
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }
                .foregroundStyle(theme.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复位键盘视图")
            .help("捏合放大，双指滚动平移，点按复位")
            .layoutPriority(1)
            Capsule().fill(theme.accent).frame(width: 12, height: 3).shadow(color: theme.accent, radius: 5)
        }
        .lineLimit(1)
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(theme.muted)
        .padding(.horizontal, 4)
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
    @Environment(\.stageDisplay) private var display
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
    var selectedKnobID: String?
    var onOLED: (() -> Void)?
    var onOLEDDoubleTap: (() -> Void)?
    var onKnob: ((String) -> Void)?
    var onPaintFinished: () -> Void = {}
    var onKey: (KeyDescriptor) -> Void = { _ in }

    @State private var lastPainted: String?
    @State private var paintLocation: CGPoint?
    @State private var hoveredKey: String?

    var body: some View {
        GeometryReader { geometry in
            let projection = KeyboardProjection(bounds: layout.boundingBox, fitting: geometry.size)
            let keys = layout.keys.map(projection.place)
            let board = CGRect(origin: .zero, size: geometry.size)
            let viewport = geometry.bounds(of: .scrollView) ?? board
            // Keep the drawing surface near viewport size even on large Retina
            // displays at full zoom. Allow for a shadow just outside each cap.
            let surface = viewport.insetBy(dx: -16, dy: -16).intersection(board)
            ZStack(alignment: .topLeading) {
                if !surface.isEmpty {
                    Canvas { context, _ in
                        let offset = CGAffineTransform(translationX: -surface.minX, y: -surface.minY)
                        for placement in keys where surface.intersects(placement.rect.applying(placement.transform)) {
                            var cap = context
                            cap.concatenate(placement.transform.concatenating(offset))
                            draw(placement.key, in: placement.rect, context: cap)
                        }
                    }
                    .frame(width: surface.width, height: surface.height)
                    .offset(x: surface.minX, y: surface.minY)
                    .accessibilityHidden(true)
                }
                if mode == .paint {
                    Color.clear.contentShape(Rectangle())
                        .gesture(paintGesture(keys: keys, unit: projection.unit, viewport: viewport))
                        .onDisappear(perform: finishPainting)
                }
                if mode == .keymapSelect { keySelection(keys) }
                if let screenRect = layout.oledRect { screen(in: projection.rect(screenRect)) }
                ForEach(Array(layout.resolvedKnobs.enumerated()), id: \.element.id) { index, knob in
                    if let source = knob.rect {
                        let bounds = projection.rect(source)
                        StageKnob(knob: knob, number: index + 1, diameter: min(bounds.width, bounds.height) * 0.9,
                                  selected: selectedKnobID == knob.id, onKnob: onKnob)
                            .position(x: bounds.midX, y: bounds.midY)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
    }

    private func keySelection(_ keys: [KeyPlacement]) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { location in
                if let hit = keys.first(where: { $0.contains(location) }) { onKey(hit.key) }
            }
            .onContinuousHover { phase in
                switch phase {
                case let .active(point): hoveredKey = keys.first(where: { $0.contains(point) })?.key.id
                case .ended: hoveredKey = nil
                }
            }
            .help(hoveredKey.flatMap { mappings[$0]?.accessibilityText } ?? "")
            .accessibilityChildren {
                ZStack(alignment: .topLeading) {
                    ForEach(keys, id: \.key.id) { placement in
                        let key = placement.key
                        let bounds = placement.rect.applying(placement.transform)
                        Button { onKey(key) } label: { Color.clear }
                            .buttonStyle(.plain)
                            .frame(width: bounds.width, height: bounds.height)
                            .position(x: bounds.midX, y: bounds.midY)
                            .accessibilityLabel(key.macLegend ?? key.label)
                            .accessibilityValue(mappings[key.id]?.accessibilityText ?? "")
                            .accessibilityAddTraits(selectedKey == key.id ? .isSelected : [])
                    }
                }
            }
    }

    private func draw(_ key: KeyDescriptor, in bounds: CGRect, context: GraphicsContext) {
        let side = min(bounds.width, bounds.height)
        let gap = min(1.5, max(0.75, side * 0.022))
        let rect = bounds.insetBy(dx: gap, dy: gap)
        let pressed = pressedKeys.contains(key.id)
        let bevelX = min(2.0, max(1.0, side * 0.036))
        let bevelTop = pressed ? bevelX * 1.3 : bevelX * 0.65
        let bevelBottom = pressed ? bevelX * 0.85 : bevelX * 1.55
        let radius = min(theme.isDark ? 8.5 : 10, side * 0.16)
        let active = selectedKey == key.id
        let combo = comboKeys.contains(key.id)
        let special = key.group == "accent" || key.group == "modifier" || key.fnReserved
        let rgb = colors[key.id]
        let light = pressed ? theme.accent : rgb.flatMap { $0 == RGB(0, 0, 0) ? nil : Color(rgb: $0) }
        let shell = Path(roundedRect: rect, cornerRadius: radius)
        let face = CGRect(x: rect.minX + bevelX, y: rect.minY + bevelTop,
                          width: max(1, rect.width - 2 * bevelX), height: max(1, rect.height - bevelTop - bevelBottom))
        let top = Path(roundedRect: face, cornerRadius: max(0, radius - bevelX))
        context.fill(shell, with: .color(theme.skirt))
        if let light {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: light.opacity(pressed ? 0.94 : 0.65), radius: 3.6 * bevelX))
                layer.stroke(shell, with: .color(light.opacity(pressed ? 1 : 0.74)), lineWidth: 1.1 * bevelX)
            }
        }
        context.fill(top, with: .linearGradient(Gradient(colors: theme.keyFace(special: special)),
                                                startPoint: CGPoint(x: face.midX, y: face.minY),
                                                endPoint: CGPoint(x: face.midX, y: face.maxY)))
        if let light {
            context.fill(top, with: .color(light.opacity(pressed ? 0.46 : (theme.isDark ? 0.42 : 0.30))))
            context.stroke(top, with: .linearGradient(Gradient(colors: [light, light.opacity(0.12)]),
                                                       startPoint: CGPoint(x: face.midX, y: face.minY),
                                                       endPoint: CGPoint(x: face.midX, y: face.midY)), lineWidth: 1.2)
        }
        context.stroke(top, with: .color(.white.opacity(theme.isDark ? 0.16 : light == nil ? 0.91 : 0.46)), lineWidth: 0.8)
        if active || combo { context.stroke(shell, with: .color(combo ? theme.accent : theme.pink), lineWidth: 1.5 * bevelX) }

        var lettering = context
        lettering.clip(to: top)
        legends(key, in: face, lit: light != nil, context: lettering)
    }

    private func legends(_ key: KeyDescriptor, in face: CGRect, lit: Bool, context: GraphicsContext) {
        let ink: Color = lit && theme.isDark ? .white : theme.text
        let secondary = lit && theme.isDark ? Color.white.opacity(0.88) : theme.muted
        let area = face.insetBy(dx: min(3, face.width * 0.07), dy: min(2, face.height * 0.04))
        guard min(area.width, area.height) >= 5 else { return }
        let mapping = mappings[key.id]
        let hasRoomForMapping = mapping != nil && area.height >= 18 && area.width >= 14
        let legend = hasRoomForMapping ? area.divided(atDistance: area.height * 0.53, from: .minYEdge).slice : area
        let mac = key.macLegend.flatMap { $0.isEmpty ? nil : $0 }
        if let mac, mac != key.label, legend.width >= 38, legend.height >= 24 {
            let rows = legend.divided(atDistance: legend.height * 0.52, from: .minYEdge)
            caption(key.label, in: rows.slice, size: 15, color: ink, context: context)
            caption(mac, in: rows.remainder, size: 13, color: secondary, context: context)
        } else if legend.width >= 19, legend.height >= 10 {
            let text = mode == .keymapSelect ? mac ?? key.label : key.label
            caption(text, in: legend, size: min(15, 0.4 * min(face.width, face.height)), color: ink, context: context)
        } else {
            let text = mac ?? key.label
            caption(String(text.prefix(1)), in: legend, size: 9, color: ink, context: context)
        }

        guard let mapping else { return }
        let diameter = min(4.5, min(area.width, area.height) * 0.15)
        let dot = Path(ellipseIn: CGRect(x: area.maxX - diameter, y: area.minY, width: diameter, height: diameter))
        if mapping.origin == .keyboard { context.fill(dot, with: .color(theme.accent)) }
        else { context.stroke(dot, with: .color(theme.accent), lineWidth: min(1, diameter / 3)) }
        guard hasRoomForMapping else { return }
        let detail = CGRect(x: area.minX, y: legend.maxY, width: area.width, height: area.maxY - legend.maxY)
        let center = CGPoint(x: detail.midX, y: detail.midY)
        let iconSize = min(detail.height, detail.width * 0.8, 20)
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
            let wide = detail.width >= iconSize + 28 && detail.height >= 11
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
            caption(title, in: detail, size: 11, color: theme.accentText, context: context)
        }
    }

    // Measure the actual glyphs, including multi-byte legends and wide CJK mappings.
    private func caption(_ text: String, in area: CGRect, size: CGFloat, color: Color, context: GraphicsContext) {
        guard !text.isEmpty else { return }
        let font = Font.system(size: min(size, area.height * 0.77), weight: .semibold)
        func resolve(_ string: String) -> GraphicsContext.ResolvedText {
            context.resolve(Text(verbatim: string).font(font).foregroundStyle(color))
        }
        let unlimited = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        var line = resolve(text)
        var measured = line.measure(in: unlimited)
        if measured.width * 0.75 > area.width, text.count > 1 {
            let count = max(1, Int(CGFloat(text.count) * area.width / measured.width) - 1)
            line = resolve(String(text.prefix(count)) + (count == 1 ? "" : "…"))
            measured = line.measure(in: unlimited)
        }
        let factor = min(1, area.width / max(1, measured.width), area.height / max(1, measured.height))
        var ink = context
        ink.translateBy(x: area.midX, y: area.midY)
        ink.scaleBy(x: factor, y: factor)
        ink.draw(line, at: .zero)
    }

    private func screen(in bounds: CGRect) -> some View {
        let gap = min(3, min(bounds.width, bounds.height) * 0.05)
        let rect = bounds.insetBy(dx: gap, dy: gap)
        return StageDisplay(spec: display, player: oledPreview, preset: nativePreset,
                            slotLabel: slotLabel, selected: oledSelected)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded {
                switch $0 {
                case .first: onOLEDDoubleTap?()
                case .second: onOLED?()
                }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(display?.kind == .dotMatrix ? "点阵屏" : "显示屏")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onOLED?() }
            .accessibilityAction(named: Text("切换屏幕槽位")) { onOLEDDoubleTap?() }
            .position(x: rect.midX, y: rect.midY)
    }

    private func paintGesture(keys: [KeyPlacement], unit: CGFloat, viewport: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { value in
            let start = paintLocation ?? value.location
            let distance = hypot(value.location.x - start.x, value.location.y - start.y)
            let steps = max(1, Int(ceil(distance / max(1, unit / 3))))
            for step in 1...steps {
                let fraction = Double(step) / Double(steps)
                let point = CGPoint(x: start.x + (value.location.x - start.x) * fraction,
                                    y: start.y + (value.location.y - start.y) * fraction)
                if viewport.contains(point), let key = keys.first(where: { $0.contains(point) })?.key,
                   key.id != lastPainted {
                    lastPainted = key.id
                    onKey(key)
                }
            }
            paintLocation = viewport.contains(value.location) ? value.location : nil
        }.onEnded { _ in finishPainting() }
    }

    private func finishPainting() {
        guard lastPainted != nil || paintLocation != nil else { return }
        lastPainted = nil
        paintLocation = nil
        onPaintFinished()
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
