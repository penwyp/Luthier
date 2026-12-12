import KeyboardKit
import SwiftUI

struct DeviceSettingsPopover: View {
    @Environment(\.studioTheme) private var theme
    let studio: StudioModel
    @State private var diagnostics = false
    @State private var showEvents = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                StudioSectionTitle(title: "设备设置", icon: "gearshape")
                if let template = studio.template {
                    InspectorFormGrid {
                        FormRow("键盘") { Text(template.model).fontWeight(.semibold) }
                        FormRow("连接") { Text(studio.connectionTitle) }
                        FormRow("布局") { Text("\(template.formFactor) · \(template.layout.keys.count) 键") }
                        if let firmware = studio.status.firmware { FormRow("固件") { Text(firmware) } }
                        if let firmware = studio.status.receiverFirmware { FormRow("接收器固件") { Text(firmware) } }
                        if let firmware = studio.status.oledFirmware { FormRow("OLED 固件") { Text(firmware) } }
                        if let battery = studio.status.battery {
                            FormRow("电量") { Text("\(battery.percent)%" + (battery.millivolts.map { " · \($0) mV" } ?? "")) }
                        }
                    }
                    if studio.capability((any DeviceSettings).self) != nil {
                        Divider()
                        InspectorFormGrid { hardwareSettings(template) }
                    }
                }
                Divider()
                Toggle("开机自启", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
                    .toggleStyle(.switch).controlSize(.small)
                HStack {
                    ThemedSecondaryButton("导出本机配置…", icon: "square.and.arrow.up", fullWidth: true) {
                        studio.localFileAction = .exportConfig
                    }
                    ThemedSecondaryButton("导入…", icon: "square.and.arrow.down", fullWidth: true) {
                        studio.localFileAction = .importConfig
                    }
                }
                ThemedCollapsibleSection("诊断", icon: "stethoscope", isExpanded: $diagnostics) {
                    diagnosticControls
                }
            }
            .padding(16)
            .foregroundStyle(theme.text)
        }
        .frame(width: 354)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.surface)
    }

    @ViewBuilder
    private func hardwareSettings(_ template: KeyboardTemplate) -> some View {
        let options = template.capabilities.pollingRates?.filter { option in
            studio.device.map { option.supports($0.identity.link) } ?? false
        } ?? []
        if !options.isEmpty {
            let choices = options.map { option in
                (option.code, "\(option.hz) Hz" + (option.requiresAccessory == true ? "（需加速配件）" : ""))
            }
            setting("回报率", current: studio.status.pollingCode, choices: choices) {
                try await $0.setPollingRate($1)
            }
        }
        if template.capabilities.deviceSettings == true,
           let choices = studio.capability((any DeviceSettings).self)?.settingOptions {
            let battery = studio.status.battery
            setting("闲置休眠", current: battery?.idle, choices: choices.idle) {
                try await $0.setIdleSleep($1)
            }
            setting("省电", current: battery?.powerSavingCode, choices: choices.power) {
                try await $0.setPowerSaving($1)
            }
            let thresholds = choices.thresholds.map { ($0, $0 == 0 ? "关闭" : "\($0)%") }
            setting("低电量提醒", current: battery?.lowBatteryThreshold, choices: thresholds, unknown: { "\($0)%" }) {
                try await $0.setLowBatteryThreshold($1)
            }
        }
    }

    private func setting(_ label: String, current: UInt8?, choices: [(code: UInt8, title: String)],
                         unknown: @escaping (UInt8) -> String = { _ in "未识别" },
                         write: @escaping @Sendable (any DeviceSettings, UInt8) async throws -> Void) -> some View {
        let values = choices.map { Optional($0.code) }
        let options = values.contains(current) ? values : [current] + values
        let selection = Binding(get: { current }, set: { code in
            guard let code, values.contains(code) else { return }
            studio.changeDeviceSettings { try await write($0, code) }
        })
        return FormRow(label) {
            ThemedSelectMenu(label, options: options, selection: selection) { code in
                guard let code else { return "未读取" }
                return choices.first { $0.code == code }?.title ?? unknown(code)
            }
        }
    }

    private var diagnosticControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ThemedSecondaryButton("验证安全策略", icon: "checkmark.shield", fullWidth: true) { studio.verifyPolicy() }
                ThemedSecondaryButton("恢复键盘灯效", icon: "lightbulb", fullWidth: true) { studio.recoverLighting() }
            }
            HStack {
                ThemedSecondaryButton("打开模板文件夹", icon: "folder", fullWidth: true) { studio.openTemplates() }
                ThemedSecondaryButton("重新发现设备", icon: "arrow.clockwise", fullWidth: true) { studio.reload() }
            }
            ThemedSecondaryButton("打开诊断日志", icon: "doc.text.magnifyingglass") {
                let url = StudioLogger.shared.fileURL
                StudioLogger.shared.flush()
                if !NSWorkspace.shared.open(url) {
                    NSWorkspace.shared.open(url.deletingLastPathComponent())
                }
            }
            Text((StudioLogger.shared.fileURL.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption.monospaced()).foregroundStyle(theme.muted).textSelection(.enabled)
            if let error = studio.statusError { Text(error).font(.caption).foregroundStyle(theme.muted) }
            ThemedCollapsibleSection("事件日志", icon: "list.bullet", status: "\(studio.events.count)", isExpanded: $showEvents) {
                if studio.events.isEmpty { Text("暂无事件").foregroundStyle(theme.muted) }
                ForEach(studio.events) { event in
                    HStack {
                        Text(event.time, style: .time).monospacedDigit()
                        Text(event.message)
                    }
                    .font(.caption)
                }
            }
            ForEach(Array(studio.discoveryNotes.enumerated()), id: \.offset) { note in
                Text(note.element).font(.caption).foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
