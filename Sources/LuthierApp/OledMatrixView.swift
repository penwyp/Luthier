import KeyboardKit
import OledStudio
import SwiftUI

struct OledMatrixButton: View {
    let studio: StudioModel
    let spec: DisplaySpec
    @State private var open = false

    var body: some View {
        StudioChip(title: studio.matrixRotating ? "A/B 更新中" : "A/B 配对",
                   icon: studio.matrixRotating ? "repeat" : "rectangle.split.2x1",
                   selected: studio.matrixRotating, compact: true) { open = true }
            .help("管理配对素材、应用到两个槽位，或按范围换组")
            .sheet(isPresented: $open) { OledMatrixSheet(studio: studio, spec: spec) }
            .onChange(of: studio.selection) { open = false }
    }
}

private struct OledMatrixSheet: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    let spec: DisplaySpec

    @State private var scope: OledMatrixScope = .pair
    @State private var random = false
    @State private var query = ""
    @State private var draft: OledAssetPair?
    @State private var removing: OledAssetPair?

    private var rows: [OledAssetPair] { studio.oledAssetPairs }

    private var media: [OledAssetSummary] {
        studio.displayAssets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let assets = Dictionary(uniqueKeysWithValues: studio.displayAssets.map { ($0.id, $0) })
        let visible = query.isEmpty ? rows : rows.filter { row in
            [row.name, assets[row.a]?.name ?? "", assets[row.b]?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                StudioSectionTitle(title: "OLED 配对矩阵", icon: "rectangle.split.2x1")
                Text("\(rows.count) 组").font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                Spacer()
                ThemedSecondaryButton("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            controls
            HStack {
                TextField("搜索组名、A 或 B 素材", text: $query)
                    .textFieldStyle(.roundedBorder)
                Spacer(minLength: 12)
                Button("按名称配对") { studio.pairExistingMatrixAssets() }
                    .disabled(studio.displayAssets.isEmpty || studio.importMediaTask != nil)
                Button("新建配对", systemImage: "plus") {
                    draft = .init(name: "", a: "", b: "")
                }.disabled(studio.displayAssets.isEmpty)
                Menu("导出") {
                    Button("导出所有配对…") { studio.exportMatrixPackage(rows) }.disabled(rows.isEmpty)
                    Button("导出完整素材库…") { studio.exportOledPackage() }.disabled(studio.assets.isEmpty)
                }.fixedSize()
            }
            if visible.isEmpty {
                ContentUnavailableView(rows.isEmpty ? "还没有配对" : "没有匹配的配对",
                                       systemImage: "rectangle.split.2x1",
                                       description: Text(rows.isEmpty
                                           ? "将键盘版 ZIP 解压后，从素材库导入文件夹。同目录唯一的同名 -A / -B 会自动成组。"
                                           : "换个关键词，或清空搜索。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 12) {
                    Text("配对组").frame(width: 135, alignment: .leading)
                    Text("A 系列 → 槽 A").frame(maxWidth: .infinity, alignment: .leading)
                    Text("B 系列 → 槽 B").frame(maxWidth: .infinity, alignment: .leading)
                    Text("操作").frame(width: 114, alignment: .leading)
                }.font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(visible) { row in matrixRow(row, lookup: assets) }
                    }
                }
            }
            footer
        }
        .padding(20).frame(width: 770, height: 540)
        .font(.callout).foregroundStyle(theme.text).background(theme.surface)
        .onAppear {
            if let running = studio.matrixRotationSettings {
                scope = running.scope
                random = running.random
            }
        }
        .sheet(item: $draft) { value in
            OledPairEditor(initial: value, assets: media, existing: rows) { updated in
                if let index = studio.oledAssetPairs.firstIndex(where: { $0.id == updated.id }) {
                    studio.oledAssetPairs[index] = updated
                } else {
                    _ = studio.addMatrixPairs([updated])
                }
                draft = nil
            }
        }
        .alert("拆散配对？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { row in
            Button("拆散配对", role: .destructive) { studio.oledAssetPairs.removeAll { $0.id == row.id }; removing = nil }
            Button("取消", role: .cancel) { removing = nil }
        } message: { _ in Text("只移除组关系，素材和键盘上已同步的内容会保留。") }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("更新范围", selection: $scope) {
                    ForEach(OledMatrixScope.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).frame(width: 242).disabled(studio.matrixRotating)
                Picker("取组方式", selection: $random) {
                    Text("顺序").tag(false)
                    Text("随机").tag(true)
                }.labelsHidden().frame(width: 88).disabled(studio.matrixRotating)
                Spacer()
                Button(random ? "抽一组" : "下一组") { studio.changeMatrix(scope: scope, random: random) }
                    .disabled(!ready || studio.matrixRotating)
                Menu(studio.matrixRotating ? "更新中 · 停止" : "定时更新") {
                    if studio.matrixRotating {
                        Button("停止定时更新") { studio.stopMatrixRotation() }
                    } else {
                        ForEach([2, 5, 10, 15, 30, 60], id: \.self) { value in
                            Button("每 \(value) 分钟") {
                                studio.changeMatrix(scope: scope, random: random, every: value)
                            }.disabled(!ready)
                        }
                    }
                }.fixedSize()
            }
            if let running = studio.matrixRotationSettings {
                Label("\(running.scope.title) · \(running.random ? "随机" : "顺序") · 每 \(running.minutes) 分钟 · 应用开启期间",
                      systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(theme.accentText)
            } else {
                Text("整组更新保持 A/B 配对；单槽更新不改另一槽。随机每次独立抽取，可能重复。")
                    .font(.caption).foregroundStyle(theme.muted)
            }
        }
        .padding(12).inspectorCard(theme)
    }

    private var ready: Bool {
        studio.canApplyMatrix && rows.contains { studio.matrixEligible($0, scope: scope) }
    }

    private func matrixRow(_ row: OledAssetPair, lookup: [String: OledAssetSummary]) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).lineLimit(1).fontWeight(.semibold).help(row.name)
                if studio.matrixLastRow[.pair] == row.id { Text("上次整组").font(.caption2).foregroundStyle(theme.accentText) }
            }.frame(width: 135, alignment: .leading)
            cell(lookup[row.a], slot: studio.matrixSlots?.a)
            cell(lookup[row.b], slot: studio.matrixSlots?.b)
            HStack(spacing: 4) {
                Button("应用 A+B") { studio.applyMatrixPair(row, scope: .pair) }
                    .disabled(!studio.canApplyMatrix || !studio.matrixEligible(row, scope: .pair))
                    .help("一键同步两个槽位；硬件分别写入，失败时不显示整组成功")
                Menu {
                    Button("编辑配对…") { draft = row }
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
                    Image(systemName: "ellipsis.circle").accessibilityLabel("配对操作")
                }.menuIndicator(.hidden).fixedSize()
            }.frame(width: 114, alignment: .leading)
        }.padding(8).inspectorCard(theme)
    }

    private func move(_ row: OledAssetPair, by delta: Int) {
        guard let index = rows.firstIndex(where: { $0.id == row.id }), rows.indices.contains(index + delta) else { return }
        studio.oledAssetPairs.swapAt(index, index + delta)
    }

    private func cell(_ asset: OledAssetSummary?, slot: String?) -> some View {
        HStack(spacing: 7) {
            if let asset {
                OledPoster(cache: studio.posters, asset: asset, spec: spec).frame(width: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(asset.name).lineLimit(1).help(asset.name)
                    if let slot, studio.assignedAsset(slot)?.id == asset.id {
                        let synced = studio.isOledSynced(slot)
                        Text(synced ? "已同步" : "待同步").font(.caption2)
                            .foregroundStyle(synced ? theme.accentText : theme.muted)
                    }
                }
            } else {
                Text("素材缺失 · 可编辑").font(.caption).foregroundStyle(.orange)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var footer: some View {
        if studio.isUploading {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在同步槽位…")
                Spacer()
                Button("取消本次同步") { studio.stopMatrixRotation(); studio.cancelUpload() }
            }.font(.caption)
        } else if let message = studio.message {
            Text(message).font(.caption).foregroundStyle(theme.muted).lineLimit(2)
        }
    }
}

private struct OledPairEditor: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let assets: [OledAssetSummary]
    let existing: [OledAssetPair]
    let save: (OledAssetPair) -> Void
    @State private var row: OledAssetPair
    @State private var assetQuery = ""

    init(initial: OledAssetPair, assets: [OledAssetSummary], existing: [OledAssetPair], save: @escaping (OledAssetPair) -> Void) {
        self.assets = assets
        self.existing = existing
        self.save = save
        _row = State(initialValue: initial)
    }

    var body: some View {
        let ids = Set(assets.map(\.id))
        let identical = existing.contains { $0.id != row.id && $0.a == row.a && $0.b == row.b }
        VStack(alignment: .leading, spacing: 13) {
            StudioSectionTitle(title: "编辑 A/B 配对", icon: "rectangle.split.2x1")
            TextField("组名", text: $row.name).textFieldStyle(.roundedBorder)
            TextField("筛选可选素材（A、B 可独立选择）", text: $assetQuery).textFieldStyle(.roundedBorder)
            picker("槽 A", selection: $row.a, valid: ids.contains(row.a))
            picker("槽 B", selection: $row.b, valid: ids.contains(row.b))
            Button("交换 A 与 B", systemImage: "arrow.left.arrow.right") {
                let oldA = row.a
                row.a = row.b
                row.b = oldA
            }.disabled(row.a == row.b)
            if identical { Text("这两个素材已经按相同顺序配对。").font(.caption).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                ThemedPrimaryButton("保存配对", icon: "checkmark") {
                    row.name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(row)
                }.disabled(row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                           || !ids.contains(row.a) || !ids.contains(row.b) || identical)
            }
        }.padding(20).frame(width: 420).foregroundStyle(theme.text).background(theme.surface)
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
