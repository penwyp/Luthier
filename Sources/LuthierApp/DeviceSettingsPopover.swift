import KeyboardKit
import SwiftUI

struct DeviceSettingsPopover: View {
    let studio: StudioModel
    @State private var diagnostics = false
    @State private var showEvents = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                StudioSectionTitle(title: "设备设置", icon: "gearshape")
                if let template = studio.template {
                    Text(template.model).font(.headline)
                    LabeledContent("连接", value: studio.connectionTitle)
                    LabeledContent("布局", value: "\(template.formFactor) · \(template.layout.keys.count) 键")
                    if let firmware = studio.status.firmware { LabeledContent("固件", value: firmware) }
                    if let firmware = studio.status.receiverFirmware { LabeledContent("接收器固件", value: firmware) }
                    if let firmware = studio.status.oledFirmware { LabeledContent("OLED 固件", value: firmware) }
                    if let battery = studio.status.battery {
                        LabeledContent("电量", value: "\(battery.percent)%" + (battery.millivolts.map { " · \($0) mV" } ?? ""))
                    }
                    if studio.capability((any DeviceSettings).self) != nil {
                        Divider()
                        hardwareSettings(template)
                    }
                }
                Divider()
                Toggle("开机自启", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
                HStack {
                    Button("导出本机配置…", systemImage: "square.and.arrow.up") { studio.localFileAction = .exportConfig }
                    Button("导入…", systemImage: "square.and.arrow.down") { studio.localFileAction = .importConfig }
                }
                if let message = studio.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                DisclosureGroup("诊断", isExpanded: $diagnostics) { diagnosticControls.padding(.top, 6) }
            }
            .padding(16)
        }
        .frame(width: 354, height: diagnostics ? 530 : 420)
    }

    @ViewBuilder
    private func hardwareSettings(_ template: KeyboardTemplate) -> some View {
        let options = template.capabilities.pollingRates?.filter { option in
            studio.device.map { option.supports($0.identity.link) } ?? false
        } ?? []
        if !options.isEmpty {
            let current = studio.status.pollingCode
            Picker("回报率", selection: Binding(get: { current }, set: { code in
                if let code { studio.changeDeviceSettings { try await $0.setPollingRate(code) } }
            })) {
                if !options.contains(where: { $0.code == current }) {
                    Text(current.map { "当前代码 \($0)" } ?? "未读取").tag(current)
                }
                ForEach(options, id: \.code) { option in
                    Text("\(option.hz) Hz" + (option.requiresAccessory == true ? "（需加速配件）" : "")).tag(Optional(option.code))
                }
            }
        } else if let code = studio.status.pollingCode {
            LabeledContent("回报率代码", value: "\(code)")
        }
        if template.capabilities.deviceSettings == true,
           let choices = studio.capability((any DeviceSettings).self)?.settingOptions {
            let battery = studio.status.battery
            Picker("闲置休眠", selection: Binding(get: { battery?.idle }, set: { code in
                if let code { studio.changeDeviceSettings { try await $0.setIdleSleep(code) } }
            })) {
                if battery?.idle == nil { Text("未读取").tag(nil as UInt8?) }
                ForEach(choices.idle, id: \.code) { Text($0.title).tag(Optional($0.code)) }
            }
            Picker("省电", selection: Binding(get: { battery?.powerSavingCode }, set: { code in
                if let code { studio.changeDeviceSettings { try await $0.setPowerSaving(code) } }
            })) {
                if battery?.powerSavingCode == nil { Text("未读取").tag(nil as UInt8?) }
                ForEach(choices.power, id: \.code) { Text($0.title).tag(Optional($0.code)) }
            }
            Picker("低电量提醒", selection: Binding(get: { battery?.lowBatteryThreshold }, set: { value in
                if let value { studio.changeDeviceSettings { try await $0.setLowBatteryThreshold(value) } }
            })) {
                if battery?.lowBatteryThreshold == nil { Text("未读取").tag(nil as UInt8?) }
                if let value = battery?.lowBatteryThreshold, !choices.thresholds.contains(value) {
                    Text("\(value)%").tag(Optional(value))
                }
                ForEach(choices.thresholds, id: \.self) { value in
                    Text(value == 0 ? "关闭" : "\(value)%").tag(Optional(value))
                }
            }
        }
    }

    private var diagnosticControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("验证安全策略") { studio.verifyPolicy() }
            Button("恢复键盘灯效") { studio.recoverLighting() }
            Button("打开模板文件夹") { studio.openTemplates() }
            Button("重新发现设备") { studio.reload() }
            if let error = studio.statusError { Text(error).font(.caption).foregroundStyle(.secondary) }
            DisclosureGroup("事件日志", isExpanded: $showEvents) {
                if studio.events.isEmpty { Text("暂无事件").foregroundStyle(.secondary) }
                ForEach(studio.events) { event in
                    HStack {
                        Text(event.time, style: .time).monospacedDigit()
                        Text(event.message)
                    }
                    .font(.caption)
                }
            }
            ForEach(Array(studio.discoveryNotes.enumerated()), id: \.offset) { note in
                Text(note.element).font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.link)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
