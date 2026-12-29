import Carbon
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let studio: StudioModel
    let scope: OledMatrixScope
    let locked: Bool
    var showsScope = false
    @AppStorage("luthier.oledAssetSort") private var sort = OledAssetSort.newest
    @AppStorage("luthier.oledAutoplayPreviews") private var autoplayPreviews = false
    @FocusState private var searchFocused: Bool
    @State private var hoverID: String?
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

        var paired: Bool { assets.count == 2 }
        var missing: Bool { assets.contains { $0 == nil } }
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
            && positions.count == queue.count && canEdit

        let focused = visible.first(where: { $0.id == focusedID })
        let playCovers = autoplayPreviews && focused == nil

        return VStack(alignment: .leading, spacing: OledGalleryLayout.workspaceSpacing) {
            HStack(spacing: 10) {
                OledGallerySearch(title: "搜索动画或配对", query: $query, focused: $searchFocused)
                    .accessibilityIdentifier("oled-rotation-search")
                Text(visible.count == tiles.count ? "\(tiles.count) 项" : "\(visible.count) / \(tiles.count) 项")
                    .font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                Spacer(minLength: 0)
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !additions.isEmpty {
                    Button("勾选这 \(additions.count) 项") { add(additions) }
                        .oledToolButton().disabled(!canEdit)
                        .accessibilityIdentifier("oled-rotation-add-visible")
                }
                Button("仅已选（\(positions.count)）", systemImage: onlyQueued ? "checkmark.circle.fill" : "circle") {
                    onlyQueued.toggle()
                }.oledToolButton(onlyQueued ? .primary : .secondary)
                    .accessibilityAddTraits(onlyQueued ? .isSelected : [])
                    .accessibilityIdentifier("oled-rotation-selected-filter")
                    .help(reorderable ? "拖动卡片排序" : "只显示已勾选项；无搜索和重复项时可拖动排序")
                if showsScope { OledRotationScopePicker(studio: studio) }
            }
            if visible.isEmpty {
                ContentUnavailableView(onlyQueued ? "没有符合条件的已选项" : "没有匹配的素材",
                                       systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let spec = studio.template?.oled {
                OledGalleryViewport(keys: playCovers ? visible.map(\.id) : [], autoplay: playCovers,
                                    showsDrawer: focused != nil) { space, height, autoplayIDs in
                    LazyVGrid(columns: OledGalleryLayout.columns, spacing: OledGalleryLayout.rowSpacing) {
                        ForEach(visible) { tile in
                            let cell = card(tile, spec: spec, orders: positions[tile.id] ?? [],
                                            animating: focused == nil && studio.shouldAnimateUI && !reduceMotion
                                                && (autoplayPreviews ? autoplayIDs.contains(tile.id) : hoverID == tile.id))
                                .oledPreviewVisibility(tile.id, space: space, height: height, track: playCovers)
                                .onHover { inside in
                                    if inside { hoverID = tile.id }
                                    else if hoverID == tile.id { hoverID = nil }
                                }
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
                    }
                } drawer: {
                    if let focused {
                        OledGalleryDrawer(title: focused.title, studio: studio, spec: spec, assets: focused.assets,
                                          roles: focused.paired ? ["待机", "触发"] : [], close: { focusedID = nil }) {
                            if reorderable, let index = positions[focused.id]?.first {
                                Button("上移", systemImage: "chevron.up") { move(from: index, to: index - 1) }
                                    .oledToolButton().disabled(index == 0)
                                Button("下移", systemImage: "chevron.down") { move(from: index, to: index + 1) }
                                    .oledToolButton().disabled(index == queue.count - 1)
                            }
                        }.id(focused.id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("oled-active-rotation-roster")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity, alignment: .topLeading)
        .background {
            WindowKeyMonitor { event in
                guard !searchFocused, focused != nil, Int(event.keyCode) == kVK_Escape,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
                focusedID = nil
                return true
            }
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            if let focusedID, !ids.contains(focusedID) { self.focusedID = nil }
            hoverID = nil
        }
        .onChange(of: scope) { clearFocus() }
        .onChange(of: studio.selection) { clearFocus() }
        .onChange(of: slot) { clearFocus() }
        .onChange(of: locked) { dragSession = UUID() }
    }

    private var paired: Bool { scope == .pair && studio.matrixSlots != nil }
    private var slot: String? {
        guard let roles = studio.matrixSlots else { return studio.effectiveRotationSlot(for: studio.visibleMatrixRotationPlan) }
        return scope == .a ? roles.a : scope == .b ? roles.b : nil
    }
    private var queueIDs: [String] {
        if paired { return studio.pairRotationQueue.map { $0.id.uuidString } }
        guard let slot else { return [] }
        return studio.playlist(for: slot).assetIDs
    }
    private var canEdit: Bool {
        !locked && !studio.matrixRotating && !studio.isUploading && studio.hasRotationSlots
    }

    private func sourceTiles(queue: [String]) -> [Tile] {
        let assets = sort.sorted(studio.displayAssets)
        let lookup = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if paired {
            let pairs = studio.oledAssetPairs
            let eligible = studio.matrixEligibleAssets(Set(pairs.flatMap { [$0.a, $0.b] }))
            let paired = Set(pairs.flatMap { [$0.a, $0.b] })
            let groups = pairs.map { pair in
                let a = lookup[pair.a], b = lookup[pair.b]
                return Tile(id: pair.id.uuidString, title: pair.name,
                            detail: "待机：\(a?.name ?? "缺失") · 触发：\(b?.name ?? "缺失")",
                            assets: [a, b], available: scope.includes(pair, in: eligible))
            }
            // Single originals remain visible like the library; only a complete pair can join this queue.
            return groups + assets.filter { !paired.contains($0.id) }.map { asset in
                Tile(id: "original:\(asset.id)", title: asset.name, detail: "", assets: [asset], available: false)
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

    private func card(_ tile: Tile, spec: OledSpec, orders: [Int], animating: Bool) -> some View {
        let included = !orders.isEmpty
        let order = orders.count == 1 ? "第 \(orders[0] + 1) 项" : "出现 \(orders.count) 次"
        return OledGalleryTile(studio: studio, spec: spec, asset: tile.cover, title: tile.title,
                               badge: tile.missing ? "缺素材" : tile.paired ? "双画面" : nil,
                               focused: focusedID == tile.id, selected: included, animating: animating, open: {
                                   searchFocused = false
                                   focusedID = tile.id
                               }) {
            Toggle(isOn: Binding(get: { included }, set: { value in
                if value { add([tile.id]) } else { remove(tile.id) }
            })) { Text("加入轮播") }
            .toggleStyle(OledGallerySelectionStyle())
            .disabled(!canEdit || (!included && !tile.available))
            .accessibilityLabel(included ? "从轮播移除 \(tile.title)，\(order)" : "加入轮播 \(tile.title)")
            .help(included ? "\(order)；取消勾选只修改名单" : tile.available
                  ? "勾选加入轮播，不写入键盘"
                  : tile.missing || tile.paired || !paired ? "素材不可用" : "单段素材可用于仅待机或仅触发")
        }
    }

    private func add(_ ids: [String]) {
        guard canEdit else { return }
        let valid = OledRotationRosterFilter.additions(ids, queued: Set(queueIDs))
        if paired { studio.addToPairRotationQueue(valid.compactMap { UUID(uuidString: $0) }) }
        else if let slot { studio.appendToPlaylist(valid, slot: slot) }
    }

    private func remove(_ id: String) {
        guard canEdit else { return }
        if paired, let uuid = UUID(uuidString: id) {
            studio.removeFromPairRotationQueue([uuid])
        } else if let slot {
            let ids = queueIDs
            for i in ids.indices.reversed() where ids[i] == id { studio.removeFromPlaylist(at: i, slot: slot) }
        }
    }

    private func move(from: Int, to: Int) {
        guard canEdit else { return }
        if paired { studio.movePairRotationQueueItem(at: from, by: to - from) }
        else if let slot { studio.movePlaylistItem(at: from, by: to - from, slot: slot) }
    }

    private func token(_ id: String) -> String {
        "\(dragSession)|\(String(describing: studio.selection))|\(slot ?? scope.rawValue)|\(id)"
    }

    private func clearFocus() {
        query = ""; focusedID = nil; hoverID = nil; dragSession = UUID()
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
