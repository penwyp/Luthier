import OledStudio
import SwiftUI

@MainActor
extension StudioModel {
    var canCleanDuplicates: Bool {
        deletingAssetsTask == nil && importMediaTask == nil && !isUploading && !busy && recipeSaveTasks.isEmpty
            && pixelSaveTasks.isEmpty && unsavedPixels.isEmpty
    }

    func cleanDuplicates(_ pairs: [OledDuplicate]) async {
        guard canCleanDuplicates else { message = "请等素材保存、导入和同步完成后重试"; return }
        let targetIDs = Set(pairs.map { $0.copy.id })
        if let plan = matrixRotationSettings,
           !targetIDs.isDisjoint(with: rotationAssetIDs(for: plan)) {
            message = "所选素材正在轮换。停止定时后再清理。"
            return
        }
        var replacements = [String: String]()
        let current = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        for pair in pairs {
            guard canCleanDuplicates, !Task.isCancelled else { break }
            guard current[pair.original.id] == pair.original, current[pair.copy.id] == pair.copy else { continue }
            do {
                try await library.deleteDuplicate(pair)
                replacements[pair.copy.id] = pair.original.id
            } catch { continue }
        }
        if !replacements.isEmpty {
            // A timer may have started while the disk operation was suspended.
            if let plan = matrixRotationSettings,
               !Set(replacements.keys).isDisjoint(with: rotationAssetIDs(for: plan)) {
                stopMatrixRotation()
            }
            // Keep every playlist occurrence, including deliberate repeats. Hardware receipts
            // still describe the IDs last uploaded and must not be rewritten here.
            oledAssetPairs = oledAssetPairs.map { $0.remapping(replacements) }
            oledAssignments = oledAssignments.mapValues { $0.mapValues { replacements[$0] ?? $0 } }
            oledPlaylists = oledPlaylists.mapValues { playlist in
                var updated = playlist
                updated.assetIDs = playlist.assetIDs.map { replacements[$0] ?? $0 }
                if updated.assetIDs != playlist.assetIDs { updated.lastSyncedAssetIDs = nil }
                return updated
            }
            assets.removeAll { replacements[$0.id] != nil }
            if let selectedOledAssetID, let id = replacements[selectedOledAssetID] {
                if let slot = oledPreviewSlot { previewOledSlot(slot) } else { previewOledAsset(id) }
            }
        }
        let summary = "已清理 \(replacements.count) 个重复素材"
        if replacements.count == pairs.count {
            message = summary
        } else {
            errorMessage = "\(summary)，\(pairs.count - replacements.count) 个未清理，请重新扫描。"
        }
    }
}

struct OledDuplicateCleanup: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    @State private var duplicates: [OledDuplicate]?
    @State private var excluded = Set<String>()
    @State private var failure: String?
    @State private var removing = false

    var body: some View {
        let selected = duplicates?.filter { !excluded.contains($0.copy.id) } ?? []
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionTitle(title: "清理重复素材", icon: "square.on.square")
            if let failure {
                Text("扫描失败 · \(failure)").foregroundStyle(theme.emphasisText)
            } else if let duplicates {
                if duplicates.isEmpty {
                    Text("当前素材库没有重复素材。")
                } else {
                    Text("找到 \(duplicates.count) 个重复素材。每组保留最早导入的一份，槽位、配对和播放列表将自动改用保留的素材。")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("删除选中项").frame(maxWidth: .infinity, alignment: .leading)
                        Text("保留").frame(maxWidth: .infinity, alignment: .leading)
                    }.fontWeight(.semibold)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(duplicates, id: \.copy.id) { pair in
                                HStack {
                                    Toggle(isOn: Binding(get: { !excluded.contains(pair.copy.id) }, set: {
                                        if $0 { excluded.remove(pair.copy.id) } else { excluded.insert(pair.copy.id) }
                                    })) { Text(pair.copy.name).help(pair.copy.name) }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(pair.original.name).help(pair.original.name)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }.frame(height: min(220, CGFloat(duplicates.count) * 30))
                    Text("只删除本机副本，无法撤销。源文件和键盘内容不变，改用保留项的槽位可能需要重新同步。")
                        .foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ProgressView("正在比对完整帧和编辑参数…").controlSize(.small).frame(maxWidth: .infinity)
            }
            HStack {
                ThemedSecondaryButton(duplicates?.isEmpty == true || failure != nil ? "关闭" : "取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if duplicates?.isEmpty == false {
                    Button(removing ? "清理中…" : "删除 \(selected.count) 个副本", role: .destructive) {
                        removing = true
                        Task {
                            await studio.cleanDuplicates(selected)
                            dismiss()
                        }
                    }.disabled(selected.isEmpty || !studio.canCleanDuplicates)
                }
            }
        }
        .disabled(removing).interactiveDismissDisabled(removing)
        .toggleStyle(.checkbox).font(.system(size: 12)).foregroundStyle(theme.text)
        .padding(20).frame(width: 470).background(theme.surface)
        .task {
            do { duplicates = try await studio.library.duplicates(in: studio.displayAssets) }
            catch { failure = error.localizedDescription }
        }
    }
}
