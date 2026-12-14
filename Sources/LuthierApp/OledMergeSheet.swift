import KeyboardKit
import OledStudio
import SwiftUI

struct OledMergeSheet: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    let spec: DisplaySpec
    @State private var title = "合并动画"
    @State private var clips: [OledAssetSummary] = []
    @State private var saving = false
    @State private var failure: String?

    private var frameCount: Int { clips.reduce(0) { $0 + $1.timeline(for: spec).count } }
    private var tooLong: Bool { frameCount > spec.maxFrames }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                StudioSectionTitle(title: "合并动画", icon: "rectangle.stack.badge.plus")
                Spacer()
                TextField("新素材名称", text: $title).textFieldStyle(.roundedBorder).frame(width: 232)
            }
            Text("按右侧顺序合并取景、调色和变速后的画面。单帧停留 1 秒，原素材保持不变。")
                .font(.callout).foregroundStyle(theme.muted)
            HStack(alignment: .top, spacing: 16) {
                column("素材库") {
                    ForEach(studio.displayAssets) { asset in
                        Button { clips.append(asset) } label: {
                            HStack {
                                clipLabel(asset)
                                Image(systemName: "plus.circle").foregroundStyle(theme.accentText)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(studio.recipeSaveTasks[asset.id] != nil || clips.count >= spec.maxFrames)
                        .accessibilityLabel("添加 \(asset.name)")
                    }
                }
                column("播放顺序 · \(clips.count) 段") {
                    if clips.isEmpty {
                        Text("点左侧素材添加，可重复添加同一段。")
                            .font(.callout).foregroundStyle(theme.muted).padding(.vertical, 20)
                    }
                    ForEach(clips.indices, id: \.self) { i in
                        HStack(spacing: 9) {
                            Text("\(i + 1)").monospacedDigit().foregroundStyle(theme.muted)
                            clipLabel(clips[i])
                            Button { clips.swapAt(i, i - 1) } label: { Image(systemName: "chevron.up") }
                                .disabled(i == 0).help("上移").accessibilityLabel("上移")
                            Button { clips.swapAt(i, i + 1) } label: { Image(systemName: "chevron.down") }
                                .disabled(i + 1 == clips.count).help("下移").accessibilityLabel("下移")
                            Button { clips.remove(at: i) } label: { Image(systemName: "xmark.circle") }
                                .help("移除").accessibilityLabel("移除")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }.frame(height: 306)
            HStack {
                if let failure {
                    Text(failure).foregroundStyle(theme.emphasisText).lineLimit(2)
                } else {
                    Text("\(frameCount) / \(spec.maxFrames) 帧").monospacedDigit().bold()
                    Text(tooLong ? "超出 \(frameCount - spec.maxFrames) 帧，请移除片段或先裁剪原片" :
                         clips.count < 2 ? "至少选择两段" : "保存到素材库，需手动同步")
                }
                Spacer()
                ThemedSecondaryButton("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                ThemedPrimaryButton(saving ? "合并中…" : "保存新素材", action: merge)
                    .disabled(tooLong || clips.count < 2 || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.callout).foregroundStyle(tooLong ? Color.orange : theme.muted)
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(22).frame(width: 716)
        .foregroundStyle(theme.text).background(theme.surface)
    }

    private func column<Content: View>(_ heading: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(.headline)
            ScrollView {
                LazyVStack(spacing: 10, content: content)
            }
        }
        .frame(maxWidth: .infinity).padding(12).inspectorCard(theme)
    }

    private func clipLabel(_ asset: OledAssetSummary) -> some View {
        HStack {
            OledPoster(cache: studio.posters, asset: asset, spec: spec).frame(width: 54, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(asset.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Text("\(asset.timeline(for: spec).count) 帧").font(.caption).foregroundStyle(theme.muted)
            }
            Spacer(minLength: 2)
        }
    }

    private func merge() {
        guard !saving else { return }
        saving = true
        let selection = studio.selection
        Task {
            defer { saving = false }
            do {
                let asset = try await studio.library.merge(clips, name: title, spec: spec)
                studio.assets.insert(asset, at: 0)
                guard selection == studio.selection else { return }
                studio.previewOledAsset(asset.id)
                studio.message = "已保存「\(asset.name)」· \(asset.frameCount) 帧"
                dismiss()
            } catch {
                failure = "合并失败 · \(error.localizedDescription)"
            }
        }
    }
}
