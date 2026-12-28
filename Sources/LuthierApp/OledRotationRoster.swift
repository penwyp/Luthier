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

    static func visibleIDs<ID: Hashable>(_ library: [ID], queue: [ID], onlyQueued: Bool) -> [ID] {
        // Queue-only is just a projection of the same tiles, not another editable roster.
        return additions(onlyQueued ? queue : library + queue, queued: [])
    }
}

/// One gallery: click a tile to preview, use its selection control to change queue membership.
struct OledRotationRoster: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let scope: OledMatrixScope
    let locked: Bool
    @State private var query = ""
    @State private var onlyQueued = false
    @State private var focusedID: String?
    @State private var dragSession = UUID()

    private struct Tile: Identifiable {
        let id: String
        let title: String
        let detail: String
        let assets: [OledAssetSummary?]
        let available: Bool

        var cover: OledAssetSummary? { assets.compactMap { $0 }.first }
    }

    var body: some View {
        let queue = queueIDs
        let positions = Dictionary(grouping: queue.indices, by: { queue[$0] })
        let tiles = sourceTiles(queue: queue)
        let lookup = Dictionary(tiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visible = OledRotationRosterFilter.visibleIDs(tiles.map(\.id), queue: queue, onlyQueued: onlyQueued)
            .compactMap { lookup[$0] }
            .filter { OledRotationRosterFilter.matches(query, names: [$0.title, $0.detail]) }
        let additions = visible.filter { $0.available && positions[$0.id] == nil }.map(\.id)
        let reorderable = onlyQueued && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && positions.count == queue.count && !locked

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("搜索动画或配对", text: $query).textFieldStyle(ThemedTextFieldStyle())
                    .frame(maxWidth: 340).accessibilityIdentifier("oled-rotation-search")
                Toggle("仅已选（\(positions.count)）", isOn: $onlyQueued)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("oled-rotation-selected-filter")
                Spacer(minLength: 0)
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !additions.isEmpty {
                    Button("勾选这 \(additions.count) 项") { add(additions) }
                        .oledToolButton().disabled(locked)
                        .accessibilityIdentifier("oled-rotation-add-visible")
                }
            }
            if onlyQueued && !locked && queue.count > 1 {
                Text(reorderable ? "拖动勾选的卡片排序。" : (positions.count != queue.count
                    ? "旧队列含重复项，保留原顺序。" : "清空搜索后可拖动排序。"))
                    .font(.caption).foregroundStyle(theme.muted)
            }
            HStack(alignment: .top, spacing: 12) {
                if visible.isEmpty {
                    ContentUnavailableView(onlyQueued ? "没有符合条件的已选项" : "没有找到动画", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 10) {
                            ForEach(visible) { tile in
                                let cell = card(tile, orders: positions[tile.id] ?? [])
                                if reorderable {
                                    cell
                                        .onDrag { NSItemProvider(object: token(tile.id) as NSString) }
                                        .dropDestination(for: String.self) { received, _ in
                                            guard canEdit, queue == queueIDs, received.count == 1,
                                                  let key = queue.first(where: { token($0) == received[0] }),
                                                  let source = positions[key]?.first,
                                                  let target = positions[tile.id]?.first, source != target else { return false }
                                            move(from: source, to: target)
                                            return true
                                        }
                                } else {
                                    cell
                                }
                            }
                        }.padding(1)
                    }.accessibilityIdentifier("oled-active-rotation-roster")
                }
                if let focused = visible.first(where: { $0.id == focusedID }), let spec = studio.template?.oled {
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(focused.title).font(.headline).lineLimit(2)
                            OledLiveSelectionPreview(studio: studio, spec: spec, assets: focused.assets,
                                roles: scope == .pair ? ["待机", "触发"] : [])
                                .id(focused.id)
                            if reorderable, let index = positions[focused.id]?.first {
                                HStack {
                                    Button("上移", systemImage: "chevron.up") { move(from: index, to: index - 1) }
                                        .oledToolButton().disabled(index == 0)
                                    Button("下移", systemImage: "chevron.down") { move(from: index, to: index + 1) }
                                        .oledToolButton().disabled(index == queue.count - 1)
                                }
                            }
                        }.padding(8)
                    }.frame(width: 254)
                }
            }
        }
        .frame(minHeight: 240, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: scope) { clearFocus() }
        .onChange(of: studio.selection) { clearFocus() }
        .onChange(of: slot) { clearFocus() }
        .onChange(of: locked) { dragSession = UUID() }
    }

    private var slot: String? {
        scope == .a ? studio.matrixSlots?.a : scope == .b ? studio.matrixSlots?.b : nil
    }
    private var queueIDs: [String] {
        if scope == .pair { return studio.pairRotationQueue.map { $0.id.uuidString } }
        guard let slot else { return [] }
        return studio.playlist(for: slot).assetIDs
    }
    private var canEdit: Bool {
        !locked && !studio.matrixRotating && !studio.isUploading && studio.matrixSlots != nil
    }

    private func sourceTiles(queue: [String]) -> [Tile] {
        let assets = studio.displayAssets
        let lookup = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if scope == .pair {
            let pairs = studio.oledAssetPairs
            let eligible = studio.matrixEligibleAssets(Set(pairs.flatMap { [$0.a, $0.b] }))
            return pairs.map { pair in
                let a = lookup[pair.a], b = lookup[pair.b]
                return Tile(id: pair.id.uuidString, title: pair.name,
                            detail: "待机：\(a?.name ?? "缺失") · 触发：\(b?.name ?? "缺失")",
                            assets: [a, b], available: scope.includes(pair, in: eligible))
            }
        }
        let eligible = studio.matrixEligibleAssets(Set(lookup.keys))
        let ids = OledRotationRosterFilter.visibleIDs(assets.map(\.id), queue: queue, onlyQueued: false)
        return ids.map { id in
            let asset = lookup[id]
            return Tile(id: id, title: asset?.name ?? "素材缺失", detail: asset.map { "\($0.frameCount) 帧" } ?? "",
                        assets: [asset], available: eligible.contains(id))
        }
    }

    private func card(_ tile: Tile, orders: [Int]) -> some View {
        let included = !orders.isEmpty
        let focused = focusedID == tile.id
        return VStack(alignment: .leading, spacing: 5) {
            Button { focusedID = tile.id } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if let spec = studio.template?.oled {
                        OledGalleryArtwork(studio: studio, spec: spec, asset: tile.cover)
                    }
                    HStack(spacing: 4) {
                        Text(tile.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).help(tile.title)
                        Spacer(minLength: 3)
                        if !tile.available {
                            Text("不可用").font(.caption2).foregroundStyle(theme.emphasisText)
                        } else if scope == .pair {
                            Text("双画面").font(.caption2).foregroundStyle(theme.muted)
                        }
                    }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(focused ? .isSelected : [])
            .accessibilityHint("打开右侧预览，不修改轮播")

            Toggle(isOn: Binding(get: { included }, set: { value in
                if value { focusedID = tile.id; add([tile.id]) } else { remove(tile.id) }
            })) {
                Text(included ? (orders.count == 1 ? "已选 · \(orders[0] + 1)" : "已选 · \(orders.count) 次") : "加入轮播")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(locked || (!included && !tile.available))
            .accessibilityLabel(included ? "从轮播移除 \(tile.title)" : "加入轮播 \(tile.title)")
            .help("只改轮播名单，不写入键盘")
        }
        .padding(7).inspectorCard(theme, selected: focused)
    }

    private func add(_ ids: [String]) {
        guard canEdit else { return }
        let valid = OledRotationRosterFilter.additions(ids, queued: Set(queueIDs))
        if scope == .pair { studio.addToPairRotationQueue(valid.compactMap { UUID(uuidString: $0) }) }
        else if let slot { studio.appendToPlaylist(valid, slot: slot) }
    }

    private func remove(_ id: String) {
        guard canEdit else { return }
        if scope == .pair, let uuid = UUID(uuidString: id) {
            studio.removeFromPairRotationQueue([uuid])
        } else if let slot {
            let ids = queueIDs
            for i in ids.indices.reversed() where ids[i] == id { studio.removeFromPlaylist(at: i, slot: slot) }
        }
    }

    private func move(from: Int, to: Int) {
        guard canEdit else { return }
        if scope == .pair { studio.movePairRotationQueueItem(at: from, by: to - from) }
        else if let slot { studio.movePlaylistItem(at: from, by: to - from, slot: slot) }
    }

    private func token(_ id: String) -> String {
        "\(dragSession)|\(String(describing: studio.selection))|\(slot ?? scope.rawValue)|\(id)"
    }

    private func clearFocus() {
        query = ""; focusedID = nil; dragSession = UUID()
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
