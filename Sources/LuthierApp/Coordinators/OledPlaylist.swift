import KeyboardKit
import OledStudio

struct OledPlaylist: Codable, Equatable {
    var assetIDs: [String] = []
    var stillSeconds = 3
    var slot = ""
    var random = false
    var lastSyncedAssetIDs: [String]? = nil

    static func nextPreviewIndex<R: RandomNumberGenerator>(current: Int, count: Int, random: Bool,
                                                          using rng: inout R) -> Int {
        TrueRandomPicker.pick(from: Array(0..<count), currentIndex: current, random: random,
                              avoidCurrent: false, using: &rng) ?? 0
    }
}

extension OledPlaylist {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        assetIDs = try values.decodeIfPresent([String].self, forKey: .assetIDs) ?? []
        stillSeconds = try values.decodeIfPresent(Int.self, forKey: .stillSeconds) ?? 3
        slot = try values.decodeIfPresent(String.self, forKey: .slot) ?? ""
        random = try values.decodeIfPresent(Bool.self, forKey: .random) ?? false
        lastSyncedAssetIDs = try values.decodeIfPresent([String].self, forKey: .lastSyncedAssetIDs)
    }
}

enum OledQueueOrder {
    /// The clicked index describes the visible queue, including any intentional duplicate entries.
    static func move<Item>(_ entries: inout [Item], at index: Int, by offset: Int) -> Bool {
        let (destination, overflow) = index.addingReportingOverflow(offset)
        guard offset != 0, !overflow, entries.indices.contains(index), entries.indices.contains(destination) else { return false }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: destination)
        return true
    }
}

@MainActor
extension StudioModel {
    // Inherit legacy template assignments until this device first changes a slot.
    var slotAssignments: [String: String] {
        get {
            guard let id = template?.id else { return [:] }
            return displayPreferenceKey.flatMap { oledAssignments[$0] } ?? oledAssignments[id] ?? [:]
        }
        set {
            guard let key = displayPreferenceKey ?? template?.id else { return }
            oledAssignments[key] = newValue
        }
    }

    // Keep the active queue at the original key, including on legacy installations.
    // Stash the others as ordinary playlists so deletion and deduplication cover them too.
    private func inactivePlaylistKey(device: String, slot: String) -> String {
        "queue.v2.\(device.utf8.count):\(device):\(slot)"
    }

    var selectedPlaylistSlot: String {
        get {
            guard let slots = template?.oled?.slots, let first = slots.first else { return "" }
            if let key = displayPreferenceKey, let list = oledPlaylists[key] {
                return slots.contains { $0.id == list.slot } ? list.slot : first.id
            }
            return matrixSlots?.a ?? first.id
        }
        set { selectPlaylist(newValue) }
    }

    func playbackRoleTitle(_ slot: String) -> String {
        guard let roles = template?.oled?.dualSlotRoles(swapped: dualSlotSwapped) else { return "屏幕" }
        if slot == roles.idle { return "待机" }
        if slot == roles.active { return "触发" }
        return "屏幕 \(slot)"
    }

    private func storedPlaylist(for slot: String) -> OledPlaylist {
        guard let key = displayPreferenceKey else { return .init(slot: slot) }
        let storage = slot == selectedPlaylistSlot ? key : inactivePlaylistKey(device: key, slot: slot)
        var list = oledPlaylists[storage] ?? .init()
        list.slot = slot
        list.stillSeconds = min(60, max(1, list.stillSeconds))
        return list
    }

    func playlist(for slot: String) -> OledPlaylist {
        var list = storedPlaylist(for: slot)
        if !list.assetIDs.isEmpty {
            let available = Set(displayAssets.map(\.id))
            list.assetIDs.removeAll { !available.contains($0) }
        }
        return list
    }

    private func savePlaylist(_ list: OledPlaylist, selecting: Bool) {
        guard let key = displayPreferenceKey, template?.oled?.slots.contains(where: { $0.id == list.slot }) == true else {
            return
        }
        let stored = storedPlaylist(for: list.slot)
        var list = list
        if list.assetIDs != stored.assetIDs || list.stillSeconds != stored.stillSeconds || list.random != stored.random {
            list.lastSyncedAssetIDs = nil
        }
        if playlistLockedForRotation(list.slot), list != stored {
            message = "这条队列正在轮换。停止定时后再修改。"
            return
        }
        let selected = selectedPlaylistSlot
        var queues = oledPlaylists
        if list.slot == selected {
            queues[key] = list
        } else if selecting {
            // Selection is local: never retarget a queue, restage a slot, or start a transfer.
            queues[inactivePlaylistKey(device: key, slot: selected)] = storedPlaylist(for: selected)
            queues[inactivePlaylistKey(device: key, slot: list.slot)] = nil
            queues[key] = list
        } else {
            if queues[key] == nil { queues[key] = OledPlaylist(slot: selected) }
            queues[inactivePlaylistKey(device: key, slot: list.slot)] = list
        }
        oledPlaylists = queues
    }

    func selectPlaylist(_ slot: String) {
        guard slot != selectedPlaylistSlot else { return }
        savePlaylist(storedPlaylist(for: slot), selecting: true)
    }

    func appendToPlaylist(_ ids: [String], slot: String) {
        guard !isUploading, !ids.isEmpty else { return }
        let available = Set(displayAssets.map(\.id))
        var list = storedPlaylist(for: slot)
        list.assetIDs.append(contentsOf: ids.filter { available.contains($0) })
        savePlaylist(list, selecting: false)
    }

    func removeFromPlaylist(at index: Int, slot: String) {
        guard !isUploading else { return }
        var list = playlist(for: slot)
        guard list.assetIDs.indices.contains(index) else { return }
        list.assetIDs.remove(at: index)
        savePlaylist(list, selecting: false)
    }

    func movePlaylistItem(at index: Int, by offset: Int, slot: String) {
        guard !isUploading else { return }
        var list = playlist(for: slot)
        if OledQueueOrder.move(&list.assetIDs, at: index, by: offset) {
            savePlaylist(list, selecting: false)
        }
    }

    var oledPlaylist: OledPlaylist {
        get { playlist(for: selectedPlaylistSlot) }
        set {
            guard !isUploading else { return }
            savePlaylist(newValue, selecting: true)
        }
    }

    func playbackPlan(for spec: DisplaySpec, slot: String? = nil) -> OledPlaybackPlan {
        playbackPlan(storedPlaylist(for: slot ?? selectedPlaylistSlot), spec: spec)
    }

    func syncedPlaybackPlan(for spec: DisplaySpec, slot: String? = nil) -> OledPlaybackPlan {
        var list = storedPlaylist(for: slot ?? selectedPlaylistSlot)
        if list.random, let order = list.lastSyncedAssetIDs, order.sorted() == list.assetIDs.sorted() {
            list.assetIDs = order
        }
        return playbackPlan(list, spec: spec)
    }

    private func playbackPlan(_ list: OledPlaylist, spec: DisplaySpec) -> OledPlaybackPlan {
        let lookup = Dictionary(uniqueKeysWithValues: displayAssets.map { ($0.id, $0) })
        return .init(list.assetIDs.compactMap { lookup[$0] }, spec: spec, stillSeconds: list.stillSeconds)
    }

    func isPlaylistSlot(_ slot: String) -> Bool {
        slotAssignments[slot]?.hasPrefix(OledPlaybackPlan.receiptPrefix) == true
    }

    func hasUploadReceipt(for plan: OledPlaybackPlan, in slot: String) -> Bool {
        guard !interruptedSlots.contains(slot), let saved = mirror?.oledReceipts[slot],
              plan.assets.allSatisfy({ unsavedPixels[$0.id] == nil && recipeSaveTasks[$0.id] == nil }),
              let receipt = plan.receipt else { return false }
        return saved.matches(receipt)
    }

    func recordPlaylist(_ plan: OledPlaybackPlan, slot: String) {
        guard let key = displayPreferenceKey, let receipt = plan.receipt else { return }
        slotAssignments[slot] = receipt.assetID
        if oledPreviewSlot == slot { oledPreviewSlot = nil }
        dualSlotPreferences[key] = false
        dualSlotRecoveryPending = false
    }
}
