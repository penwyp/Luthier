import KeyboardKit
import OledStudio

struct OledPlaylist: Codable, Equatable {
    var assetIDs: [String] = []
    var stillSeconds = 3
    var slot = ""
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

    var oledPlaylist: OledPlaylist {
        get {
            guard let slots = template?.oled?.slots, let first = slots.first else { return .init() }
            var list = displayPreferenceKey.flatMap { oledPlaylists[$0] } ?? .init()
            if !slots.contains(where: { $0.id == list.slot }) { list.slot = first.id }
            list.stillSeconds = min(60, max(1, list.stillSeconds))
            if !list.assetIDs.isEmpty {
                let available = Set(displayAssets.map(\.id))
                list.assetIDs.removeAll { !available.contains($0) }
            }
            return list
        }
        set {
            guard !isUploading, let key = displayPreferenceKey else { return }
            oledPlaylists[key] = newValue
        }
    }

    func playbackPlan(for spec: DisplaySpec) -> OledPlaybackPlan {
        let list = oledPlaylist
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
