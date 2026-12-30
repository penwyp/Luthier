import KeyboardKit
import SwiftUI

struct DeviceSettingsPopover: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let studio: StudioModel
    @State private var diagnostics = false
    @State private var showEvents = false
    @State private var endpoints = ""
    @State private var copyStatus: String?
    @AppStorage("luthier.menuBattery") private var menuBattery = true
    @AppStorage("luthier.startInBackground") private var startInBackground = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                StudioSectionTitle(title: "设备设置", icon: "gearshape")
                Button {
                    dismiss()
                    studio.showingIconPicker = true
                } label: {
                    HStack(spacing: 8) {
                        AppIconThumbnail(icon: studio.appIcon, size: 40)
                        Text("应用图标").fontWeight(.medium)
                        Spacer()
                        Text(studio.appIcon.title).foregroundStyle(theme.muted)
                        Image(systemName: "chevron.right").foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .inspectorCard(theme)
                }
                .buttonStyle(.plain)
                permissionCard
                updateCard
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
                    if !studio.settingDescriptors.isEmpty, let link = studio.device?.identity.link {
                        hardwareSettings(link)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    @Bindable var studio = studio
                    Picker("Dock 图标", selection: $studio.dockVisibility) {
                        ForEach(DockVisibility.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Toggle("菜单栏显示电量", isOn: $menuBattery)
                    Toggle("开机自启", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
                    Toggle("启动时不打开主窗口", isOn: $startInBackground)
                    Text("关闭窗口后继续运行。从右上角菜单栏可重新打开或退出。")
                        .font(.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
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
        .frame(width: 376)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.surface)
    }

    private var permissionCard: some View {
        let wizard = studio.onboarding
        return VStack(alignment: .leading, spacing: 8) {
            StudioSectionTitle(title: "系统权限", icon: "checkmark.shield")
            HStack {
                permissionBadge("辅助功能", wizard.accessibilityGranted)
                permissionBadge("输入监控", wizard.inputReady)
                Spacer(minLength: 0)
                StudioChip(title: "打开授权向导", selected: true, compact: true) {
                    dismiss()
                    wizard.presentWizard()
                }
            }
        }.padding(10).inspectorCard(theme).onAppear { wizard.refreshPermissions() }
    }

    private func permissionBadge(_ name: String, _ ready: Bool) -> some View {
        Label(name, systemImage: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .font(.caption).foregroundStyle(ready ? Color.green : .orange)
    }

    private var updateCard: some View {
        @Bindable var updater = studio.updater
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                StudioSectionTitle(title: "版本与更新", icon: "arrow.down.circle")
                Text(updater.buildInfo.displayVersion).font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                StudioChip(title: "检查更新", compact: true) {
                    Task { await updater.checkForUpdates(manual: true) }
                }.disabled(updater.isBusy)
            }
            HStack {
                Text(updater.statusText).font(.caption).lineLimit(2).foregroundStyle(theme.muted)
                if updater.availableUpdate != nil {
                    Spacer(minLength: 0)
                    StudioChip(title: "查看新版本", selected: true, compact: true) {
                        dismiss()
                        studio.showingUpdateSheet = true
                    }
                }
            }
            HStack {
                Toggle("自动检查更新", isOn: $updater.autoCheckEnabled)
                Spacer()
                Toggle("接收测试版", isOn: $updater.includePrereleases).disabled(updater.isBusy)
            }.toggleStyle(.switch).controlSize(.small)
        }.padding(10).inspectorCard(theme)
    }

    @ViewBuilder
    private func hardwareSettings(_ link: DeviceLink) -> some View {
        let state = studio.settings
        DescriptorForm(descriptors: studio.settingDescriptors, link: link, confirmed: state.confirmed,
                       drafts: state.drafts, failures: state.failures, edit: studio.editSetting)
            .disabled(!studio.canWriteHardware)
        if let error = state.readError {
            HStack {
                Text(error).font(.caption).foregroundStyle(theme.emphasisText)
                Spacer()
                StudioChip(title: "重新读取", icon: "arrow.clockwise") {
                    studio.perform(allowed: StudioModel.switchable) {
                        try await studio.stopLiveModesForBoardWrite()
                        await studio.refreshStatus()
                    }
                }.disabled(!studio.canWriteHardware)
            }
        } else if let notice = state.notice {
            Text(notice).font(.caption).foregroundStyle(theme.accentText)
        }
        if !state.drafts.isEmpty {
            HStack {
                ThemedSecondaryButton("放弃草稿", action: studio.discardSettingDrafts)
                ThemedPrimaryButton(state.failures.isEmpty ? "应用更改" : "重试未完成的更改", fullWidth: true,
                                    action: studio.applySettings)
            }
            .disabled(!studio.canWriteHardware)
        }
    }

    private var diagnosticControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorFormGrid {
                FormRow("记忆方式") { Text(studio.storageDescription) }
                FormRow("HID 报告") { Text(endpoints) }
            }
            .task(id: studio.selection) {
                copyStatus = nil
                if studio.demo { endpoints = studio.demoEndpointSummary }
                else if studio.device == nil { endpoints = "未连接" }
                else { endpoints = await studio.probeEndpoints(copy: false) }
            }
            ThemedSecondaryButton("复制诊断摘要", icon: "doc.on.doc", fullWidth: true) {
                Task { copyStatus = await studio.probeEndpoints(copy: true) }
            }
            Text(copyStatus ?? (studio.demo || studio.device == nil
                 ? "kbctl probe 格式 · 所有 HID 端点，序列号已脱敏"
                 : "kbctl probe 格式 · 当前键盘，序列号已脱敏"))
                .font(.caption).foregroundStyle(theme.muted)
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
