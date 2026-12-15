import Foundation
import KeyboardKit
import OledStudio
import SwiftUI

/// A pair is a reusable material definition. Only explicit roster entries can be rotated.
struct OledRotationRoster: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let scope: OledMatrixScope
    let locked: Bool
    @State private var adding = false
    @State private var inspecting: Entry?

    private struct Entry: Identifiable {
        let index: Int
        let title: String
        let detail: String
        let pairID: UUID?
        let assets: [OledAssetSummary]
        let eligible: Bool
        let duplicate: Bool
        let playing: Bool

        var id: Int { index }
    }

    var body: some View {
        let entries = roster
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label(scope == .pair ? "配对轮换名单" : (scope == .a ? "待机队列" : "触发队列"),
                      systemImage: "list.number")
                    .font(.caption.weight(.semibold))
                Text("\(entries.filter { $0.eligible && !$0.duplicate }.count) 可用").font(.caption).foregroundStyle(theme.muted)
                Spacer(minLength: 0)
                Button(scope == .pair ? "选配对…" : "选素材…", systemImage: "plus") { adding = true }
                    .oledToolButton().disabled(locked)
                    .accessibilityIdentifier("oled-roster-add")
            }
            if entries.isEmpty {
                Text(scope == .pair ? "名单为空。新建配对不会自动加入轮换。" : "队列为空。选要参与换片的动画。")
                    .font(.caption).foregroundStyle(theme.muted)
                    .padding(.vertical, 5)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { entry in
                            row(entry, count: entries.count)
                        }
                    }
                }
                .frame(height: min(164, CGFloat(entries.count * 40)))
                .accessibilityIdentifier("oled-active-rotation-roster")
            }
        }
        .sheet(isPresented: $adding) {
            OledRotationPicker(studio: studio, scope: scope)
        }
        .sheet(item: $inspecting) { entry in
            if let spec = studio.template?.oled {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(entry.title).font(.headline)
                        Text(entry.detail).font(.caption).foregroundStyle(theme.muted)
                        HStack(spacing: 12) {
                            ForEach(Array(entry.assets.enumerated()), id: \.offset) { _, asset in
                                VStack {
                                    OledPoster(cache: studio.posters, asset: asset, spec: spec)
                                    Text(asset.name).lineLimit(1).help(asset.name)
                                }.frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .padding(18)
                }.frame(width: 420, height: 245)
            }
        }
        .onChange(of: scope) { adding = false; inspecting = nil }
        .onChange(of: studio.selection) { adding = false; inspecting = nil }
    }

    private var slot: String? {
        scope == .a ? studio.matrixSlots?.a : scope == .b ? studio.matrixSlots?.b : nil
    }

    private var roster: [Entry] {
        let lookup = Dictionary(uniqueKeysWithValues: studio.displayAssets.map { ($0.id, $0) })
        let confirmed = (studio.mirror?.oledReceipts ?? [:])
            .filter { !studio.interruptedSlots.contains($0.key) }
            .mapValues(\.assetID)
        if let slot {
            let ids = studio.playlist(for: slot).assetIDs
            let eligible = studio.matrixEligibleAssets(Set(ids))
            var seen = Set<String>()
            return ids.enumerated().map { index, id in
                let asset = lookup[id]
                return Entry(index: index, title: asset?.name ?? "素材不可用", detail: "",
                             pairID: nil, assets: [asset].compactMap { $0 }, eligible: eligible.contains(id),
                             duplicate: !seen.insert(id).inserted, playing: confirmed[slot] == id)
            }
        }
        guard let roles = studio.matrixSlots else { return [] }
        let pairs = studio.pairRotationQueue
        let eligible = studio.matrixEligibleAssets(Set(pairs.flatMap { [$0.a, $0.b] }))
        var seen = Set<[String]>()
        return pairs.enumerated().map { index, row in
            let first = lookup[row.a]
            let second = lookup[row.b]
            return Entry(index: index, title: row.name,
                         detail: "待机：\(first?.name ?? "缺失") · 触发：\(second?.name ?? "缺失")",
                         pairID: row.id, assets: [first, second].compactMap { $0 },
                         eligible: eligible.contains(row.a) && eligible.contains(row.b),
                         duplicate: !seen.insert([row.a, row.b]).inserted,
                         playing: confirmed[roles.a] == row.a && confirmed[roles.b] == row.b)
        }
    }

    private func row(_ entry: Entry, count: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                inspecting = entry
            } label: {
                HStack(spacing: 6) {
                    Text("\(entry.index + 1)").monospacedDigit().foregroundStyle(theme.muted).frame(minWidth: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).lineLimit(1)
                        let detail = rowDetail(entry)
                        if !detail.isEmpty {
                            Text(detail).font(.caption2).lineLimit(1).foregroundStyle(theme.muted).help(detail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("预览「\(entry.title)」，不会同步到键盘")
            .disabled(entry.assets.isEmpty)
            if !locked {
                Button("将 \(entry.title) 上移", systemImage: "chevron.up") { move(entry, by: -1) }
                    .labelStyle(.iconOnly).oledToolButton(.icon).disabled(entry.index == 0)
                    .help("在名单中上移")
                Button("将 \(entry.title) 下移", systemImage: "chevron.down") { move(entry, by: 1) }
                    .labelStyle(.iconOnly).oledToolButton(.icon).disabled(entry.index + 1 == count)
                    .help("在名单中下移")
                Button("从名单移除 \(entry.title)", systemImage: "minus.circle") {
                    if let id = entry.pairID { studio.removeFromPairRotationQueue([id]) }
                    else if let slot { studio.removeFromPlaylist(at: entry.index, slot: slot) }
                }
                .labelStyle(.iconOnly).oledToolButton(.icon).help("从名单移除，不删除素材")
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 5).inspectorCard(theme, selected: entry.playing)
    }

    private func rowDetail(_ entry: Entry) -> String {
        let state = !entry.eligible ? "暂不可换片" : entry.duplicate ? "重复，不再入选" : entry.playing ? "键盘已同步" : ""
        return [state, entry.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func move(_ entry: Entry, by offset: Int) {
        if entry.pairID != nil {
            studio.movePairRotationQueueItem(at: entry.index, by: offset)
        } else if let slot {
            studio.movePlaylistItem(at: entry.index, by: offset, slot: slot)
        }
    }
}

private struct OledRotationPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let scope: OledMatrixScope
    @State private var search = ""
    @State private var selected: [String] = []

    private struct Row: Identifiable {
        let id: String
        let title: String
        let detail: String
        let added: Bool
    }

    var body: some View {
        let rows = choices
        let visible = search.isEmpty ? rows : rows.filter { ($0.title + $0.detail).localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 12) {
            Text(scope == .pair ? "选择参与轮换的配对" : "选择参与换片的素材").font(.headline)
            Text("只修改名单，不写入键盘。按勾选顺序加入。").font(.caption).foregroundStyle(theme.muted)
            TextField("搜索名称", text: $search).textFieldStyle(ThemedTextFieldStyle())
            if visible.isEmpty {
                ContentUnavailableView("没有可选项目", systemImage: "tray")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(visible) { row in
                            Toggle(isOn: Binding(get: { selected.contains(row.id) || row.added }, set: { checked in
                                if checked { if !selected.contains(row.id) { selected.append(row.id) } }
                                else { selected.removeAll { $0 == row.id } }
                            })) {
                                VStack(alignment: .leading) {
                                    Text(row.title).lineLimit(1)
                                    Text(row.added ? "已在名单" : row.detail)
                                        .font(.caption2).foregroundStyle(theme.muted).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.checkbox).padding(7).disabled(row.added)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.oledToolButton().keyboardShortcut(.cancelAction)
                Button("加入 \(selected.count) 项") {
                    if scope == .pair { studio.addToPairRotationQueue(selected.compactMap(UUID.init(uuidString:))) }
                    else if let slot { studio.appendToPlaylist(selected, slot: slot) }
                    dismiss()
                }
                .oledToolButton(.primary).keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || studio.matrixRotating || studio.isUploading)
            }
        }
        .padding(16).frame(width: 412, height: 396)
        .background(theme.surface).foregroundStyle(theme.text)
    }

    private var slot: String? { scope == .a ? studio.matrixSlots?.a : studio.matrixSlots?.b }

    private var choices: [Row] {
        if scope == .pair {
            let names = Dictionary(uniqueKeysWithValues: studio.displayAssets.map { ($0.id, $0.name) })
            let inQueue = Set(studio.pairRotationQueue.map(\.id))
            return studio.oledAssetPairs.map {
                Row(id: $0.id.uuidString, title: $0.name,
                    detail: "待机：\(names[$0.a] ?? "缺失") · 触发：\(names[$0.b] ?? "缺失")",
                    added: inQueue.contains($0.id))
            }
        }
        guard let slot else { return [] }
        let inQueue = Set(studio.playlist(for: slot).assetIDs)
        return studio.displayAssets.map { Row(id: $0.id, title: $0.name,
                                            detail: "\($0.frameCount) 帧", added: inQueue.contains($0.id)) }
    }
}

struct OledRotationRosterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StudioSectionTitle(title: "定时换片", icon: "list.number")
                Spacer()
                Button("完成") { dismiss() }.oledToolButton().keyboardShortcut(.cancelAction)
            }
            OledTimedReplacement(studio: studio)
        }
        .padding(18).frame(width: 414)
        .foregroundStyle(theme.text).background(theme.surface)
    }
}
