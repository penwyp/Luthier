import AppKit
import KeyboardKit
import MacRemap
import SwiftUI

enum ActionChoice: Hashable {
    case action(MacAction)
    case original, restore, record, otherApp, shortcut
    case target(String, MacModifiers)
}

extension MacAction {
    var shortcutBadge: String? {
        switch self {
        case let .system(preset): preset.shortcutHint
        case .missionControl: "⌃↑"
        case .spotlight: "⌘Space"
        default: nil
        }
    }

    var actionSymbol: String {
        switch self {
        case .key: "keyboard"
        case .disabled: "nosign"
        case .openApp: "app.dashed"
        case .shortcut: "square.stack.3d.up.fill"
        case let .keyboard(control): control.symbol
        case let .system(preset): preset.symbol
        case .media(.brightnessDown): "sun.min"
        case .media(.brightnessUp): "sun.max"
        case .missionControl: "rectangle.3.group"
        case .spotlight: "magnifyingglass"
        case .media(.previous): "backward.end.fill"
        case .media(.playPause): "playpause.fill"
        case .media(.next): "forward.end.fill"
        case .media(.mute): "speaker.slash.fill"
        case .media(.volumeDown): "speaker.wave.1.fill"
        case .media(.volumeUp): "speaker.wave.3.fill"
        }
    }

    func actionTitle(_ layout: KeyboardLayout) -> String {
        switch self {
        case let .key(combo):
            let key = layout.keys.first { $0.macKeyCode == combo.keyCode }
            let fallback = combo.keyCode == MacKeyCode.forwardDelete ? "Forward Delete" : "键 \(combo.keyCode)"
            return combo.modifiers.label + (key?.macLegend ?? key?.label ?? fallback)
        case let .media(key): return key.title
        case let .system(preset): return preset.title
        case let .keyboard(control): return control.title
        case .missionControl: return "调度中心"
        case .spotlight: return "聚焦搜索"
        case let .openApp(_, name): return "打开 \(name)"
        case let .shortcut(name): return "快捷指令 · \(name)"
        case .disabled: return "禁用按键"
        }
    }

    var searchHints: String {
        switch self {
        case let .system(preset): preset.rawValue
        case let .keyboard(control): control.rawValue + " " + control.shortLabel
        case let .media(media): String(describing: media)
        case .missionControl: "mission control"
        case .spotlight: "spotlight"
        case let .openApp(id, _): id
        case .disabled: "disable"
        case .key, .shortcut: ""
        }
    }
}

struct ActionCaption: View {
    @Environment(\.studioTheme) private var theme
    let title: String
    let symbol: String
    var badge: String?
    var appID: String?

    var body: some View {
        HStack(spacing: 7) {
            if let appID, let icon = AppIconCache.shared.icon(appID) {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else {
                Image(systemName: symbol).foregroundStyle(theme.accentText).frame(width: 18)
            }
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            if let badge {
                Text(badge).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.muted).padding(.horizontal, 6).padding(.vertical, 2)
                    .inspectorCard(theme, radius: 5).fixedSize()
            }
        }
        .foregroundStyle(theme.text)
    }
}

struct ActionPickerPopover: View {
    enum Category: String, CaseIterable {
        case common = "常用", hardware = "灯光与键盘", media = "媒体与亮度", system = "系统与窗口"
        case editing = "编辑与浏览", keys = "按键与组合", apps = "启动 App"

        var symbol: String {
            switch self {
            case .common: "star.fill"
            case .hardware: "lightbulb.fill"
            case .media: "speaker.wave.2.fill"
            case .system: "macwindow"
            case .editing: "command"
            case .keys: "keyboard"
            case .apps: "app.badge"
            }
        }
    }

    struct Item {
        let choice: ActionChoice
        let title: String
        let symbol: String
        var badge: String?
        var hints = ""
        var appID: String?
        var supported = true

        func matches(_ query: String) -> Bool {
            let terms = [title, badge ?? "", symbol, hints].joined(separator: " ")
            return query.split(whereSeparator: \.isWhitespace).allSatisfy { terms.localizedCaseInsensitiveContains(String($0)) }
        }
    }

    @Environment(\.studioTheme) private var theme
    @State private var query = ""
    @State private var hovered: ActionChoice?
    @State private var modifiers = MacModifiers()
    @FocusState private var searching: Bool
    let studio: StudioModel
    let layout: KeyboardLayout
    var key: KeyDescriptor?
    var canRestore = false
    var allowDisabled = true
    var selected: MacAction?
    var quick = false
    @State var category: Category = .common
    let pick: (ActionChoice) -> Void

    static let media: [MacAction] = [
        .media(.brightnessDown), .media(.brightnessUp), .media(.volumeDown), .media(.volumeUp),
        .media(.mute), .media(.previous), .media(.playPause), .media(.next), .missionControl, .spotlight,
    ]

    private func item(_ action: MacAction) -> Item {
        var row = Item(choice: .action(action), title: action.actionTitle(layout), symbol: action.actionSymbol,
                       badge: action.shortcutBadge, hints: action.searchHints)
        if case let .keyboard(control) = action {
            row.supported = studio.isKeyboardControlSupported(control)
            row.hints += " 键盘"
        }
        return row
    }

    private func items(_ section: Category) -> [Item] {
        switch section {
        case .common:
            var rows: [Item] = []
            if canRestore {
                rows.append(Item(choice: .restore, title: "恢复此键默认行为", symbol: "arrow.counterclockwise", hints: "reset"))
            }
            if let key, key.macKeyCode != nil {
                rows.append(Item(choice: .original, title: "发送原始按键", symbol: "keyboard", badge: key.label, hints: "original"))
            }
            rows.append(Item(choice: .action(.key(.init(keyCode: MacKeyCode.escape))), title: "Esc", symbol: "escape"))
            rows += [MacAction.media(.playPause), .missionControl, .spotlight, .system(.screenshotArea),
                     .system(.lockScreen), .keyboard(.backlightToggle), .keyboard(.nextLightingEffect)].map(item)
            if allowDisabled { rows.append(item(.disabled)) }
            return rows
        case .hardware:
            return KeyboardControlAction.allCases.map { item(.keyboard($0)) }
        case .media: return Self.media.map(item)
        case .system, .editing:
            return SystemPresetAction.allCases.filter { ($0.category == .editingAndBrowser) == (section == .editing) }
                .map { item(.system($0)) }
        case .keys:
            let record = Item(choice: .record, title: "直接录制目标快捷键…", symbol: "record.circle", hints: "record shortcut")
            return [record] + layout.keys.compactMap { key in
                guard key.macKeyCode != nil || (modifiers.isEmpty && (key.fwCode != nil || key.hidUsage != nil)) else { return nil }
                return Item(choice: .target(key.id, modifiers), title: modifiers.label + key.label, symbol: "keyboard",
                            hints: key.id + " " + (key.macLegend ?? ""))
            }
        case .apps:
            let apps = NSWorkspace.shared.runningApplications.compactMap { app -> Item? in
                guard app.activationPolicy == .regular, let id = app.bundleIdentifier else { return nil }
                let name = app.localizedName ?? AppIconCache.shared.name(id)
                return Item(choice: .action(.openApp(bundleID: id, name: name)), title: name, symbol: "app",
                            hints: id, appID: id)
            }
            return [Item(choice: .otherApp, title: "选择其他 App…", symbol: "folder", hints: "application"),
                    Item(choice: .shortcut, title: "运行快捷指令…", symbol: "square.stack.3d.up.fill", hints: "shortcuts")] + apps
        }
    }

    func results(for text: String) -> [Item] {
        var seen = Set<ActionChoice>()
        let search = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (search.isEmpty ? [category] : Category.allCases).flatMap { section in
            items(section).filter { row in
                (search.isEmpty || row.matches(search) || section.rawValue.localizedCaseInsensitiveContains(search))
                    && seen.insert(row.choice).inserted
            }
        }
    }

    private var categoryStrip: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(Category.allCases, id: \.self) { section in
                    Button { category = section } label: { Label(section.rawValue, systemImage: section.symbol) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: category.symbol)
                    Text(category.rawValue)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accentText).padding(.horizontal, 9).padding(.vertical, 7)
                .background(theme.accent.opacity(0.14), in: Capsule())
                .overlay { Capsule().strokeBorder(theme.accent.opacity(0.52)) }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("全部分类").accessibilityValue(category.rawValue)
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(Category.allCases.filter { $0 != category }, id: \.self) { section in
                        StudioChip(title: section.rawValue, icon: section.symbol) { category = section }
                            .fixedSize()
                    }
                }.padding(.trailing, 12)
            }
            .scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 12)
                }
            }
        }
        .onChange(of: category) { modifiers = [] }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.muted)
                TextField("搜索灯光、媒体、截屏、窗口、App…", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(theme.muted).accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10).frame(height: 32).inspectorCard(theme, radius: 9)
            if query.isEmpty {
                categoryStrip
            }
            if category == .keys { ModifierButtonGroup(selection: $modifiers) }
            let rows = results(for: query)
            if rows.isEmpty {
                Text("未找到动作").foregroundStyle(theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows, id: \.choice) { row in
                            Button { pick(row.choice) } label: {
                                HStack(spacing: 4) {
                                    ActionCaption(title: row.title, symbol: row.symbol, badge: row.badge, appID: row.appID)
                                    if !row.supported {
                                        Text("当前键盘不支持").font(.caption2).foregroundStyle(theme.muted)
                                    } else if let selected, row.choice == .action(selected) {
                                        Image(systemName: "checkmark").foregroundStyle(theme.accentText)
                                    }
                                }
                                .padding(.horizontal, 8).frame(height: 32)
                                .background(theme.accent.opacity(hovered == row.choice ? 0.12 : 0), in: .rect(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(!row.supported).opacity(row.supported ? 1 : 0.55)
                            .onHover { inside in
                                if inside { hovered = row.choice } else if hovered == row.choice { hovered = nil }
                            }
                        }
                    }
                }
                .id(category.rawValue + query)
            }
            if quick {
                Divider().overlay(theme.line)
                Label("一步绑定 · 选择动作后立即应用", systemImage: "bolt.fill")
                    .font(.caption).foregroundStyle(theme.accentText).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text)
        .padding(12).frame(width: 344, height: 410).background(theme.surface)
        .onAppear { searching = true }
    }
}
