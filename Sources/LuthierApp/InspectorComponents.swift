import MacRemap
import SwiftUI

extension View {
    func inspectorCard(_ theme: AppTheme, selected: Bool = false, radius: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(selected ? theme.accent.opacity(0.12) : theme.text.opacity(0.045), in: shape)
            .overlay { shape.strokeBorder(selected ? theme.accent.opacity(0.85) : theme.line) }
            .contentShape(shape)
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
            .textFieldStyle(.roundedBorder)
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
                        .foregroundStyle(active ? theme.accent : theme.text)
                        .background(active ? theme.accent.opacity(0.16) : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(disabled(value))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(theme.plate.opacity(0.44), in: Capsule())
        .overlay { Capsule().strokeBorder(theme.line) }
    }
}

struct InspectorActionTile: View {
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
                        .foregroundStyle(active ? theme.accent : theme.text)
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
                Button("打开辅助功能设置") { openAccessibilitySettings() }.buttonStyle(.link)
            }
        }
        .padding(12)
        .inspectorCard(theme)
    }
}
