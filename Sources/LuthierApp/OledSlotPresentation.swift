import SwiftUI

/// The same facts drive the asset manager, inspector, and menu bar. Flash persistence is separate.
enum OledSlotPresentation: Equatable {
    case unassigned, pending, queued, uploading(Int), synced, previousPlaylist, interrupted, failed(String), cancelled

    var title: String {
        switch self {
        case .unassigned: "未分配"
        case .pending: "待同步"
        case .queued: "等待同步"
        case let .uploading(percent): "同步中 \(percent)%"
        case .synced: "已同步"
        case .previousPlaylist: "上次写入"
        case .interrupted: "同步中断"
        case .failed: "同步失败"
        case .cancelled: "已取消同步"
        }
    }

    var icon: String {
        switch self {
        case .synced: "checkmark.circle.fill"
        case .uploading: "arrow.triangle.2.circlepath"
        case .interrupted, .failed: "exclamationmark.triangle"
        case .cancelled: "xmark.circle"
        case .unassigned: "circle.dotted"
        case .pending, .queued, .previousPlaylist: "clock"
        }
    }

    var allowsDisplaySelection: Bool {
        switch self {
        case .unassigned, .synced, .previousPlaylist: true
        default: false
        }
    }

    var detail: String {
        if case let .failed(reason) = self { return reason }
        return title
    }

    func color(_ theme: AppTheme) -> Color {
        switch self {
        case .synced, .uploading, .queued: theme.accentText
        case .interrupted, .failed: theme.emphasisText
        default: theme.muted
        }
    }
}

extension StudioModel {
    func requestOledAssetManager() {
        guard template?.oled != nil else { return }
        openOledAssetManager = true
    }

    @discardableResult
    func consumeOledAssetManagerRequest() -> Bool {
        let requested = openOledAssetManager
        openOledAssetManager = false
        return requested && template?.oled != nil
    }

    func oledSlotPresentation(_ slot: String) -> OledSlotPresentation {
        let assignment = slotAssignments[slot]
        let item = syncJob?.items.first { $0.slotID == slot }
        if isUploading, currentOledSyncSlotIDs.contains(slot), case let .uploading(progress, _) = item?.state {
            if progress.totalPackets <= 0 { return .queued }
            return .uploading(Int(min(1, max(0, progress.fraction)) * 100))
        }
        if isUploading, currentOledSyncSlotIDs.contains(slot), item?.state == .pending { return .queued }
        if interruptedSlots.contains(slot) { return .interrupted }
        if isOledSynced(slot) { return .synced }
        if let item, item.assetID == assignment {
            if case let .failed(reason) = item.state { return .failed(reason) }
            if item.state == .cancelled { return .cancelled }
        }
        if isPlaylistSlot(slot), assignment == mirror?.oledReceipts[slot]?.assetID { return .previousPlaylist }
        return assignment == nil ? .unassigned : .pending
    }

    func oledSlotAssetName(_ slot: String) -> String {
        if isUploading, currentOledSyncSlotIDs.contains(slot),
           let item = syncJob?.items.first(where: { $0.slotID == slot }) { return item.assetName }
        if let asset = assignedAsset(slot) { return asset.name }
        if isPlaylistSlot(slot), let spec = template?.oled {
            let plan = syncedPlaybackPlan(for: spec, slot: slot)
            if let first = plan.assets.first, hasUploadReceipt(for: plan, in: slot) {
                return plan.assets.count == 1 ? first.name : "\(first.name) 等 \(plan.assets.count) 段"
            }
            return "已写入的整列"
        }
        return slotAssignments[slot] == nil ? "未分配本地素材" : "本地素材缺失"
    }
}

struct OledSlotStatusLabel: View {
    @Environment(\.studioTheme) private var theme
    let status: OledSlotPresentation

    var body: some View {
        Label(status.title, systemImage: status.icon)
            .font(.caption.monospacedDigit()).foregroundStyle(status.color(theme))
            .fixedSize().help(status.detail)
    }
}
