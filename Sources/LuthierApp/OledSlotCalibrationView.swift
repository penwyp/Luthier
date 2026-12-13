import KeyboardKit
import SwiftUI

extension DisplaySlotCalibration {
    var fpsLabel: String {
        ((effectiveMaxFPS * 10).rounded() / 10).formatted(.number.precision(.fractionLength(1)))
    }
}

private extension DisplayTimingModel {
    var title: String {
        switch self {
        case .perFrameFloor: "每帧刷屏下限"
        case .additiveOverhead: "每帧固定叠加"
        case .clockScale: "时钟倍率"
        }
    }
}

struct OledSlotCalibrationView: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    let slot: OledSlotDescriptor
    @State private var frames = ""
    @State private var theoretical = ""
    @State private var measured = ""
    @State private var model = DisplayTimingModel.perFrameFloor
    @State private var saving = false

    private var saved: DisplaySlotCalibration? { studio.slotCalibrations[slot.id] }
    private var snapshot: OledSlotUploadTiming? {
        guard let timing = studio.uploadedTiming(slot.id), timing.frameCount > 1 else { return nil }
        return timing
    }

    private func seconds(_ value: String) -> Double? {
        guard let seconds = Double(value.replacingOccurrences(of: ",", with: ".")),
              seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    private var candidate: DisplaySlotCalibration? {
        guard let elapsed = seconds(measured), (0.1...600).contains(elapsed) else { return nil }
        let count: Int
        let delay: Int
        if let snapshot {
            count = snapshot.frameCount
            delay = snapshot.averageDelayMs
        } else {
            guard let n = Int(frames), (1...600).contains(n), let total = seconds(theoretical),
                  let ms = Int(exactly: (total * 1000 / Double(n)).rounded()) else { return nil }
            count = n
            delay = ms
        }
        return .init(referenceFrames: count, referenceDelayMs: delay, measuredDurationMs: Int((elapsed * 1000).rounded()),
                     timingModel: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("槽位 \(slot.id)").fontWeight(.semibold)
                if slot.opcode != 0 {
                    Text(String(format: "(0x%02X)", slot.opcode)).foregroundStyle(theme.muted)
                }
                Spacer()
                if let snapshot {
                    let duration = (Double(snapshot.totalDelayMs) / 1000).formatted(.number.precision(.fractionLength(1...3)))
                    Text("已同步 \(snapshot.frameCount) 帧 · 理论 \(duration)s").foregroundStyle(theme.muted)
                }
            }
            if let saved {
                Text("实测约 \(saved.observedFramePeriodMs) ms/帧 · 有效 \(saved.fpsLabel) FPS")
                    .foregroundStyle(theme.accentText)
            }
            if snapshot == nil {
                Text("先同步一段动画再实测，或手动填写参考值。").foregroundStyle(theme.muted)
                HStack {
                    Text("参考帧数")
                    field("帧数", $frames, width: 52)
                    Spacer()
                    Text("理论秒数")
                    field("秒数", $theoretical)
                }
            }
            HStack {
                Text("实测一轮耗时")
                Spacer()
                field("0.1–600", $measured)
                Text("秒")
            }
            HStack {
                Text("模型")
                Spacer()
                ThemedSelectMenu("校准模型", options: DisplayTimingModel.allCases, selection: $model, compact: true) { $0.title }
            }
            HStack {
                StudioChip(title: "清除", icon: "trash", compact: true) { save(nil) }.disabled(saved == nil)
                Spacer()
                StudioChip(title: "保存校准", icon: "checkmark", compact: true) {
                    if let candidate { save(candidate) }
                }.disabled(candidate == nil || candidate == saved)
            }
        }
        .font(.system(size: 11)).monospacedDigit()
        .disabled(saving || studio.isUploading || studio.isInteractionActive)
        .onChange(of: snapshot, initial: true) { loadReference() }
        .onChange(of: saved) { loadReference() }
    }

    private func field(_ title: String, _ value: Binding<String>, width: CGFloat = 76) -> some View {
        TextField(title, text: value)
            .textFieldStyle(ThemedTextFieldStyle()).multilineTextAlignment(.trailing).frame(width: width)
    }

    private func loadReference() {
        model = saved?.timingModel ?? .perFrameFloor
        frames = saved.map { String($0.referenceFrames) } ?? ""
        theoretical = saved.map { String(Double($0.referenceDelayMs * $0.referenceFrames) / 1000) } ?? ""
        // A duration measured before a new upload must not silently become its measurement.
        let matches = snapshot == nil || (snapshot?.frameCount == saved?.referenceFrames &&
                                         snapshot?.averageDelayMs == saved?.referenceDelayMs)
        measured = matches ? saved.map { String(Double($0.measuredDurationMs) / 1000) } ?? "" : ""
    }

    private func save(_ value: DisplaySlotCalibration?) {
        saving = true
        Task {
            defer { saving = false }
            do { try await studio.setSlotCalibration(value, for: slot.id) }
            catch { studio.present(error) }
        }
    }
}
