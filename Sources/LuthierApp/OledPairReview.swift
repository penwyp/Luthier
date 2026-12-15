import KeyboardKit
import OledStudio
import SwiftUI

/// Opening recommendations is read-only, even when a library has never been grouped.
struct OledPairSuggestionsButton: View {
    let studio: StudioModel
    var scope: Set<String>? = nil
    @State private var reviewing = false

    var body: some View {
        let count = studio.suggestedMatrixPairs(in: scope).count
        Button("配对建议 · \(count)", systemImage: "wand.and.stars") { reviewing = true }
            .oledToolButton()
            .disabled(studio.importMediaTask != nil || studio.deletingAssetsTask != nil || studio.displayAssets.isEmpty)
            .help("检查同名的 -A 和 -B，确认后才会建立配对")
            .accessibilityIdentifier("oled-pair-suggestions")
            .sheet(isPresented: $reviewing) { OledPairSuggestionsSheet(studio: studio, scope: scope) }
    }
}

struct OledPairSuggestionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let scope: Set<String>?
    @State private var excluded = Set<String>()

    var body: some View {
        let proposals = studio.suggestedMatrixPairs(in: scope)
        let chosen = proposals.filter { !excluded.contains($0.a) }
        let names = Dictionary(uniqueKeysWithValues: studio.displayAssets.map { ($0.id, $0.name) })
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                StudioSectionTitle(title: "配对建议", icon: "wand.and.stars")
                Spacer()
                if !proposals.isEmpty {
                    Button(chosen.count == proposals.count ? "取消全选" : "全选") {
                        excluded = chosen.count == proposals.count ? Set(proposals.map(\.a)) : []
                    }.oledToolButton()
                }
            }
            Text("只匹配全库中唯一的同名 -A / -B，跳过重名、缺项和已有配对。不会改动当前内容或写入键盘。")
                .font(.callout).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            if proposals.isEmpty {
                ContentUnavailableView("暂无新配对", systemImage: "rectangle.split.2x1",
                                       description: Text("在「全部素材」中按住 ⌘ 选中两项，再右键选择「新建配对」。"))
                    .frame(height: 134)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        // A is unique among proposals. A regenerated pair UUID is not a selection key.
                        ForEach(proposals, id: \.a) { row in
                            HStack(spacing: 10) {
                                Toggle(row.name, isOn: Binding(get: { !excluded.contains(row.a) }, set: { selected in
                                    if selected { excluded.remove(row.a) } else { excluded.insert(row.a) }
                                })).toggleStyle(.checkbox).lineLimit(1).frame(width: 164, alignment: .leading)
                                name(names[row.a], side: "待机")
                                name(names[row.b], side: "触发")
                            }.padding(9).inspectorCard(theme, selected: !excluded.contains(row.a))
                        }
                    }
                }.frame(height: min(344, CGFloat(proposals.count) * 48))
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.oledToolButton().keyboardShortcut(.cancelAction)
                Button("建立 \(chosen.count) 组") {
                    // Only add checked proposals still valid at the point of confirmation.
                    let valid = studio.suggestedMatrixPairs(in: scope)
                    let matches = Dictionary(uniqueKeysWithValues: valid.map { ($0.a, $0.b) })
                    let count = studio.addMatrixPairs(chosen.filter { matches[$0.a] == $0.b })
                    studio.message = "已建立 \(count) 组配对"
                    dismiss()
                }
                .oledToolButton(.primary).keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || studio.importMediaTask != nil || studio.deletingAssetsTask != nil)
            }
        }.padding(20).frame(width: 634).foregroundStyle(theme.text).background(theme.surface)
    }

    private func name(_ value: String?, side: String) -> some View {
        HStack(spacing: 6) {
            Text(side).bold().foregroundStyle(side == "待机" ? theme.accentText : theme.emphasisText)
            Text(value ?? "素材缺失").lineLimit(1).truncationMode(.middle).help(value ?? "")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct OledManualPairSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: OledSpec
    @State var row: OledAssetPair

    var body: some View {
        let media = studio.displayAssets
        let a = media.first { $0.id == row.a }
        let b = media.first { $0.id == row.b }
        let duplicate = studio.oledAssetPairs.contains { $0.a == row.a && $0.b == row.b }
        let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 14) {
            StudioSectionTitle(title: "新建配对", icon: "rectangle.split.2x1")
            TextField("组名", text: $row.name).textFieldStyle(.roundedBorder)
            HStack(spacing: 12) {
                cell(a, side: "待机")
                Button("互换待机与触发", systemImage: "arrow.left.arrow.right") {
                    let oldA = row.a
                    row.a = row.b
                    row.b = oldA
                }.labelStyle(.iconOnly).oledToolButton(.icon).help("互换待机与触发")
                cell(b, side: "触发")
            }
            HStack {
                Text(duplicate ? "已有相同配对，可以互换待机与触发。" : "只保存配对，不改变当前内容或写入键盘。")
                    .font(.caption).foregroundStyle(duplicate ? theme.emphasisText : theme.muted)
                Spacer()
                Button("取消") { dismiss() }.oledToolButton().keyboardShortcut(.cancelAction)
                Button("保存配对") {
                    row.name = name
                    if studio.addMatrixPairs([row]) == 1 { studio.message = "已建立配对：\(name)" }
                    dismiss()
                }
                .oledToolButton(.primary).keyboardShortcut(.defaultAction)
                .disabled(duplicate || name.isEmpty || a == nil || b == nil || studio.matrixSlots == nil
                          || studio.deletingAssetsTask != nil || studio.importMediaTask != nil)
            }
        }.padding(20).frame(width: 548).foregroundStyle(theme.text).background(theme.surface)
    }

    private func cell(_ asset: OledAssetSummary?, side: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let asset {
                OledPoster(cache: studio.posters, asset: asset, spec: spec).id(asset.id)
                HStack {
                    Text(side).bold().foregroundStyle(side == "待机" ? theme.accentText : theme.emphasisText)
                    Text(asset.name).lineLimit(1).truncationMode(.middle).help(asset.name)
                }
            } else {
                Text("素材缺失")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
