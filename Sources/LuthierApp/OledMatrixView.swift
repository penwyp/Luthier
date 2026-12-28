import AppKit
import Carbon
import KeyboardKit
import OledStudio
import SwiftUI

enum OledAssetWorkspaceSection: String, CaseIterable, Identifiable {
    case pairs = "配对"
    case library = "全部素材"
    case rotation = "轮播"

    var id: Self { self }

    static func available(hasPairSlots: Bool) -> [Self] {
        hasPairSlots ? allCases : [.library]
    }
}

/// The same in-window asset manager is reached from the lighting toolbar and the menu bar.
struct OledAssetWorkspace: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: DisplaySpec
    var onEditAsset: ((String) -> Void)? = nil
    let close: () -> Void

    @State private var preferredSection: OledAssetWorkspaceSection = .pairs
    @State private var confirmDiscard = false

    @AppStorage("luthier.oledAutoplayPreviews") private var autoplayPreviews = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveringPairPreview: String?
    @State private var query = ""
    @State private var draft: OledAssetPair?
    @State private var selection = OledLibrarySelection<UUID>()
    @State private var pendingRemoval: [UUID] = []
    @FocusState private var searchFocused: Bool

    private let groupWidth: CGFloat = 186
    private let actionWidth: CGFloat = 188
    private var rows: [OledAssetPair] { studio.oledAssetPairs }

    private var availableSections: [OledAssetWorkspaceSection] {
        OledAssetWorkspaceSection.available(hasPairSlots: studio.matrixSlots != nil)
    }

    private var section: OledAssetWorkspaceSection {
        availableSections.contains(preferredSection) ? preferredSection : .library
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            HStack(spacing: 12) {
                if availableSections.count > 1 {
                    OledToolSegments(options: availableSections, selection: $preferredSection) { $0.rawValue }
                        .frame(width: 304, alignment: .leading)
                        .accessibilityLabel("素材管理视图")
                        .disabled(draft != nil)
                        .accessibilityIdentifier("oled-assets-section")
                }
                Spacer(minLength: 0)
                if section != .rotation { OledPreviewAutoplayToggle(enabled: $autoplayPreviews) }
            }
            if section == .pairs {
                pairMatrix
            } else if section == .rotation {
                OledTimedReplacement(studio: studio, editsRoster: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                OledAssetGrid(studio: studio, spec: spec, expanded: true, onEditAsset: onEditAsset)
                    .padding(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let message = studio.message {
                    Text(message).font(.caption).foregroundStyle(theme.muted).lineLimit(2)
                }
            }
            if (section != .rotation || studio.isUploading) && !studio.currentOledSyncSlotIDs.isEmpty {
                OledSyncProgressRows(studio: studio)
                    .padding(10).inspectorCard(theme)
            }
            OledRecoveryControls(studio: studio)
            if section != .rotation, studio.capability((any OledSlots).self) != nil, !spec.slots.isEmpty {
                HStack(spacing: 12) {
                    ForEach(spec.slots, id: \.id) { slot in
                        slotSummary(slot.id, color: slot.id.uppercased() == "A" ? theme.accentText : theme.emphasisText)
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 13).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(.callout).foregroundStyle(theme.text).background(theme.background)
        .accessibilityIdentifier("oled-assets-workspace")
        .modifier(OledMediaDropTarget(studio: studio, enabled: draft == nil && section != .rotation))
        .onChange(of: section) { hoveringPairPreview = nil }
        .onExitCommand {
            if draft != nil { draft = nil }
            else if section == .rotation { preferredSection = .pairs }
            else if section == .pairs, !selection.ids.isEmpty { selection = .init() }
            else { close() }
        }
        .confirmationDialog("放弃未保存的配对？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃并返回", role: .destructive) { draft = nil; close() }
            Button("继续编辑", role: .cancel) {}
        }
        .alert(pendingRemoval.count == 1 ? "拆散配对？" : "拆散 \(pendingRemoval.count) 组配对？",
               isPresented: Binding(get: { !pendingRemoval.isEmpty }, set: { if !$0 { pendingRemoval = [] } }),
               presenting: pendingRemoval) { snapshot in
            Button("拆散配对", role: .destructive) {
                let ids = Set(snapshot)
                guard !ids.contains(where: studio.pairDefinitionLocked), !studio.isUploading else {
                    studio.message = "所选有配对正在轮换或同步，请先停止。"
                    pendingRemoval = []
                    return
                }
                studio.oledAssetPairs.removeAll { ids.contains($0.id) }
                selection.retain(Set(studio.oledAssetPairs.map(\.id)))
                pendingRemoval = []
            }
            Button("取消", role: .cancel) { pendingRemoval = [] }
        } message: { _ in Text("只移除组关系，素材和键盘上已同步的内容会保留。") }
    }

    private var pairMatrix: some View {
        let assets = Dictionary(uniqueKeysWithValues: studio.displayAssets.map { ($0.id, $0) })
        let media = draft == nil ? [] : assets.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let eligible = studio.matrixEligibleAssets(Set(rows.flatMap { [$0.a, $0.b] }))
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = keyword.isEmpty ? rows : rows.filter { row in
            [row.name, assets[row.a]?.name ?? "", assets[row.b]?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(keyword) }
        }
        let visibleIDs = visible.map(\.id)
        let rotationOrder = Dictionary(uniqueKeysWithValues: studio.pairRotationQueue.enumerated().map { ($0.element.id, $0.offset + 1) })
        return VStack(alignment: .leading, spacing: 12) {
            libraryBar(visibleCount: visible.count)
            if studio.importMediaTask != nil { OledImportProgress(studio: studio) }
            if !visible.isEmpty {
                selectionBar(visible: visible, assets: assets)
            }
            if let draft, !rows.contains(where: { $0.id == draft.id }) {
                editor(draft, media: media, isNew: true)
            }
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(rows.isEmpty ? "还没有配对" : "没有匹配的配对", systemImage: "rectangle.split.2x1")
                } description: {
                    Text(rows.isEmpty ? "已有素材可以在上方查看匹配建议，也可以用 ⌘ 点选两张后右键配对。"
                         : "换个关键词，或清空搜索。")
                } actions: {
                    if rows.isEmpty {
                        Button("前往全部素材", systemImage: "photo.on.rectangle") { preferredSection = .library }
                            .oledToolButton().disabled(draft != nil)
                    } else {
                        Button("清空搜索") { query = "" }.oledToolButton().disabled(draft != nil)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                columns
                OledPreviewViewport(keys: autoplayPreviews ? visible.flatMap { [previewKey($0, left: true), previewKey($0, left: false)] } : [],
                                    autoplay: autoplayPreviews) { space, height, autoplayIDs in
                    LazyVStack(spacing: 8) {
                        ForEach(visible) { row in
                            if draft?.id == row.id, let draft {
                                editor(draft, media: media, isNew: false)
                            } else {
                                matrixRow(row, lookup: assets, eligible: eligible, visibleIDs: visibleIDs,
                                          space: space, height: height, autoplayIDs: autoplayIDs, rotationOrder: rotationOrder[row.id])
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let message = studio.message {
                Text(message).font(.caption).foregroundStyle(theme.muted).lineLimit(2)
            }
        }
        .onChange(of: visibleIDs) { _, ids in selection.retain(Set(ids)) }
        .background {
            WindowKeyMonitor { event in
                guard draft == nil, !searchFocused, !visibleIDs.isEmpty,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                      Int(event.keyCode) == kVK_ANSI_A else { return false }
                selection.selectAll(visibleIDs)
                return true
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Text("Luthier").foregroundStyle(theme.muted)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(theme.muted).accessibilityHidden(true)
            Text("OLED 素材管理").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Label(studio.connectionTitle, systemImage: "keyboard")
                .font(.caption).foregroundStyle(theme.muted).lineLimit(1)
            Button {
                if draft != nil { confirmDiscard = true }
                else { close() }
            } label: {
                HStack(spacing: 7) {
                    Text("返回工作区")
                    Text("Esc").font(.caption.monospaced()).foregroundStyle(theme.muted)
                }
            }
            .oledToolButton()
            .accessibilityIdentifier("oled-assets-close")
            .help("返回原工作区（Esc）；编辑中 Esc 先取消编辑")
        }
        .padding(.leading, 70)
        .frame(minHeight: 34)
    }

    private func slotSummary(_ slot: String, color: Color) -> some View {
        let name = studio.oledSlotAssetName(slot)
        return HStack(spacing: 10) {
            Text(studio.playbackRoleTitle(slot)).font(.caption.weight(.semibold)).foregroundStyle(color)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(color.opacity(0.10), in: .rect(cornerRadius: 6))
            Text(name).fontWeight(.medium).lineLimit(1).help(name)
            Spacer(minLength: 8)
            OledSlotStatusLabel(status: studio.oledSlotPresentation(slot))
        }
        .padding(8).frame(minWidth: 0, maxWidth: .infinity).inspectorCard(theme)
        .accessibilityElement(children: .combine)
    }

    private func libraryBar(visibleCount: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.muted).accessibilityHidden(true)
                TextField("搜索组名或动画", text: $query)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .accessibilityIdentifier("oled-matrix-search")
                if !query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 28).inspectorCard(theme, radius: 7)
            .frame(maxWidth: 410)
            .disabled(draft != nil)
            Text(visibleCount == rows.count ? "\(rows.count) 组" : "\(visibleCount) / \(rows.count) 组")
                .font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
            Spacer(minLength: 0)
            Menu {
                Button("导入文件或文件夹…") { chooseOledMedia(studio: studio) }
                Button("导入素材包…") { chooseOledMedia(studio: studio, packagesOnly: true) }
            } label: {
                OledToolMenuLabel(title: "导入", icon: "square.and.arrow.down")
            }.oledToolMenu().disabled(studio.importMediaTask != nil || draft != nil)
            Menu {
                Button("导出所有配对…") { studio.exportMatrixPackage(rows) }.disabled(rows.isEmpty)
                Button("导出完整素材库…") { studio.exportOledPackage() }.disabled(studio.assets.isEmpty)
            } label: {
                OledToolMenuLabel(title: "导出", icon: "square.and.arrow.up")
            }.oledToolMenu()
            OledPairSuggestionsButton(studio: studio).disabled(draft != nil)
            Button("新建配对", systemImage: "plus") {
                searchFocused = false
                draft = .init(name: "", a: "", b: "")
            }
            .oledToolButton(.primary)
            .disabled(studio.displayAssets.isEmpty || draft != nil || studio.deletingAssetsTask != nil)
            .accessibilityIdentifier("oled-matrix-create")
        }
    }

    private var columns: some View {
        HStack(spacing: 12) {
            Text("配对组").frame(width: groupWidth, alignment: .leading)
            Text("待机").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(theme.accentText)
            Text("触发").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(theme.emphasisText)
            Text("操作").frame(width: actionWidth, alignment: .leading)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
        .padding(.horizontal, 12).accessibilityHidden(true)
    }

    private func selectionBar(visible: [OledAssetPair], assets: [String: OledAssetSummary]) -> some View {
        let selected = visible.filter { selection.ids.contains($0.id) }
        return HStack(spacing: 6) {
            Button(selected.count == visible.count ? "清除选择" : "全选配对", systemImage: "checkmark.circle") {
                selection.selectAll(selected.count == visible.count ? [] : visible.map(\.id))
            }
            .oledToolButton()
            .help("⌘A 只选中当前搜索结果")
            Text(selected.isEmpty ? "⌘ 多选 · ⇧ 连选" : "已选 \(selected.count) 组")
                .font(.caption).foregroundStyle(theme.muted)
            if !selected.isEmpty {
                Spacer()
                Button("导出所选", systemImage: "square.and.arrow.up") { studio.exportMatrixPackage(selected) }
                    .oledToolButton().disabled(selected.contains { assets[$0.a] == nil || assets[$0.b] == nil })
                Button("加入轮换名单", systemImage: "list.badge.plus") {
                    studio.addToPairRotationQueue(selected.map(\.id))
                }.oledToolButton().disabled(studio.pairRotationLocked || studio.isUploading)
                Button("拆散所选…", systemImage: "rectangle.split.2x1") { pendingRemoval = selected.map(\.id) }
                    .oledToolButton().disabled(studio.isUploading || selected.contains { studio.pairDefinitionLocked($0.id) })
            }
        }
        .disabled(draft != nil)
    }

    private func matrixRow(_ row: OledAssetPair, lookup: [String: OledAssetSummary], eligible: Set<String>,
                           visibleIDs: [UUID], space: UUID, height: CGFloat, autoplayIDs: Set<String>,
                           rotationOrder: Int?) -> some View {
        let selected = selection.ids.contains(row.id)
        return HStack(spacing: 12) {
            Button {
                let flags = NSEvent.modifierFlags
                selection.click(row.id, visible: visibleIDs, toggle: flags.contains(.command), range: flags.contains(.shift))
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? theme.accentText : theme.muted)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.name).lineLimit(1).fontWeight(.semibold).help(row.name)
                        if let rotationOrder {
                            Text("轮换名单 · 第 \(rotationOrder) 项").font(.caption2).foregroundStyle(theme.accentText)
                        } else if studio.matrixLastRow[.pair] == row.id {
                            Text("上次整组应用").font(.caption2).foregroundStyle(theme.muted)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择 \(row.name)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .frame(width: groupWidth, alignment: .leading)
            cell(lookup[row.a], slot: studio.matrixSlots?.a, key: previewKey(row, left: true),
                 space: space, height: height, autoplayIDs: autoplayIDs)
            cell(lookup[row.b], slot: studio.matrixSlots?.b, key: previewKey(row, left: false),
                 space: space, height: height, autoplayIDs: autoplayIDs)
            HStack(spacing: 6) {
                Button("应用这组") { studio.applyMatrixPair(row, scope: .pair) }
                    .oledToolButton()
                    .disabled(!studio.canApplyMatrix || !OledMatrixScope.pair.includes(row, in: eligible))
                    .help("同步待机和触发两段动画，不加入名单。若正在定时换片，将停止该计划。")
                Button(rotationOrder == nil ? "加入轮换名单" : "从轮换名单移除",
                       systemImage: rotationOrder == nil ? "list.badge.plus" : "checkmark.circle.fill") {
                    if rotationOrder == nil { studio.addToPairRotationQueue([row.id]) }
                    else { studio.removeFromPairRotationQueue([row.id]) }
                }
                .labelStyle(.iconOnly).oledToolButton(.icon)
                .disabled(studio.pairRotationLocked || studio.isUploading)
                .help(rotationOrder == nil ? "加入轮换名单，不会写入键盘" : "仅从轮换名单移除，保留这组配对")
                Button("编辑 \(row.name)", systemImage: "pencil") {
                    searchFocused = false
                    draft = row
                }.labelStyle(.iconOnly).oledToolButton(.icon)
                    .help(studio.pairDefinitionLocked(row.id) ? "这组正在轮换，请先停止定时" : "编辑配对")
                    .disabled(studio.deletingAssetsTask != nil || studio.pairDefinitionLocked(row.id))
                Menu {
                    rowActions(row, lookup: lookup, eligible: eligible, visibleIDs: visibleIDs)
                } label: {
                    OledToolMenuLabel(title: "\(row.name) 的配对操作", icon: "ellipsis", iconOnly: true)
                }.oledToolMenu()
            }.frame(width: actionWidth, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 82)
        .inspectorCard(theme, selected: selected || studio.matrixLastRow[.pair] == row.id)
        .contextMenu { rowActions(row, lookup: lookup, eligible: eligible, visibleIDs: visibleIDs) }
        .disabled(draft != nil)
    }

    @ViewBuilder private func rowActions(_ row: OledAssetPair, lookup: [String: OledAssetSummary],
                                         eligible: Set<String>, visibleIDs: [UUID]) -> some View {
        let targetIDs = Set(selection.targets(for: row.id)).intersection(visibleIDs)
        let targets = rows.filter { targetIDs.contains($0.id) }
        if !targets.isEmpty {
            let membership = Set(studio.pairRotationQueue.map(\.id))
            Button(targets.count == 1 ? "加入轮换名单" : "将所选加入轮换名单", systemImage: "list.badge.plus") {
                studio.addToPairRotationQueue(targets.map(\.id))
            }.disabled(studio.pairRotationLocked || studio.isUploading || targets.allSatisfy { membership.contains($0.id) })
            if targets.contains(where: { membership.contains($0.id) }) {
                Button("从轮换名单移除", systemImage: "minus.circle") {
                    studio.removeFromPairRotationQueue(targets.map(\.id))
                }.disabled(studio.pairRotationLocked || studio.isUploading)
            }
            Divider()
        }
        if targets.count == 1 {
            Button("仅应用待机") { studio.applyMatrixPair(row, scope: .a) }
                .disabled(!studio.canApplyMatrix || !OledMatrixScope.a.includes(row, in: eligible))
            Button("仅应用触发") { studio.applyMatrixPair(row, scope: .b) }
                .disabled(!studio.canApplyMatrix || !OledMatrixScope.b.includes(row, in: eligible))
        }
        Button(targets.count > 1 ? "导出所选配对…" : "导出此组…") { studio.exportMatrixPackage(targets) }
            .disabled(targets.isEmpty || targets.contains { lookup[$0.a] == nil || lookup[$0.b] == nil })
        Button(targets.count > 1 ? "拆散所选配对…" : "拆散配对…", role: .destructive) {
            pendingRemoval = targets.map(\.id)
        }
        .disabled(targets.isEmpty || studio.isUploading || targets.contains { studio.pairDefinitionLocked($0.id) })
    }

    private func editor(_ draft: OledAssetPair, media: [OledAssetSummary], isNew: Bool) -> some View {
        OledPairEditor(initial: draft, assets: media, existing: rows, isNew: isNew,
                       cancel: { self.draft = nil }) { updated in
            let liveIDs = Set(studio.displayAssets.map(\.id))
            guard studio.deletingAssetsTask == nil, liveIDs.contains(updated.a), liveIDs.contains(updated.b) else {
                studio.message = "素材正在删除或已变更，请重新选取。"
                return
            }
            if let index = studio.oledAssetPairs.firstIndex(where: { $0.id == updated.id }) {
                guard !studio.pairDefinitionLocked(updated.id) else {
                    studio.message = "这组正在轮换，请先停止定时。"
                    return
                }
                studio.oledAssetPairs[index] = updated
            } else {
                _ = studio.addMatrixPairs([updated])
                query = ""
            }
            self.draft = nil
        }
        .id(draft.id)
    }

    private func previewKey(_ row: OledAssetPair, left: Bool) -> String {
        row.id.uuidString + (left ? ":idle" : ":active")
    }

    private func cell(_ asset: OledAssetSummary?, slot: String?, key: String,
                      space: UUID, height: CGFloat, autoplayIDs: Set<String>) -> some View {
        HStack(spacing: 10) {
            if let asset {
                OledAssetCover(studio: studio, asset: asset, spec: spec,
                               animating: asset.frameCount > 1 && studio.shouldAnimateUI && !reduceMotion && draft == nil
                                && studio.importMediaTask == nil && !studio.isUploading
                                && (autoplayPreviews ? autoplayIDs.contains(key) : hoveringPairPreview == key))
                    .containerRelativeFrame(.horizontal) { width, _ in min(200, max(120, width * 0.145)) }
                    .oledPreviewVisibility(key, space: space, height: height, track: autoplayPreviews)
                    .onHover { hovering in
                        if hovering { hoveringPairPreview = key }
                        else if hoveringPairPreview == key { hoveringPairPreview = nil }
                    }
                    .onDisappear { if hoveringPairPreview == key { hoveringPairPreview = nil } }
                VStack(alignment: .leading, spacing: 3) {
                    Text(asset.name).lineLimit(1).help(asset.name)
                    if let slot, studio.assignedAsset(slot)?.id == asset.id {
                        OledSlotStatusLabel(status: studio.oledSlotPresentation(slot))
                    }
                }
            } else {
                Label("素材缺失 · 可编辑", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(theme.emphasisText)
            }
        }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }


}

private struct OledPairEditor: View {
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
