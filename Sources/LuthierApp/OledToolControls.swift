import SwiftUI

/// A single control size and material for OLED workspaces, independent of the other studios.
enum OledToolRole: Equatable {
    case primary, secondary, icon
}

struct OledToolButtonStyle: ButtonStyle {
    let role: OledToolRole
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        OledToolSurface(role: role, pressed: configuration.isPressed, fullWidth: fullWidth) { configuration.label }
    }
}

struct OledToolMenuLabel: View {
    let title: String
    let icon: String
    var iconOnly = false

    var body: some View {
        OledToolSurface(role: iconOnly ? .icon : .secondary) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                if !iconOnly {
                    Text(title)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
            }
        }
        .accessibilityLabel(title)
    }
}

private struct OledToolSurface<Content: View>: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    let role: OledToolRole
    var pressed = false
    var fullWidth = false
    @ViewBuilder let content: Content

    var body: some View {
        let highlight = role == .primary || pressed || hovered
        let shape = RoundedRectangle(cornerRadius: 7)
        content
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(role == .primary ? theme.accentText : theme.text)
            .padding(.horizontal, role == .icon ? 0 : 9)
            .frame(minWidth: role == .icon ? 28 : 0, maxWidth: fullWidth ? .infinity : nil, minHeight: 28)
            .background {
                shape.fill(theme.surface.opacity(0.82))
                    .overlay { if highlight { shape.fill(theme.accent.opacity(pressed ? 0.20 : 0.11)) } }
            }
            .overlay { shape.strokeBorder(highlight ? theme.accent.opacity(0.44) : theme.line) }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.42)
            .onHover { hovered = $0 && enabled }
    }
}

struct OledToolSegments<Value: Hashable>: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { value in
                let active = selection == value
                Button { selection = value } label: {
                    Text(title(value))
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .lineLimit(1).padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .background(active ? theme.accent.opacity(0.16) : .clear, in: .rect(cornerRadius: 5))
                        .foregroundStyle(active ? theme.accentText : theme.muted)
                        .contentShape(.rect(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(theme.plate.opacity(0.55), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line) }
        .opacity(enabled ? 1 : 0.52)
    }
}

extension View {
    func oledToolButton(_ role: OledToolRole = .secondary, fullWidth: Bool = false) -> some View {
        buttonStyle(OledToolButtonStyle(role: role, fullWidth: fullWidth))
    }

    func oledToolMenu() -> some View {
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}
