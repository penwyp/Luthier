import AppKit
import KeyboardKit
import OledStudio
import SwiftUI

enum OledAssetWorkspaceSection: String, CaseIterable, Identifiable {
    case library = "素材库"
    case rotation = "轮播"

    var id: Self { self }

    static func available(hasRotationSlots: Bool) -> [Self] {
        hasRotationSlots ? allCases : [.library]
    }
}

struct OledAssetWorkspace: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: DisplaySpec
    var onEditAsset: ((String) -> Void)? = nil
    let close: () -> Void
    @State private var preferredSection: OledAssetWorkspaceSection = .library

    private var sections: [OledAssetWorkspaceSection] {
        OledAssetWorkspaceSection.available(hasRotationSlots: studio.hasRotationSlots)
    }
    private var section: OledAssetWorkspaceSection {
        sections.contains(preferredSection) ? preferredSection : .library
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Text("OLED 动画").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if sections.count > 1 {
                    OledToolSegments(options: sections, selection: $preferredSection) { $0.rawValue }
                        .frame(width: 164)
                        .accessibilityLabel("动画管理视图")
                        .accessibilityIdentifier("oled-assets-section")
                }
                Spacer(minLength: 0)
                Label(studio.connectionTitle, systemImage: "keyboard").font(.caption).foregroundStyle(theme.muted)
                Button("返回工作区", systemImage: "chevron.left", action: close)
                    .oledToolButton().accessibilityIdentifier("oled-assets-close")
            }
            .padding(.leading, 70)
            .frame(minHeight: 35)
            OledAnimationStatus(studio: studio)
            if section == .rotation {
                OledTimedReplacement(studio: studio, editsRoster: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                OledAssetGrid(studio: studio, spec: spec, expanded: true, onEditAsset: onEditAsset)
                    .id(studio.selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let message = studio.message {
                Text(message).font(.caption).foregroundStyle(theme.muted).lineLimit(2)
            }
            if studio.isUploading || (!studio.interruptedSlots.isEmpty && !studio.currentOledSyncSlotIDs.isEmpty) {
                OledSyncProgressRows(studio: studio).padding(8).inspectorCard(theme)
            }
            OledRecoveryControls(studio: studio)
        }
        .padding(.horizontal, 24).padding(.top, 13).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(.callout).foregroundStyle(theme.text).background(theme.background)
        .accessibilityIdentifier("oled-assets-workspace")
        .modifier(OledMediaDropTarget(studio: studio, enabled: section == .library))
        .onExitCommand {
            if section == .rotation { preferredSection = .library }
            else { close() }
        }
    }
}

struct OledAnimationStatus: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        HStack(spacing: 14) {
            Label("键盘当前：\(studio.oledCurrentDisplayDescription)", systemImage: "display")
                .help("取自设备当前画面状态；素材名来自该槽的最近同步记录")
                .accessibilityIdentifier("oled-animation-current")
            if studio.boardDefaultOledSlot != nil {
                Divider().frame(height: 13)
                Label(studio.oledBoardStartupDescription, systemImage: "pin")
                    .help("设备当前画面不代表断电重开后的画面")
                    .accessibilityIdentifier("oled-animation-board-default")
            }
            Spacer(minLength: 0)
        }
        .font(.caption).foregroundStyle(theme.muted).lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 7).inspectorCard(theme)
    }
}

struct OledPairEditor: View {
    @Environment(\.studioTheme) private var theme
    let assets: [OledAssetSummary]
    let existing: [OledAssetPair]
    let isNew: Bool
    let cancel: () -> Void
    let save: (OledAssetPair) -> Void
    @State private var row: OledAssetPair
    @State private var assetQuery = ""
    @FocusState private var editingName: Bool

    init(initial: OledAssetPair, assets: [OledAssetSummary], existing: [OledAssetPair], isNew: Bool,
         cancel: @escaping () -> Void, save: @escaping (OledAssetPair) -> Void) {
        self.assets = assets
        self.existing = existing
        self.isNew = isNew
        self.cancel = cancel
        self.save = save
        _row = State(initialValue: initial)
    }

    var body: some View {
        let ids = Set(assets.map(\.id))
        let identical = existing.contains { $0.id != row.id && $0.a == row.a && $0.b == row.b }
        let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = counterpartSuggestion()
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                StudioSectionTitle(title: isNew ? "新建配对" : "编辑配对", icon: "rectangle.split.2x1")
                TextField("组名", text: $row.name).textFieldStyle(.roundedBorder).focused($editingName)
                TextField("筛选可选素材", text: $assetQuery).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 10) {
                picker("待机", selection: $row.a, valid: ids.contains(row.a)).frame(maxWidth: .infinity)
                Button("交换 A 与 B", systemImage: "arrow.left.arrow.right") {
                    let oldA = row.a
                    row.a = row.b
                    row.b = oldA
                }.labelStyle(.iconOnly).oledToolButton(.icon).help("交换 A 与 B").disabled(row.a == row.b)
                picker("触发", selection: $row.b, valid: ids.contains(row.b)).frame(maxWidth: .infinity)
                Button("取消", action: cancel).oledToolButton()
                Button("保存配对", systemImage: "checkmark") {
                    row.name = name
                    save(row)
                }.oledToolButton(.primary).disabled(name.isEmpty || !ids.contains(row.a) || !ids.contains(row.b) || identical)
            }
            if let hint, let asset = assets.first(where: { $0.id == hint.id }) {
                Button("填入建议 \(hint.side)：\(asset.name)", systemImage: "wand.and.stars") {
                    if hint.side == "A" { row.a = asset.id } else { row.b = asset.id }
                }
                .oledToolButton().help("匹配全库中唯一的同名 -A / -B；不会写入槽位")
            } else if identical {
                Text("这两个素材已经按相同顺序配对。").font(.caption).foregroundStyle(theme.emphasisText)
            }
        }
        .padding(12).inspectorCard(theme, selected: true)
        .onAppear { editingName = true }
        .accessibilityIdentifier("oled-matrix-editor")
    }

    private func counterpartSuggestion() -> (side: String, id: String)? {
        guard row.a.isEmpty != row.b.isEmpty else { return nil }
        let matches = OledMatrixSelection.librarySuggestions(assets.map { (name: $0.name, id: $0.id) },
                                                              existing: existing)
        if !row.a.isEmpty, let pair = matches.first(where: { $0.a == row.a }) { return ("B", pair.b) }
        if !row.b.isEmpty, let pair = matches.first(where: { $0.b == row.b }) { return ("A", pair.a) }
        return nil
    }

    private func picker(_ title: String, selection: Binding<String>, valid: Bool) -> some View {
        let selected = selection.wrappedValue
        let matches = assets.filter {
            assetQuery.isEmpty || $0.id == selected || $0.name.localizedCaseInsensitiveContains(assetQuery)
        }
        return Picker(title, selection: selection) {
            if !valid { Text(selected.isEmpty ? "选择素材" : "原素材缺失").tag(selected) }
            ForEach(matches) { Text($0.name).tag($0.id) }
        }
    }
}
