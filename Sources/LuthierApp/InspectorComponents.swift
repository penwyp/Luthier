import MacRemap
import SwiftUI

extension View {
    func inspectorCard(_ theme: AppTheme, selected: Bool = false, radius: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(selected ? theme.accent.opacity(0.12) : theme.text.opacity(0.045), in: shape)
            .overlay { shape.strokeBorder(selected ? theme.accent.opacity(0.85) : theme.line) }
            .contentShape(shape)
    }

    fileprivate func fieldSurface<S: InsettableShape>(_ theme: AppTheme, in shape: S, highlighted: Bool = false) -> some View {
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
