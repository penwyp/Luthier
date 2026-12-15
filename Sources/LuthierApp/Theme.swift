import SwiftUI

enum AppTheme: String, CaseIterable {
    case obsidianPro, sakuraCream

    var isDark: Bool { self == .obsidianPro }
    var title: String { isDark ? "暗黑 · Obsidian Pro" : "甜美 · Sakura Cream" }
    var scheme: ColorScheme { isDark ? .dark : .light }
    var accent: Color { isDark ? Color(rgb: .init(0, 229, 255)) : Color(rgb: .init(168, 85, 247)) }
    var pink: Color { isDark ? Color(rgb: .init(255, 46, 147)) : Color(rgb: .init(244, 91, 147)) }
    var accentText: Color { isDark ? accent : Color(rgb: .init(105, 38, 154)) }
    var emphasisText: Color { isDark ? pink : Color(rgb: .init(161, 34, 88)) }
    var text: Color { isDark ? Color(rgb: .init(238, 242, 248)) : Color(rgb: .init(70, 50, 64)) }
    var muted: Color { isDark ? Color(rgb: .init(151, 164, 185)) : Color(rgb: .init(115, 84, 105)) }
    var line: Color { isDark ? .white.opacity(0.12) : pink.opacity(0.24) }
    var surface: Color { isDark ? Color(rgb: .init(21, 25, 36)) : Color(rgb: .init(255, 248, 252)) }
    var plate: Color { isDark ? Color(rgb: .init(8, 10, 16)) : Color(rgb: .init(240, 215, 227)) }
    var skirt: Color { isDark ? Color(rgb: .init(13, 16, 23)) : Color(rgb: .init(229, 188, 208)) }
    var chassis: [Color] {
        isDark ? [.init(rgb: .init(36, 42, 58)), .init(rgb: .init(13, 16, 23))]
               : [.white, .init(rgb: .init(248, 223, 236))]
    }

    func keyFace(special: Bool) -> [Color] {
        if isDark {
            return special ? [.init(rgb: .init(54, 34, 54)), .init(rgb: .init(31, 24, 36))]
                           : [.init(rgb: .init(41, 47, 63)), .init(rgb: .init(24, 28, 39))]
        }
        return special ? [.init(rgb: .init(255, 234, 244)), .init(rgb: .init(246, 207, 224))]
                       : [.white, .init(rgb: .init(255, 243, 250))]
    }

    var background: some View {
        ZStack {
            LinearGradient(colors: isDark
                           ? [.init(rgb: .init(8, 10, 15)), .init(rgb: .init(17, 19, 32))]
                           : [.init(rgb: .init(255, 243, 247)), .init(rgb: .init(241, 234, 255))],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [pink.opacity(isDark ? 0.17 : 0.24), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 670)
            RadialGradient(colors: [accent.opacity(isDark ? 0.10 : 0.11), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 480)
        }
    }
}

extension EnvironmentValues {
    @Entry var studioTheme = AppTheme.obsidianPro
    @Entry var studioWorkspaceVisible = true
}

struct StudioChip: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false
    @Environment(\.studioTheme) private var theme
    let title: String
    var icon: String?
    var selected = false
    var emphasized = false
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                if !title.isEmpty { Text(title).lineLimit(1) }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(emphasized ? theme.emphasisText : selected ? theme.accentText : theme.text)
            .padding(.horizontal, compact ? 6 : 10)
            .padding(.vertical, compact ? 4 : 7)
            .background((emphasized ? theme.pink : selected ? theme.accent : theme.surface)
                .opacity(emphasized || selected ? 0.14 : 0.65), in: Capsule())
            .overlay { Capsule().strokeBorder(hovered && isEnabled ? theme.accent.opacity(0.74) : selected ? theme.accent.opacity(0.52) : theme.line) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .opacity(isEnabled ? 1 : 0.42)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StudioSectionTitle: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).foregroundStyle(theme.pink) }
            Text(title).fontWeight(.semibold)
        }
        .font(.system(size: 13))
        .foregroundStyle(theme.text)
    }
}

struct StudioPanel<Content: View>: View {
    @Environment(\.studioTheme) private var theme
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .background(theme.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(theme.line) }
    }
}

struct StudioWorkspace<Toolbar: View, Stage: View, Workbench: View, Inspector: View, Footer: View>: View {
    let toolbar: Toolbar
    let stage: Stage
    let workbench: Workbench
    let inspector: Inspector
    let inspectorFooter: Footer

    init(@ViewBuilder toolbar: () -> Toolbar, @ViewBuilder stage: () -> Stage,
         @ViewBuilder workbench: () -> Workbench, @ViewBuilder inspector: () -> Inspector,
         @ViewBuilder inspectorFooter: () -> Footer = { EmptyView() }) {
        self.toolbar = toolbar()
        self.stage = stage()
        self.workbench = workbench()
        self.inspector = inspector()
        self.inspectorFooter = inspectorFooter()
    }

    var body: some View {
        GeometryReader { bounds in
            let innerHeight = max(0, bounds.size.height - 30)
            let toolbarHeight: CGFloat = 36
            let spacing: CGFloat = 12
            let workbenchHeight: CGFloat = min(204, max(136, (innerHeight * 0.27).rounded()))
            let stageHeight = max(220, innerHeight - toolbarHeight - workbenchHeight - spacing * 2)
            let inspectorWidth: CGFloat = bounds.size.width < 1180 ? 344 : bounds.size.width < 1440 ? 368 : 376
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: spacing) {
                    toolbar.frame(maxWidth: .infinity, minHeight: toolbarHeight, maxHeight: toolbarHeight, alignment: .leading)
                    stage.frame(maxWidth: .infinity, minHeight: stageHeight, maxHeight: stageHeight)
                    // Reserve the same slot even when the workbench builder returns no views.
                    ZStack(alignment: .top) {
                        Color.clear
                        workbench
                    }
                    .frame(maxWidth: .infinity, minHeight: workbenchHeight, maxHeight: workbenchHeight, alignment: .top)
                }
                .frame(width: max(0, bounds.size.width - 30 - 14 - inspectorWidth), height: innerHeight, alignment: .topLeading)
                StudioPanel(padding: 0) {
                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) { inspector }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                        .scrollIndicators(.hidden, axes: .vertical)
                        inspectorFooter
                    }
                    .clipShape(.rect(cornerRadius: 16))
                }
                .frame(width: inspectorWidth)
            }
            .padding(15)
        }
    }
}
