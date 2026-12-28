import Foundation
import KeyboardKit
import OledStudio
import SwiftUI

/// Filter names without touching the saved order. The bulk button operates on this exact visible set.
enum OledRotationRosterFilter {
    static func matches(_ query: String, names: [String]) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { word in
            names.contains { $0.localizedStandardContains(String(word)) }
        }
    }

    static func additions<ID: Hashable>(_ visible: [ID], queued: Set<ID>) -> [ID] {
        var seen = queued
        return visible.filter { seen.insert($0).inserted }
    }
}

/// A pair is a reusable library definition; only explicit queue entries are scheduled.
struct OledRotationRoster: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let scope: OledMatrixScope
    let locked: Bool
    @State private var query = ""
    @State private var dragSession = UUID()
    @FocusState private var searchFocused: Bool

    private struct Entry: Identifiable {
        let index: Int
        let key: String
        let title: String
        let detail: String
        let assets: [OledAssetSummary?]
        let eligible: Bool
        let duplicate: Bool
        let playing: Bool

        var id: Int { index }
    }

    private struct Candidate: Identifiable {
        let id: String
        let title: String
        let detail: String
        let assets: [OledAssetSummary?]
    }

    var body: some View {
        let assets = studio.displayAssets
        let lookup = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let referenced = scope == .pair
            ? Set(studio.oledAssetPairs.flatMap { [$0.a, $0.b] }) : Set(lookup.keys)
        let eligible = studio.matrixEligibleAssets(referenced)
        let entries = roster(lookup, eligible: eligible)
        let queued = Set(entries.map(\.key))
        let candidates = library(assets, lookup: lookup, queued: queued, eligible: eligible)
        let visible = candidates.filter { OledRotationRosterFilter.matches(query, names: [$0.title, $0.detail]) }
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(scope == .pair ? "可加入的配对" : "可加入的素材").font(.headline)
                    Text("\(visible.count) 项").font(.caption).foregroundStyle(theme.muted)
                    Spacer(minLength: 6)
                    if !visible.isEmpty {
                        Button("加入这 \(visible.count) 项", systemImage: "plus") {
                            add(visible.map(\.id))
                        }
                        .oledToolButton().disabled(locked)
                        .help("按左侧显示顺序加到队尾，不会写入键盘")
                        .accessibilityIdentifier("oled-rotation-add-visible")
                    }
                }
                HStack(spacing: 8) {
                    TextField(scope == .pair ? "搜配对名或素材名" : "搜素材名", text: $query)
                        .textFieldStyle(ThemedTextFieldStyle())
                        .focused($searchFocused)
                        .accessibilityIdentifier("oled-rotation-search")
                    if !query.isEmpty {
                        Button("清空搜索", systemImage: "xmark.circle.fill") { query = ""; searchFocused = true }
                            .labelStyle(.iconOnly).oledToolButton(.icon)
                    }
                }
                if visible.isEmpty {
                    empty(candidates.isEmpty ? "没有可加入的内容" : "没有搜索结果",
                          detail: candidates.isEmpty ? "已在队列或暂不可用的内容不会重复出现在左侧。" : "试试组名、编号或素材名。")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(visible) { candidate in
                                HStack(spacing: 8) {
                                    posters(candidate.assets)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.title).lineLimit(1)
                                        Text(candidate.detail).font(.caption2).foregroundStyle(theme.muted).lineLimit(1)
                                    }.help(candidate.detail)
                                    Spacer(minLength: 4)
                                    Button("加入 \(candidate.title)", systemImage: "plus.circle") { add([candidate.id]) }
                                        .labelStyle(.iconOnly).oledToolButton(.icon).disabled(locked)
                                }
                                .padding(6).inspectorCard(theme)
                            }
                        }
                    }
                }
            }.frame(minWidth: 255, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("轮播队列").font(.headline)
                    Text("\(entries.count) 项 · \(entries.filter { $0.eligible && !$0.duplicate }.count) 可用")
                        .font(.caption).foregroundStyle(theme.muted)
                    Spacer(minLength: 4)
                }
                Text(locked ? "轮播运行或同步期间，队列只读。" : "加入、移除和调序只改名单，不写入键盘。")
                    .font(.caption).foregroundStyle(theme.muted)
                if entries.isEmpty {
                    empty("队列为空", detail: "从左边加一项可换一次，加两项即可开启定时轮播。")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(entries) { entry in
                                if locked {
                                    row(entry, count: entries.count)
                                } else {
                                    row(entry, count: entries.count)
                                        .dropDestination(for: String.self) { items, _ in
                                            // Accept a row of this exact displayed queue, not another scope,
                                            // device, external text, or a row whose index changed mid-drag.
                                            let current = scope == .pair ? studio.pairRotationQueue.map { $0.id.uuidString }
                                                : slot.map { studio.playlist(for: $0).assetIDs } ?? []
                                            guard canEdit(), current == entries.map(\.key),
                                                  items.count == 1, let token = items.first,
                                                  let source = entries.first(where: { dragToken($0) == token }),
                                                  source.index != entry.index else { return false }
                                            move(source, by: entry.index - source.index)
                                            return true
                                        }
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("oled-active-rotation-roster")
                }
            }.frame(minWidth: 295, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 240, maxHeight: .infinity)
        .onChange(of: scope) { query = ""; dragSession = UUID() }
        .onChange(of: studio.selection) { query = ""; dragSession = UUID() }
        .onChange(of: slot) { dragSession = UUID() }
        .onChange(of: locked) { dragSession = UUID() }
    }

    private var slot: String? {
        scope == .a ? studio.matrixSlots?.a : scope == .b ? studio.matrixSlots?.b : nil
    }

    private func roster(_ lookup: [String: OledAssetSummary], eligible: Set<String>) -> [Entry] {
        let confirmed = (studio.mirror?.oledReceipts ?? [:])
            .filter { !studio.interruptedSlots.contains($0.key) }
            .mapValues(\.assetID)
        if let slot {
            let ids = studio.playlist(for: slot).assetIDs
            var seen = Set<String>()
            return ids.enumerated().map { index, id in
                let asset = lookup[id]
                return Entry(index: index, key: id, title: asset?.name ?? "素材不可用", detail: "",
                             assets: [asset], eligible: eligible.contains(id),
                             duplicate: !seen.insert(id).inserted, playing: confirmed[slot] == id)
            }
        }
        guard let roles = studio.matrixSlots else { return [] }
        let pairs = studio.pairRotationQueue
        var seen = Set<[String]>()
        return pairs.enumerated().map { index, pair in
            let first = lookup[pair.a], second = lookup[pair.b]
            return Entry(index: index, key: pair.id.uuidString, title: pair.name,
                         detail: pairDetail(first, second), assets: [first, second],
                         eligible: eligible.contains(pair.a) && eligible.contains(pair.b),
                         duplicate: !seen.insert([pair.a, pair.b]).inserted,
                         playing: confirmed[roles.a] == pair.a && confirmed[roles.b] == pair.b)
        }
    }

    private func library(_ all: [OledAssetSummary], lookup: [String: OledAssetSummary],
                         queued: Set<String>, eligible: Set<String>) -> [Candidate] {
        if scope == .pair {
            let pairs = studio.oledAssetPairs
                var defined = Set(studio.pairRotationQueue.map { [$0.a, $0.b] })
            return pairs.compactMap { pair in
                let id = pair.id.uuidString
                guard !queued.contains(id), scope.includes(pair, in: eligible),
                      defined.insert([pair.a, pair.b]).inserted else { return nil }
                let first = lookup[pair.a], second = lookup[pair.b]
                return Candidate(id: id, title: pair.name, detail: pairDetail(first, second), assets: [first, second])
            }
        }
        guard slot != nil else { return [] }
        return all.compactMap { asset in
            guard eligible.contains(asset.id), !queued.contains(asset.id) else { return nil }
            return Candidate(id: asset.id, title: asset.name, detail: "\(asset.frameCount) 帧", assets: [asset])
        }
    }

    private func pairDetail(_ a: OledAssetSummary?, _ b: OledAssetSummary?) -> String {
        "待机：\(a?.name ?? "缺失") · 触发：\(b?.name ?? "缺失")"
    }

    private func canEdit() -> Bool {
        !locked && !studio.matrixRotating && !studio.isUploading && studio.matrixSlots != nil
    }

    private func add(_ ids: [String]) {
        guard canEdit() else { return }
        if scope == .pair {
            let queued = Set(studio.pairRotationQueue.map { $0.id.uuidString })
            studio.addToPairRotationQueue(OledRotationRosterFilter.additions(ids, queued: queued).compactMap { UUID(uuidString: $0) })
        } else if let slot {
            let queued = Set(studio.playlist(for: slot).assetIDs)
            studio.appendToPlaylist(OledRotationRosterFilter.additions(ids, queued: queued), slot: slot)
        }
    }

    private func move(_ entry: Entry, by offset: Int) {
        guard canEdit() else { return }
        if scope == .pair {
            studio.movePairRotationQueueItem(at: entry.index, by: offset)
        } else if let slot {
            studio.movePlaylistItem(at: entry.index, by: offset, slot: slot)
        }
    }

    private func remove(_ entry: Entry) {
        guard canEdit() else { return }
        if scope == .pair, let id = UUID(uuidString: entry.key) {
            studio.removeFromPairRotationQueue([id])
        } else if let slot {
            studio.removeFromPlaylist(at: entry.index, slot: slot)
        }
    }

    private func dragToken(_ entry: Entry) -> String {
        "\(dragSession.uuidString)|\(scope.rawValue)|\(entry.index)|\(entry.key)"
    }

    private func row(_ entry: Entry, count: Int) -> some View {
        HStack(spacing: 5) {
            if !locked {
                Image(systemName: "line.3.horizontal").foregroundStyle(theme.muted)
                    .padding(4).contentShape(Rectangle())
                    .onDrag { NSItemProvider(object: dragToken(entry) as NSString) }
                    .help("拖动调序，也可以用上移、下移")
                    .accessibilityHidden(true)
            }
            Text("\(entry.index + 1)").monospacedDigit().foregroundStyle(theme.muted).frame(minWidth: 16)
            posters(entry.assets)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).lineLimit(1)
                let state = !entry.eligible ? "暂不可换片" : entry.duplicate ? "重复，不再入选" : entry.playing ? "键盘已同步" : ""
                let detail = state.isEmpty ? entry.detail : state
                if !detail.isEmpty {
                    Text(detail).font(.caption2).foregroundStyle(theme.muted).lineLimit(1)
                }
            }.help(entry.detail)
            Spacer(minLength: 0)
            if !locked {
                Button("将 \(entry.title) 上移", systemImage: "chevron.up") { move(entry, by: -1) }
                    .labelStyle(.iconOnly).oledToolButton(.icon).disabled(entry.index == 0)
                Button("将 \(entry.title) 下移", systemImage: "chevron.down") { move(entry, by: 1) }
                    .labelStyle(.iconOnly).oledToolButton(.icon).disabled(entry.index + 1 == count)
                Button("移出 \(entry.title)", systemImage: "minus.circle") { remove(entry) }
                    .labelStyle(.iconOnly).oledToolButton(.icon).help("只从队列移除，不删除素材或配对")
            }
        }
        .padding(6).inspectorCard(theme, selected: entry.playing)
    }

    private func posters(_ assets: [OledAssetSummary?]) -> some View {
        HStack(spacing: 3) {
            ForEach(assets.indices, id: \.self) { index in
                if let asset = assets[index], let spec = studio.template?.oled {
                    OledPoster(cache: studio.posters, asset: asset, spec: spec)
                        .id(asset.id)
                        .frame(width: 43, height: 26)
                        .help(asset.name)
                } else {
                    Image(systemName: "photo").foregroundStyle(theme.muted).frame(width: 43, height: 26)
                }
            }
        }.accessibilityHidden(true)
    }

    private func empty(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
    }
}

struct OledRotationRosterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StudioSectionTitle(title: "轮播", icon: "list.number")
                Spacer()
                Button("完成") { dismiss() }.oledToolButton().keyboardShortcut(.cancelAction)
            }
            OledTimedReplacement(studio: studio, editsRoster: true)
        }
        .padding(18).frame(minWidth: 740, idealWidth: 900, minHeight: 460, idealHeight: 550)
        .foregroundStyle(theme.text).background(theme.surface)
    }
}
