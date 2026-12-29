import KeyboardKit
import OledStudio
import SwiftUI

struct OledPlaybackSection: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let spec: DisplaySpec

    var body: some View {
        let plan = studio.playbackPlan(for: spec)
        InspectorSection("屏幕播放", icon: "play.rectangle") {
            HStack {
                Text("自动播放").font(.callout.weight(.medium))
                Spacer()
                OledPlaylistButton(studio: studio, spec: spec)
            }
            if plan.assets.isEmpty {
                Text("列表为空，打开播放列表或点素材卡片上的「加入」。")
                    .font(.caption).foregroundStyle(theme.muted)
            } else {
                PlaybackControls(studio: studio, plan: plan)
                    .disabled(studio.playlistLockedForRotation(studio.selectedPlaylistSlot))
            }
        }
    }
}

struct OledPlaylistButton: View {
    let studio: StudioModel
    let spec: DisplaySpec
    var compact = false
    @State private var editing = false

    var body: some View {
        let count = studio.oledPlaylist.assetIDs.count
        Button(compact ? "\(count)" : "播放列表 · \(count)", systemImage: "list.bullet") { editing = true }
        .oledToolButton()
        .help("编辑和预览播放列表")
        .accessibilityLabel("播放列表 · \(count) 项")
        .sheet(isPresented: $editing) { OledPlaylistSheet(studio: studio, spec: spec) }
        .onChange(of: studio.selection) { editing = false }
    }
}

private struct PlaybackControls: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let plan: OledPlaybackPlan
    var onPlay: () -> Void = {}

    var body: some View {
        @Bindable var studio = studio
        let slot = studio.oledPlaylist.slot
        let written = studio.syncedPlaybackPlan(for: plan.spec, slot: slot)
        let synced = studio.hasUploadReceipt(for: written, in: slot)
        let random = studio.oledPlaylist.random && plan.assets.count > 1
        let title = random ? (synced ? "重新随机同步并显示" : "随机整列同步并显示") : (synced ? "播放已同步队列" : "整列同步并显示")
        let receipt = written.receipt
        let job = studio.syncJob?.items.first { $0.slotID == slot && $0.assetID == receipt?.assetID }
        let saving = plan.assets.contains { studio.unsavedPixels[$0.id] != nil || studio.recipeSaveTasks[$0.id] != nil }
        VStack(alignment: .leading, spacing: 8) {
            if plan.assets.count > 1 {
                if plan.timelines.contains(where: { $0.count == 1 }) {
                    HStack {
                        Text("图片停留")
                        Spacer()
                        Text("\(studio.oledPlaylist.stillSeconds) 秒").monospacedDigit()
                        Stepper("图片停留秒数", value: $studio.oledPlaylist.stillSeconds, in: 1...60)
                            .labelsHidden().controlSize(.small)
                    }
                }
                HStack(spacing: 4) {
                    Text(random ? "真随机重排写入" : "按序循环 · 每段一轮").foregroundStyle(theme.muted)
                    Spacer(minLength: 0)
                    OledToolSegments(options: [false, true], selection: $studio.oledPlaylist.random) {
                        $0 ? "随机" : "顺序"
                    }.frame(width: 96)
                }
            } else {
                Text(plan.frameCount == 1 ? "单图持续显示" : "单段动画循环播放").foregroundStyle(theme.muted)
            }
            HStack {
                if plan.spec.slots.count > 1 {
                    ThemedSelectMenu("播放队列", options: plan.spec.slots.map(\.id),
                                     selection: Binding(get: { studio.oledPlaylist.slot }, set: { studio.selectPlaylist($0) }),
                                     compact: true) { studio.playbackRoleTitle($0) }
                } else {
                    Text(studio.playbackRoleTitle(slot))
                }
                Spacer()
                Text("\(plan.frameCount) / \(plan.spec.maxFrames) 帧").monospacedDigit().bold()
                    .foregroundStyle(plan.excess > 0 ? .orange : theme.text)
            }
            ProgressView(value: min(1, Double(plan.frameCount) / Double(max(1, plan.spec.maxFrames))))
                .tint(plan.excess > 0 ? .orange : theme.accent)
            if plan.excess > 0 {
                Text("超出 \(plan.excess) 帧，请缩短动画或移除素材").foregroundStyle(.orange)
            } else if saving {
                Text("请先完成素材保存").foregroundStyle(theme.muted)
            } else if studio.isUploading, job != nil {
                Text("正在同步\(studio.playbackRoleTitle(slot))…").foregroundStyle(theme.accentText)
            } else if synced {
                Text((studio.demo ? "演示已同步" : "已同步") + (random ? " · 再次同步将重新抽取顺序" : " · 可直接显示，无需上传"))
                    .foregroundStyle(theme.accentText)
            } else {
                let state = studio.interruptedSlots.contains(slot) ? "中断需重传" : status(job?.state)
                Text("\(state) · 仅替换\(studio.playbackRoleTitle(slot))的内容").foregroundStyle(theme.muted)
            }
            if studio.isRotating || studio.isInteractionActive || (studio.dualSlotEnabled && plan.spec.slots.count > 1) {
                Text("整列同步并显示会退出按键触发或交替显示").foregroundStyle(theme.muted)
            }
            Button(title, systemImage: "play.fill") {
                studio.syncOledPlaylist()
                onPlay()
            }
            .oledToolButton(.primary, fullWidth: true)
            .disabled(receipt == nil || !studio.canWriteHardware || saving || studio.displayPreferenceKey == nil)
        }
        .font(.system(size: 12))
        .disabled(studio.isUploading)
    }

    private func status(_ state: OledSlotSyncItem.State?) -> String {
        switch state {
        case .failed: "同步失败"
        case .cancelled: "已取消"
        default: "待同步"
        }
    }
}

struct OledPlaylistSheet: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    let spec: DisplaySpec
    @State private var current = 0
    @State private var revision = UUID()
    @State private var image: CGImage?
    @State private var playing = true

    var body: some View {
        let plan = studio.playbackPlan(for: spec)
        let locked = studio.playlistLockedForRotation(studio.selectedPlaylistSlot)
        VStack(spacing: 14) {
            HStack {
                StudioSectionTitle(title: "播放列表", icon: "list.bullet")
                Text(locked ? "这条队列正在轮换，停止定时后可修改。" : "队列编辑和预览不写入键盘")
                    .font(.callout).foregroundStyle(theme.muted)
                Spacer()
                Button("完成") { dismiss() }.oledToolButton().keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    preview(plan)
                    StudioSectionTitle(title: "素材库", icon: "photo.on.rectangle")
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(studio.displayAssets) { asset in
                                Button { studio.oledPlaylist.assetIDs.append(asset.id) } label: {
                                    HStack {
                                        clip(asset, frames: asset.timeline(for: spec).count)
                                        Label("加入", systemImage: "plus").foregroundStyle(theme.accentText)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(locked)
                            }
                        }
                    }
                }
                .frame(width: 292)
                VStack(alignment: .leading, spacing: 10) {
                    Text("播放顺序 · \(plan.assets.count) 项").font(.headline)
                    if plan.assets.isEmpty {
                        ContentUnavailableView("播放列表为空", systemImage: "photo.on.rectangle",
                                               description: Text("点左侧素材加入列表"))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 5) {
                                ForEach(plan.assets.indices, id: \.self) { index in
                                    row(plan, at: index, locked: locked)
                                }
                            }
                        }
                        theme.line.frame(height: 1)
                        PlaybackControls(studio: studio, plan: plan) { dismiss() }.disabled(locked)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .inspectorCard(theme)
            }
        }
        .disabled(studio.isUploading)
        .padding(20).frame(width: 708, height: 524)
        .font(.callout).foregroundStyle(theme.text).background(theme.surface)
        .onChange(of: plan) {
            current = 0
            image = nil
            revision = UUID()
        }
        .onChange(of: studio.selection) { dismiss() }
    }

    @ViewBuilder private func preview(_ plan: OledPlaybackPlan) -> some View {
        let index = plan.assets.indices.contains(current) ? current : 0
        ZStack {
            Color.black
            if !plan.assets.isEmpty {
                PlaylistFrame(renderer: studio.renderer, asset: plan.assets[index], spec: spec,
                              steps: plan.timelines[index],
                              playing: playing && studio.shouldAnimateUI && plan.frameCount > 1,
                              loop: plan.assets.count == 1, image: $image) {
                    var rng = SystemRandomNumberGenerator()
                    current = OledPlaylist.nextPreviewIndex(current: index, count: plan.assets.count,
                                                            random: studio.oledPlaylist.random, using: &rng)
                    revision = UUID()
                }.id(index).id(revision)
            } else {
                Text("等待素材").foregroundStyle(.white.opacity(0.65))
            }
        }
        .frame(height: 158).clipShape(.rect(cornerRadius: 10))
        HStack {
            Text(plan.assets.isEmpty ? "本机预览" : plan.assets[index].name).lineLimit(1)
            Spacer()
            if plan.assets.count > 1 {
                Text("\(index + 1) / \(plan.assets.count)").monospacedDigit().foregroundStyle(theme.muted)
            }
            if plan.frameCount > 1 {
                StudioChip(title: playing ? "暂停预览" : "继续预览", icon: playing ? "pause.fill" : "play.fill",
                           compact: true) { playing.toggle() }
            }
        }
    }

    private func row(_ plan: OledPlaybackPlan, at index: Int, locked: Bool) -> some View {
        HStack(spacing: 8) {
            Button { current = index } label: {
                HStack {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(theme.muted)
                    clip(plan.assets[index], frames: plan.timelines[index].count)
                }.contentShape(Rectangle())
            }
            Button { studio.oledPlaylist.assetIDs.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }
                .disabled(locked || index == 0).help("上移").accessibilityLabel("上移")
            Button { studio.oledPlaylist.assetIDs.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }
                .disabled(locked || index + 1 == plan.assets.count).help("下移").accessibilityLabel("下移")
            Button { studio.oledPlaylist.assetIDs.remove(at: index) } label: { Image(systemName: "xmark.circle") }
                .disabled(locked).help("移除").accessibilityLabel("移除")
        }
        .buttonStyle(.plain).padding(8).inspectorCard(theme, selected: current == index)
    }

    private func clip(_ asset: OledAssetSummary, frames: Int) -> some View {
        HStack {
            OledPoster(cache: studio.posters, asset: asset, spec: spec).frame(width: 52, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.name).lineLimit(1).truncationMode(.middle)
                Text(frames == 1 ? "静态图片" : "动画 · \(frames) 帧").font(.caption).foregroundStyle(theme.muted)
            }
            Spacer(minLength: 2)
        }
    }
}

private struct PlaylistFrame: View {
    let renderer: OledRenderCoordinator
    let asset: OledAssetSummary
    let spec: DisplaySpec
    let steps: [OledTimelineStep]
    let playing: Bool
    let loop: Bool
    @Binding var image: CGImage?
    let advance: () -> Void
    @State private var index = 0
    @State private var failed = false
    @State private var nextFrame: ContinuousClock.Instant?
    @State private var remaining: Duration?

    var body: some View {
        ZStack {
            if failed { Text("预览失败").foregroundStyle(.white) }
            else if let image { Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit() }
            else { ProgressView().controlSize(.small) }
        }
        .task(id: playing) {
            failed = false
            if !playing, let nextFrame {
                remaining = max(.zero, ContinuousClock.now.duration(to: nextFrame))
                self.nextFrame = nil
                return
            }
            var deadline: ContinuousClock.Instant?
            do {
                while !Task.isCancelled, !steps.isEmpty {
                    if !steps.indices.contains(index) { index = 0 }
                    let step = steps[index]
                    let rendered = try await renderer.frame(asset, index: step.sourceIndex, spec: spec)
                    try Task.checkCancellation()
                    image = rendered.image
                    guard playing else { return }
                    let end = (deadline ?? ContinuousClock.now).advanced(by: remaining ?? .milliseconds(step.delayMs))
                    remaining = nil
                    nextFrame = end
                    deadline = end
                    try await Task.sleep(until: end, clock: .continuous)
                    try Task.checkCancellation()
                    nextFrame = nil
                    index = (index + 1) % steps.count
                    if index == 0 && !loop { advance(); return }
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
