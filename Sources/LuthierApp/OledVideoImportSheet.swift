import KeyboardKit
import OledStudio
import SwiftUI

struct OledVideoImportBatch: Identifiable {
    struct Video {
        let url: URL
        let metadata: OledVideoMetadata
    }

    let id = UUID()
    let videos: [Video]
    let spec: DisplaySpec
    let slot: String?
    var calibrations: [String: DisplaySlotCalibration] = [:]
    var otherFiles = 0
}

extension OledImportFPSChoice {
    static let presets = [6, 8, 10, 12, 15, 20, 25, 30, 45, 60]

    fileprivate var title: String {
        switch self {
        case .auto: "自动推荐"
        case .maximum: "最高（槽位上限）"
        case .fixed(let fps): "\(fps) FPS"
        }
    }
}

struct OledVideoImportSheet: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var choice = OledImportFPSChoice.auto
    @State private var referenceSlot: String?
    let batch: OledVideoImportBatch
    let confirm: (OledImportFPSChoice, DisplaySlotCalibration?) -> Void

    init(batch: OledVideoImportBatch, confirm: @escaping (OledImportFPSChoice, DisplaySlotCalibration?) -> Void) {
        self.batch = batch
        self.confirm = confirm
        _referenceSlot = State(initialValue: batch.slot ??
                               (batch.spec.slots.count == 1 ? batch.spec.slots.first?.id : nil))
    }

    var body: some View {
        let singleFile = batch.videos.count == 1 && batch.otherFiles == 0
        let calibration = referenceSlot.flatMap { batch.calibrations[$0] }
        let plans = batch.videos.map {
            OledMediaDecoder.planVideoImport(metadata: $0.metadata, spec: batch.spec, choice: choice, calibration: calibration)
        }
        let options: [OledImportFPSChoice] = [.auto, .maximum] + OledImportFPSChoice.presets.map(OledImportFPSChoice.fixed)
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                StudioSectionTitle(title: plans.count > 1 ? "批量导入 · \(plans.count) 个视频" : "导入视频", icon: "film")
                Spacer()
                Text("\(batch.spec.width) × \(batch.spec.height) · 每槽 \(batch.spec.maxFrames) 帧")
                    .foregroundStyle(theme.muted)
            }
            HStack {
                Text("导入帧率")
                ThemedSelectMenu("导入帧率", options: options, selection: $choice) { $0.title }
                    .frame(width: 158)
                Spacer()
                if batch.spec.slots.count >= 2 {
                    Text("参考槽位")
                    ThemedSelectMenu("参考槽位", options: [nil] + batch.spec.slots.map { Optional($0.id) },
                                     selection: $referenceSlot) { id in
                        id.map { "槽位 \($0)" } ?? "不指定"
                    }.frame(width: 104)
                }
            }
            if batch.otherFiles > 0 {
                Text("确认帧率后将一并导入另外 \(batch.otherFiles) 个文件。").foregroundStyle(theme.muted)
            }
            if let referenceSlot, let calibration {
                Text("槽位 \(referenceSlot) 实测约 \(calibration.fpsLabel) FPS（约 \(calibration.observedFramePeriodMs) ms/帧）")
                    .foregroundStyle(calibration.effectiveMaxFPS < 8 ? theme.emphasisText : theme.muted)
            }
            if plans.count == 1 {
                details(batch.videos[0], plan: plans[0])
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(plans.indices, id: \.self) { index in
                            details(batch.videos[index], plan: plans[index])
                        }
                    }
                }
                .frame(height: 292)
            }
            if plans.contains(where: \.exceedsOfficialSpec) {
                Label("超过标称 \(batch.spec.officialMaxFPS) FPS，键盘实际播放速度可能有差异。", systemImage: "info.circle")
                    .foregroundStyle(theme.emphasisText)
            }
            HStack {
                ThemedSecondaryButton("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let slot = batch.slot {
                    Text(singleFile ? "放入槽位 \(slot)" : "首个文件放入槽位 \(slot)").foregroundStyle(theme.muted)
                }
                ThemedPrimaryButton(singleFile ? "导入" : "全部导入", icon: "square.and.arrow.down") {
                    confirm(choice, calibration)
                }.keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 12)).monospacedDigit().foregroundStyle(theme.text)
        .padding(20).frame(width: 492).background(theme.surface)
    }

    private func details(_ video: OledVideoImportBatch.Video, plan: OledVideoImportPlan) -> some View {
        let metadata = video.metadata
        let source = plan.sourceFPS > 0 ? String(format: "%g FPS", plan.sourceFPS) : "帧率未知"
        let output = String(format: "%.2fs", plan.outputDurationSeconds)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(video.url.lastPathComponent).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(String(format: "%d × %d · %.2fs · %@", metadata.width, metadata.height, metadata.durationSeconds, source))
                    .foregroundStyle(theme.muted).fixedSize()
            }
            Text("容量上限 \(plan.capacityMaxFPS) FPS · 协议上限 \(plan.wireMaxFPS) FPS（标称 \(plan.officialMaxFPS) FPS）")
            Text("推荐 \(plan.recommendedFPS) FPS · \(plan.recommendationReason)")
                .foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            theme.line.frame(height: 1)
            Text("输出 \(plan.chosenFPS) FPS · \(plan.frameCount) 帧 · \(plan.delayMs) ms/帧 · \(output)")
                .fontWeight(.semibold).foregroundStyle(theme.accentText)
            if let device = plan.estimatedDeviceSeconds, let fps = plan.calibratedEffectiveFPS {
                let warn = abs(device - plan.outputDurationSeconds) > plan.outputDurationSeconds * 0.15 || fps < 8
                Label(String(format: "预计真机耗时 %.2fs", device), systemImage: warn ? "exclamationmark.triangle" : "timer")
                    .foregroundStyle(warn ? theme.emphasisText : theme.text)
            }
            Text("预计上传　有线 \(estimate(plan.estimatedWiredSeconds)) · 无线 \(estimate(plan.estimatedWirelessSeconds))")
                .foregroundStyle(theme.muted)
        }
        .padding(10).inspectorCard(theme)
    }

    private func estimate(_ seconds: Double) -> String {
        let rounded = Int(seconds.rounded(.up))
        if rounded < 60 { return "\(rounded) 秒" }
        if rounded.isMultiple(of: 60) { return "\(rounded / 60) 分" }
        return "\(rounded / 60) 分 \(rounded % 60) 秒"
    }
}
