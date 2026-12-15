import KeyboardKit
import OledStudio
import SwiftUI

enum OledAssetWorkspaceSection: String, CaseIterable, Identifiable {
    case pairs = "A/B 配对"
    case library = "全部素材"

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

    @State private var scope: OledMatrixScope = .pair
    @State private var random = false
    @State private var minutes = 5
    @State private var query = ""
    @State private var draft: OledAssetPair?
    @State private var removing: OledAssetPair?
    @FocusState private var searchFocused: Bool

    private let groupWidth: CGFloat = 186
    private let actionWidth: CGFloat = 155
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
            if availableSections.count > 1 {
                Picker("素材管理视图", selection: $preferredSection) {
                    ForEach(availableSections) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 232, alignment: .leading)
                .disabled(draft != nil)
                .accessibilityIdentifier("oled-assets-section")
            }
            if section == .pairs {
                pairMatrix
            } else {
                ScrollView {
                    OledAssetGrid(studio: studio, spec: spec, expanded: true, onEditAsset: onEditAsset)
                        .padding(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let message = studio.message {
                    Text(message).font(.caption).foregroundStyle(theme.muted).lineLimit(2)
                }
            }
            if studio.capability((any OledSlots).self) != nil, !spec.slots.isEmpty {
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
        .onAppear {
            if let running = studio.matrixRotationSettings {
                scope = running.scope
                random = running.random
                minutes = running.minutes
            }
        }
        .onExitCommand {
            if draft != nil { draft = nil }
            else { close() }
        }
        .confirmationDialog("放弃未保存的配对？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃并返回", role: .destructive) { draft = nil; close() }
            Button("继续编辑", role: .cancel) {}
        }
        .alert("拆散配对？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { row in
            Button("拆散配对", role: .destructive) {
                studio.oledAssetPairs.removeAll { $0.id == row.id }
                removing = nil
            }
            Button("取消", role: .cancel) { removing = nil }
        } message: { _ in Text("只移除组关系，素材和键盘上已同步的内容会保留。") }
    }

    private var pairMatrix: some View {
        let assets = Dictionary(uniqueKeysWithValues: studio.displayAssets.map { ($0.id, $0) })
        let media = studio.displayAssets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = keyword.isEmpty ? rows : rows.filter { row in
            [row.name, assets[row.a]?.name ?? "", assets[row.b]?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(keyword) }
        }
        return VStack(alignment: .leading, spacing: 14) {
            libraryBar(visibleCount: visible.count)
            if let draft, !rows.contains(where: { $0.id == draft.id }) {
                editor(draft, media: media, isNew: true)
            }
            if visible.isEmpty {
                ContentUnavailableView(rows.isEmpty ? "还没有配对" : "没有匹配的配对",
                                       systemImage: "rectangle.split.2x1",
                                       description: Text(rows.isEmpty
                                           ? "导入素材后，可自由配对。同目录唯一的同名 -A / -B 会自动成组。"
                                           : "换个关键词，或清空搜索。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                columns
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(visible) { row in
                            if draft?.id == row.id, let draft {
                                editor(draft, media: media, isNew: false)
                            } else {
                                matrixRow(row, lookup: assets)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            rotationBar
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
            .accessibilityIdentifier("oled-assets-close")
            .help("返回原工作区（Esc）；编辑中 Esc 先取消编辑")
        }
        .padding(.leading, 70)
        .frame(minHeight: 34)
    }

    private func slotSummary(_ slot: String, color: Color) -> some View {
        let name = studio.oledSlotAssetName(slot)
        return HStack(spacing: 10) {
            Text("槽 \(slot)").font(.caption.weight(.semibold)).foregroundStyle(color)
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
                TextField("搜索组名、A 或 B 素材", text: $query)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .accessibilityIdentifier("oled-matrix-search")
                if !query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7).inspectorCard(theme)
            .frame(maxWidth: .infinity)
            .disabled(draft != nil)
            Text(visibleCount == rows.count ? "\(rows.count) 组" : "\(visibleCount) / \(rows.count) 组")
                .font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
            Menu {
                Button("导入文件或文件夹…") { chooseOledMedia(studio: studio) }
                Button("导入素材包…") { chooseOledMedia(studio: studio, packagesOnly: true) }
            } label: {
                Label("导入", systemImage: "square.and.arrow.down")
            }.fixedSize().disabled(studio.importMediaTask != nil || draft != nil)
            Menu {
                Button("导出所有配对…") { studio.exportMatrixPackage(rows) }.disabled(rows.isEmpty)
                Button("导出完整素材库…") { studio.exportOledPackage() }.disabled(studio.assets.isEmpty)
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }.fixedSize()
            Button("按名称配对") { studio.pairExistingMatrixAssets() }
                .disabled(studio.displayAssets.isEmpty || studio.importMediaTask != nil || draft != nil)
            ThemedPrimaryButton("新建配对", icon: "plus") {
                searchFocused = false
                draft = .init(name: "", a: "", b: "")
            }
            .disabled(studio.displayAssets.isEmpty || draft != nil)
            .accessibilityIdentifier("oled-matrix-create")
        }
    }

    private var columns: some View {
        HStack(spacing: 14) {
            Text("配对组").frame(width: groupWidth, alignment: .leading)
            Text("槽 A").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(theme.accentText)
            Text("槽 B").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(theme.emphasisText)
            Text("操作").frame(width: actionWidth, alignment: .leading)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
        .padding(.horizontal, 12).accessibilityHidden(true)
    }

    private func matrixRow(_ row: OledAssetPair, lookup: [String: OledAssetSummary]) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).lineLimit(1).fontWeight(.semibold).help(row.name)
                if studio.matrixLastRow[.pair] == row.id {
                    Text("上次整组应用").font(.caption2).foregroundStyle(theme.accentText)
                }
            }.frame(width: groupWidth, alignment: .leading)
            cell(lookup[row.a], slot: studio.matrixSlots?.a)
            cell(lookup[row.b], slot: studio.matrixSlots?.b)
            HStack(spacing: 6) {
                Button("应用 A+B") { studio.applyMatrixPair(row, scope: .pair) }
                    .disabled(!studio.canApplyMatrix || !studio.matrixEligible(row, scope: .pair))
                    .help("同步两个槽位。若正在定时更新，将停止定时更新。")
                Button("编辑 \(row.name)", systemImage: "pencil") {
                    searchFocused = false
                    draft = row
                }.labelStyle(.iconOnly).help("编辑配对")
                Menu {
                    Button("仅应用 A") { studio.applyMatrixPair(row, scope: .a) }
                        .disabled(!studio.canApplyMatrix || !studio.matrixEligible(row, scope: .a))
                    Button("仅应用 B") { studio.applyMatrixPair(row, scope: .b) }
                        .disabled(!studio.canApplyMatrix || !studio.matrixEligible(row, scope: .b))
                    Divider()
                    Button("上移") { move(row, by: -1) }.disabled(rows.first?.id == row.id)
                    Button("下移") { move(row, by: 1) }.disabled(rows.last?.id == row.id)
                    Button("导出此组…") { studio.exportMatrixPackage([row]) }
                        .disabled(lookup[row.a] == nil || lookup[row.b] == nil)
                    Button("拆散配对…", role: .destructive) { removing = row }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuIndicator(.hidden).fixedSize().accessibilityLabel("\(row.name) 的配对操作")
            }.frame(width: actionWidth, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 82)
        .inspectorCard(theme, selected: studio.matrixLastRow[.pair] == row.id)
        .disabled(draft != nil)
    }

    private func editor(_ draft: OledAssetPair, media: [OledAssetSummary], isNew: Bool) -> some View {
        OledPairEditor(initial: draft, assets: media, existing: rows, isNew: isNew,
                       cancel: { self.draft = nil }) { updated in
            if let index = studio.oledAssetPairs.firstIndex(where: { $0.id == updated.id }) {
                studio.oledAssetPairs[index] = updated
            } else {
                _ = studio.addMatrixPairs([updated])
                query = ""
            }
            self.draft = nil
        }
        .id(draft.id)
    }

    private func move(_ row: OledAssetPair, by delta: Int) {
        guard let index = rows.firstIndex(where: { $0.id == row.id }), rows.indices.contains(index + delta) else { return }
        studio.oledAssetPairs.swapAt(index, index + delta)
    }

    private func cell(_ asset: OledAssetSummary?, slot: String?) -> some View {
        HStack(spacing: 10) {
            if let asset {
                OledPoster(cache: studio.posters, asset: asset, spec: spec)
                    .containerRelativeFrame(.horizontal) { width, _ in min(200, max(120, width * 0.145)) }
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

    private var rotationBar: some View {
        let eligible = rows.filter { studio.matrixEligible($0, scope: scope) }
        let count = OledMatrixSelection.candidates(eligible, for: scope).count
        let ready = studio.canApplyMatrix && count > 0 && draft == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                StudioSectionTitle(title: "换素材", icon: "repeat")
                Picker("更新范围", selection: $scope) {
                    ForEach(OledMatrixScope.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 244).disabled(studio.matrixRotating)
                Picker("取样方式", selection: $random) {
                    Text("顺序").tag(false)
                    Text("随机").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 112).disabled(studio.matrixRotating)
                Button(random ? "随机一次" : "顺序下一次") { studio.changeMatrix(scope: scope, random: random) }
                    .disabled(!ready || studio.matrixRotating)
                Spacer()
                Picker("时间间隔", selection: $minutes) {
                    ForEach([2, 5, 10, 15, 30, 60], id: \.self) { value in Text("每 \(value) 分钟").tag(value) }
                }.labelsHidden().frame(width: 105).disabled(studio.matrixRotating)
                if studio.matrixRotating {
                    ThemedSecondaryButton("停止素材轮播") { studio.stopMatrixRotation() }
                } else {
                    ThemedPrimaryButton("开始素材轮播", icon: "timer") {
                        studio.changeMatrix(scope: scope, random: random, every: minutes)
                    }
                    .disabled(!ready || count < 2)
                    .help("定时至少需要两个不同的可用候选")
                }
            }
            rotationStatus(count: count)
        }
        .padding(12).inspectorCard(theme, radius: 12)
    }

    private func rotationStatus(count: Int) -> some View {
        HStack(spacing: 8) {
            if studio.isUploading {
                ProgressView().controlSize(.small)
                Text("正在同步槽位…")
                Button("取消本次同步") { studio.stopMatrixRotation(); studio.cancelUpload() }
            } else if let running = studio.matrixRotationSettings {
                Label("\(running.scope.title) · \(running.random ? "随机" : "顺序") · 每 \(running.minutes) 分钟 · 应用开启期间",
                      systemImage: "clock.arrow.circlepath").foregroundStyle(theme.accentText)
            } else {
                Text("\(count) 个可用候选 · 单槽不改变另一槽 · 随机允许重复 · 搜索不改变更新范围")
            }
            if studio.importMediaTask != nil {
                Label("正在导入素材…", systemImage: "square.and.arrow.down")
            }
            Spacer(minLength: 0)
            if let message = studio.message { Text(message).lineLimit(1).help(message) }
        }
        .font(.caption).foregroundStyle(theme.muted)
        .frame(minHeight: 24)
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
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                StudioSectionTitle(title: isNew ? "新建配对" : "编辑配对", icon: "rectangle.split.2x1")
                TextField("组名", text: $row.name).textFieldStyle(.roundedBorder).focused($editingName)
                TextField("筛选可选素材", text: $assetQuery).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 10) {
                picker("槽 A", selection: $row.a, valid: ids.contains(row.a)).frame(maxWidth: .infinity)
                Button("交换 A 与 B", systemImage: "arrow.left.arrow.right") {
                    let oldA = row.a
                    row.a = row.b
                    row.b = oldA
                }.labelStyle(.iconOnly).help("交换 A 与 B").disabled(row.a == row.b)
                picker("槽 B", selection: $row.b, valid: ids.contains(row.b)).frame(maxWidth: .infinity)
                Button("取消", action: cancel)
                ThemedPrimaryButton("保存配对", icon: "checkmark") {
                    row.name = name
                    save(row)
                }.disabled(name.isEmpty || !ids.contains(row.a) || !ids.contains(row.b) || identical)
            }
            if identical {
                Text("这两个素材已经按相同顺序配对。").font(.caption).foregroundStyle(theme.emphasisText)
            }
        }
        .padding(12).inspectorCard(theme, selected: true)
        .onAppear { editingName = true }
        .accessibilityIdentifier("oled-matrix-editor")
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
