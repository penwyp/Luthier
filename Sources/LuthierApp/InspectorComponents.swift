import KeyboardKit
import MacRemap
import SwiftUI

extension View {
    func inspectorCard(_ theme: AppTheme, selected: Bool = false, radius: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(selected ? theme.accent.opacity(0.12) : theme.text.opacity(0.045), in: shape)
            .overlay { shape.strokeBorder(selected ? theme.accent.opacity(0.85) : theme.line) }
            .contentShape(shape)
    }

    func fieldSurface<S: InsettableShape>(_ theme: AppTheme, in shape: S, highlighted: Bool = false) -> some View {
        background(theme.text.opacity(0.05), in: shape)
            .background(theme.surface.opacity(0.75), in: shape)
            .overlay { shape.strokeBorder(highlighted ? theme.accent.opacity(0.7) : theme.line) }
            .contentShape(shape)
    }
}

struct ThemedSelectMenu<Value: Hashable>: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false
    private let label: String
    private let options: [Value]
    @Binding private var selection: Value
    private let icon: String?
    private let compact: Bool
    private let title: (Value) -> String

    init(_ label: String, options: [Value], selection: Binding<Value>, icon: String? = nil,
         compact: Bool = false, title: @escaping (Value) -> String) {
        self.label = label
        self.options = options
        _selection = selection
        self.icon = icon
        self.compact = compact
        self.title = title
    }

    var body: some View {
        let highlighted = hovered && isEnabled
        Menu {
            ForEach(options, id: \.self) { value in
                Button {
                    if value != selection { selection = value }
                } label: {
                    if selection == value { Label(title(value), systemImage: "checkmark") }
                    else { Text(title(value)) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).foregroundStyle(theme.accent) }
                Text(title(selection)).lineLimit(1).minimumScaleFactor(0.85)
                if !compact { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(highlighted ? theme.accentText : theme.muted)
            }
            .foregroundStyle(theme.text)
            .font(.system(size: compact ? 11 : 12, weight: .medium))
            .padding(.horizontal, compact ? 8 : 11)
            .frame(minHeight: compact ? 24 : 28)
            .fieldSurface(theme, in: Capsule(), highlighted: highlighted)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovered = $0 }
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel(label)
        .accessibilityValue(title(selection))
    }
}

struct HSBColor: Equatable {
    var hue: Double
    var saturation: Double
    var brightness: Double

    var rgb: RGB {
        let sector = (hue - floor(hue)) * 6
        let fraction = sector - floor(sector)
        func byte(_ value: Double) -> UInt8 {
            UInt8((min(1, max(0, value)) * 255).rounded())
        }
        let high = byte(brightness)
        let low = byte(brightness * (1 - saturation))
        let rising = byte(brightness * (1 - saturation * (1 - fraction)))
        let falling = byte(brightness * (1 - saturation * fraction))
        switch sector {
        case ..<1: return RGB(high, rising, low)
        case ..<2: return RGB(falling, high, low)
        case ..<3: return RGB(low, high, rising)
        case ..<4: return RGB(low, falling, high)
        case ..<5: return RGB(rising, low, high)
        default: return RGB(high, low, falling)
        }
    }
}

extension HSBColor {
    init(rgb: RGB) {
        let red = Double(rgb.red), green = Double(rgb.green), blue = Double(rgb.blue)
        let peak = max(red, green, blue)
        let delta = peak - min(red, green, blue)
        brightness = peak / 255
        saturation = peak == 0 ? 0 : delta / peak
        if delta == 0 {
            hue = 0
        } else if peak == red {
            hue = (green - blue) / delta / 6
            if hue < 0 { hue += 1 }
        } else if peak == green {
            hue = (2 + (blue - red) / delta) / 6
        } else {
            hue = (4 + (red - green) / delta) / 6
        }
    }
}

enum ColorHex {
    static func format(_ rgb: RGB) -> String {
        String(format: "#%02X%02X%02X", rgb.red, rgb.green, rgb.blue)
    }

    static func parse(_ string: String) -> RGB? {
        var cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.utf8.count == 6, cleaned.allSatisfy(\.isHexDigit),
              let value = UInt32(cleaned, radix: 16) else { return nil }
        return RGB(UInt8(value / 65536), UInt8(value / 256 % 256), UInt8(value % 256))
    }
}

struct ThemedColorPicker: View {
    static let defaultSwatches = [
        RGB(255, 63, 94), RGB(255, 142, 49), RGB(255, 222, 74), RGB(122, 240, 72),
        RGB(0, 222, 157), RGB(0, 229, 255), RGB(19, 142, 255), RGB(83, 80, 255),
        RGB(164, 76, 255), RGB(255, 46, 147), RGB(255, 255, 255), RGB(0, 0, 0),
    ]

    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false
    @State private var isOpen = false
    @Binding private var selection: Color
    private let title: String
    private let compact: Bool
    private let swatches: [RGB]

    init(title: String, selection: Binding<Color>, compact: Bool = false, swatches: [RGB] = Self.defaultSwatches) {
        self.title = title
        _selection = selection
        self.compact = compact
        self.swatches = swatches
    }

    var body: some View {
        let highlighted = isEnabled && (hovered || isOpen)
        let hex = ColorHex.format(selection.rgb)
        Button { isOpen = true } label: {
            if compact {
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                shape.fill(selection)
                    .overlay {
                        shape.inset(by: 1).strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                        )
                    }
                    .overlay { shape.strokeBorder(theme.text.opacity(0.22)) }
                    .overlay { if highlighted { shape.inset(by: -1).strokeBorder(theme.accent, lineWidth: 2) } }
                    .frame(minWidth: 28, maxWidth: .infinity, minHeight: 26)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(shape)
            } else {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4).fill(selection)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(theme.text.opacity(0.22)) }
                        .frame(width: 16, height: 16)
                    Text(hex).font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.text).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(highlighted ? theme.accentText : theme.muted)
                }
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .fieldSurface(theme, in: Capsule(), highlighted: highlighted)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel(title)
        .accessibilityValue(hex)
        .help("\(title) · \(hex)")
        .popover(isPresented: $isOpen, arrowEdge: .leading) {
            ColorPickerPopover(selection: $selection, swatches: swatches)
        }
    }
}

private struct ColorPickerPopover: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Binding private var selection: Color
    @State private var hsb: HSBColor
    @State private var hexText: String
    private let swatches: [RGB]

    init(selection: Binding<Color>, swatches: [RGB]) {
        _selection = selection
        self.swatches = swatches
        let rgb = selection.wrappedValue.rgb
        _hsb = State(initialValue: HSBColor(rgb: rgb))
        _hexText = State(initialValue: ColorHex.format(rgb))
    }

    var body: some View {
        VStack(spacing: 12) {
            saturationBoard
            hueBar
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7).fill(selection)
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(theme.text.opacity(0.22)) }
                    .frame(width: 28, height: 28)
                TextField("#RRGGBB", text: $hexText)
                    .font(.system(size: 12, design: .monospaced))
                    .textFieldStyle(ThemedTextFieldStyle())
                    .accessibilityLabel("十六进制颜色")
                    .onChange(of: hexText) { applyHex() }
                    .onSubmit {
                        applyHex()
                        hexText = ColorHex.format(hsb.rgb)
                    }
                StudioChip(title: "完成", selected: true, compact: true) { dismiss() }
                    .fixedSize()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                ForEach(swatches.indices, id: \.self) { index in
                    let rgb = swatches[index]
                    Button { select(HSBColor(rgb: rgb)) } label: {
                        RoundedRectangle(cornerRadius: 6).fill(Color(rgb: rgb))
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.text.opacity(0.22)) }
                            .frame(height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ColorHex.format(rgb))
                }
            }
        }
        .padding(12)
        .frame(width: 236)
        .foregroundStyle(theme.text)
        .background(theme.surface)
        .onExitCommand { dismiss() }
        .onChange(of: selection) { _, color in
            let rgb = color.rgb
            // Keep the unrounded drag position and hue, even when the color becomes gray or black.
            if rgb != hsb.rgb {
                hsb = HSBColor(rgb: rgb)
                hexText = ColorHex.format(rgb)
            }
        }
    }

    private var cursor: some View {
        Circle().strokeBorder(.black.opacity(0.75), lineWidth: 4)
            .overlay { Circle().inset(by: 1).strokeBorder(.white, lineWidth: 2) }
            .frame(width: 16, height: 16)
            .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
            .allowsHitTesting(false)
    }

    private var saturationBoard: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let hue = Color(hue: hsb.hue, saturation: 1, brightness: 1)
            LinearGradient(colors: [.white, hue], startPoint: .leading, endPoint: .trailing)
                .overlay { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom) }
                .clipShape(.rect(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(theme.line) }
                .overlay {
                    cursor.position(x: hsb.saturation * size.width, y: (1 - hsb.brightness) * size.height)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    var color = hsb
                    color.saturation = min(1.0, max(0.0, Double(drag.location.x / size.width)))
                    color.brightness = min(1.0, max(0.0, 1.0 - Double(drag.location.y / size.height)))
                    select(color)
                })
        }
        .frame(height: 132)
    }

    private var hueBar: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let colors = (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) }
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                .clipShape(Capsule())
                .overlay { Capsule().strokeBorder(theme.line) }
                .overlay { cursor.position(x: hsb.hue * size.width, y: size.height / 2) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    var color = hsb
                    color.hue = min(1, max(0, drag.location.x / size.width))
                    select(color)
                })
        }
        .frame(height: 14)
    }

    private func select(_ color: HSBColor) {
        hsb = color
        let rgb = color.rgb
        hexText = ColorHex.format(rgb)
        if selection.rgb != rgb { selection = Color(rgb: rgb) }
    }

    private func applyHex() {
        guard let rgb = ColorHex.parse(hexText), rgb != hsb.rgb else { return }
        hsb = HSBColor(rgb: rgb)
        selection = Color(rgb: rgb)
    }
}

struct ThemedStepper<Value: FixedWidthInteger>: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    private let label: String
    @Binding private var value: Value
    private let range: ClosedRange<Value>
    private let valueLabel: (Value) -> String

    init(_ label: String, value: Binding<Value>, in range: ClosedRange<Value>,
         valueLabel: @escaping (Value) -> String) {
        self.label = label
        _value = value
        self.range = range
        self.valueLabel = valueLabel
    }

    var body: some View {
        HStack(spacing: 0) {
            stepButton(increase: false)
            theme.line.frame(width: 1, height: 14)
            Text(valueLabel(value))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.text).lineLimit(1)
                .frame(minWidth: 34).padding(.horizontal, 6)
            theme.line.frame(width: 1, height: 14)
            stepButton(increase: true)
        }
        .clipShape(Capsule())
        .fieldSurface(theme, in: Capsule())
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueLabel(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(increase: true)
            case .decrement: adjust(increase: false)
            @unknown default: break
            }
        }
    }

    private func stepButton(increase: Bool) -> some View {
        Button { adjust(increase: increase) } label: {
            Image(systemName: increase ? "plus" : "minus")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.enabled)
        .buttonStyle(StepButtonStyle())
        .disabled(!isEnabled || (increase ? value >= range.upperBound : value <= range.lowerBound))
    }

    private func adjust(increase: Bool) {
        guard isEnabled else { return }
        guard range.contains(value) else {
            value = min(max(value, range.lowerBound), range.upperBound)
            return
        }
        if increase, value < range.upperBound { value += 1 }
        if !increase, value > range.lowerBound { value -= 1 }
    }
}

private struct StepButtonStyle: ButtonStyle {
    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovered && isEnabled ? theme.accentText : theme.text)
            .background(theme.accent.opacity(configuration.isPressed ? 0.24 : hovered && isEnabled ? 0.1 : 0))
            .opacity(isEnabled ? 1 : 0.32)
            .onHover { hovered = $0 }
    }
}

struct ThemedPrimaryButton: View {
    private let button: ThemedActionButton

    init(_ title: String, icon: String? = nil, fullWidth: Bool = false, action: @escaping () -> Void) {
        button = ThemedActionButton(title: title, icon: icon, primary: true, fullWidth: fullWidth, action: action)
    }

    var body: some View { button }
}

struct ThemedSecondaryButton: View {
    private let button: ThemedActionButton

    init(_ title: String, icon: String? = nil, fullWidth: Bool = false, action: @escaping () -> Void) {
        button = ThemedActionButton(title: title, icon: icon, primary: false, fullWidth: fullWidth, action: action)
    }

    var body: some View { button }
}

private struct ThemedActionButton: View {
    let title: String
    let icon: String?
    let primary: Bool
    let fullWidth: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let icon { Label(title, systemImage: icon) }
            else { Text(title) }
        }
        .buttonStyle(ThemedActionStyle(primary: primary, fullWidth: fullWidth))
    }
}

private struct ThemedActionStyle: ButtonStyle {
    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let primary: Bool
    let fullWidth: Bool

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = hovered && isEnabled
        let foreground = primary ? (theme.isDark ? theme.plate : .white) : theme.text
        let edge = primary ? Color.white.opacity(0.32) : highlighted ? theme.accent.opacity(0.65) : theme.line
        configuration.label
            .font(.system(size: 12, weight: primary ? .semibold : .medium))
            .lineLimit(1).minimumScaleFactor(0.85)
            .foregroundStyle(foreground)
            .padding(.horizontal, primary ? 14 : 10)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: primary ? 32 : 28)
            .background {
                if primary {
                    Capsule().fill(theme.accent)
                        .overlay {
                            LinearGradient(colors: theme.isDark ? [.white.opacity(0.2), .black.opacity(0.08)]
                                           : [.black.opacity(0.1), .black.opacity(0.24)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                                .clipShape(Capsule())
                        }
                        .shadow(color: theme.accent.opacity(highlighted ? 0.32 : 0.18), radius: 6, y: 2)
                } else {
                    Capsule().fill(theme.surface.opacity(0.75))
                }
            }
            .overlay { Capsule().strokeBorder(edge) }
            .contentShape(Capsule())
            .brightness(configuration.isPressed ? -0.08 : highlighted && primary ? 0.035 : 0)
            .opacity(isEnabled ? 1 : 0.42)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isEnabled)
            .onHover { hovered = $0 }
    }
}

struct ThemedCollapsibleSection<Content: View>: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    private let title: String
    private let icon: String?
    private let status: String?
    private let active: Bool
    private let isExpanded: Binding<Bool>?
    private let content: Content

    init(_ title: String, icon: String? = nil, status: String? = nil, active: Bool = false,
         isExpanded: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.status = status
        self.active = active
        self.isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        let expansion = isExpanded ?? $expanded
        VStack(alignment: .leading, spacing: 10) {
            Button { expansion.wrappedValue.toggle() } label: {
                HStack(spacing: 8) {
                    StudioSectionTitle(title: title, icon: icon)
                    Spacer(minLength: 0)
                    if let status {
                        Text(status).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(active ? theme.accentText : theme.muted)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background((active ? theme.accent : theme.text).opacity(0.1), in: Capsule())
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.muted)
                        .rotationEffect(.degrees(expansion.wrappedValue ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expansion.wrappedValue)
                }
                .frame(minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(expansion.wrappedValue ? "已展开" : "已折叠")
            if expansion.wrappedValue { content.transition(.identity) }
        }
        .padding(12)
        .inspectorCard(theme, radius: 12)
    }
}

struct ThemedTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<_Label>) -> some View {
        configuration.textFieldStyle(.plain).modifier(TextFieldSurface())
    }

    private struct TextFieldSurface: ViewModifier {
        @Environment(\.studioTheme) private var theme
        @Environment(\.isFocused) private var focused

        func body(content: Content) -> some View {
            content
                .foregroundStyle(theme.text)
                .padding(.horizontal, 10).frame(minHeight: 28)
                .fieldSurface(theme, in: RoundedRectangle(cornerRadius: 9), highlighted: focused)
        }
    }
}

struct InspectorSection<Content: View, Accessory: View>: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    let icon: String?
    let content: Content
    let accessory: Accessory

    init(_ title: String, icon: String? = nil, @ViewBuilder content: () -> Content,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.icon = icon
        self.content = content()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StudioSectionTitle(title: title, icon: icon)
                Spacer(minLength: 4)
                accessory
            }
            content
        }
        .padding(12)
        .inspectorCard(theme, radius: 12)
    }
}

struct InspectorFormGrid<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) { content }
            .font(.system(size: 12))
            .controlSize(.small)
            .toggleStyle(.switch)
            .textFieldStyle(ThemedTextFieldStyle())
    }
}

struct FormRow<Control: View>: View {
    @Environment(\.studioTheme) private var theme
    let label: String
    let control: Control

    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    var body: some View {
        GridRow {
            Text(label).foregroundStyle(theme.muted).frame(width: 76, alignment: .leading)
            control.labelsHidden().frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
    }
}

struct SegmentedControlRow<Value: Hashable>: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered: Value?
    @Environment(\.studioTheme) private var theme
    let options: [Value]
    @Binding var selection: Value
    var disabled: (Value) -> Bool = { _ in false }
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { value in
                let active = value == selection
                Button { selection = value } label: {
                    Text(title(value)).font(.system(size: 11, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 26)
                        .foregroundStyle(active ? theme.accentText : theme.text)
                        .background(active ? theme.accent.opacity(0.16) : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(disabled(value))
                .opacity(isEnabled && !disabled(value) ? 1 : 0.42)
                .overlay {
                    if isEnabled && !disabled(value) && hovered == value {
                        Capsule().strokeBorder(theme.accent.opacity(0.55))
                    }
                }
                .onHover { inside in
                    if inside { hovered = value } else if hovered == value { hovered = nil }
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(theme.plate.opacity(0.44), in: Capsule())
        .overlay { Capsule().strokeBorder(theme.line) }
    }
}

struct InspectorActionTile: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false
    @Environment(\.studioTheme) private var theme
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(theme.accent).frame(width: 17)
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 12, weight: .medium))
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 36)
            .inspectorCard(theme)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.42)
        .overlay {
            if hovered && isEnabled { RoundedRectangle(cornerRadius: 10).strokeBorder(theme.accent.opacity(0.55)) }
        }
        .onHover { hovered = $0 }
    }
}

struct ModifierButtonGroup: View {
    @Environment(\.studioTheme) private var theme
    @Binding var selection: MacModifiers

    var body: some View {
        HStack(spacing: 4) {
            ForEach([MacModifiers.control, .option, .shift, .command], id: \.self) { flag in
                let active = selection.contains(flag)
                Button { selection.formSymmetricDifference(flag) } label: {
                    Text(flag.label).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(active ? theme.accentText : theme.text)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .inspectorCard(theme, selected: active, radius: 7)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(flag == .control ? "Control" : flag == .option ? "Option" : flag == .shift ? "Shift" : "Command")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

struct KeyBadges: View {
    @Environment(\.studioTheme) private var theme
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys.indices, id: \.self) { index in
                Text(keys[index]).lineLimit(1).minimumScaleFactor(0.8)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6).frame(minWidth: 24, minHeight: 28)
                    .background(theme.surface, in: .rect(cornerRadius: 6))
                    .inspectorCard(theme, radius: 6)
                    .help(keys[index])
            }
        }
    }
}

struct MappingHeroCard<Diagnostic: View>: View {
    @Environment(\.studioTheme) private var theme
    let input: [String]
    let target: String
    let context: String
    let result: MappingApplyResult?
    @Binding var testing: Bool
    @ViewBuilder var diagnostic: Diagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                KeyBadges(keys: input).layoutPriority(1)
                Image(systemName: "arrow.right").foregroundStyle(theme.accent)
                KeyBadges(keys: [target])
            }
            HStack {
                Text([context, result?.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(theme.accent.opacity(0.09), in: .rect(cornerRadius: 8))
                Spacer(minLength: 0)
                StudioChip(title: "测试", icon: "waveform", compact: true) { testing = true }
                    .fixedSize()
                    .popover(isPresented: $testing) { diagnostic }
            }
            if result == .savedAwaitingPermission {
                ThemedSecondaryButton("打开辅助功能设置", icon: "hand.raised") { openAccessibilitySettings() }
            }
        }
        .padding(12)
        .inspectorCard(theme)
    }
}
