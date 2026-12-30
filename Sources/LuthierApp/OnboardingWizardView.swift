import SwiftUI

struct OnboardingWizardView: View {
    let studio: StudioModel
    private var wizard: OnboardingCoordinator { studio.onboarding }
    @Environment(\.studioTheme) private var theme
    @State private var confirmReset = false
    @State private var troubleshooting = false
    private var working: Bool { wizard.relocating || wizard.resettingPermissions }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                rail.frame(width: 210).background(theme.surface.opacity(0.72))
                    .disabled(wizard.needsRelaunchAfterReset)
                theme.line.frame(width: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if wizard.needsRelaunchAfterReset {
                            Label("重启后重新授权", systemImage: "arrow.clockwise.circle").font(.title2.bold())
                            Label(wizard.statusNote ?? "请重启 Luthier。", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme.isDark ? Color.orange : .brown)
                                .padding(14).background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
                        } else {
                            switch wizard.currentStep {
                            case .installLocation: location
                            case .accessibility: accessibility
                            case .inputMonitoring: monitoring
                            case .ready: ready
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(26)
                }
            }
            theme.line.frame(height: 1)
            HStack(spacing: 12) {
                if wizard.currentStep != .ready {
                    Button("稍后设置（仅使用基础功能）", action: wizard.skipForCurrentVersion)
                        .buttonStyle(.plain).foregroundStyle(theme.muted).font(.callout)
                }
                Spacer(minLength: 0)
                if wizard.needsRelaunchAfterReset {
                    ThemedPrimaryButton("重启 Luthier 以重新授权") {
                        wizard.relaunchToApplyPermissions(relaunch: studio.relaunchApp)
                    }
                } else { navigation }
            }
            .padding(.horizontal, 20).frame(height: 68).background(theme.surface.opacity(0.75))
        }
        .disabled(working)
        .frame(width: 680, height: 510)
        .foregroundStyle(theme.text).background { theme.background }.tint(theme.accent)
        .interactiveDismissDisabled()
        .animation(.spring(duration: 0.35), value: wizard.currentStep)
        .task { await wizard.pollWhilePresented() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            wizard.refreshPermissions()
            Task { await wizard.probeLivePermissionsIfNeeded() }
        }
        .alert("重置 Luthier 的两项授权？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重置旧授权记录", role: .destructive) { Task { await wizard.resetPermissionsAndGuide() } }
        } message: { Text("仅移除 Luthier 的辅助功能和输入监控记录。重置后需要重新开启两个开关。") }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 9) {
            AppIconThumbnail(icon: studio.appIcon, size: 54)
            Text("Luthier 初始化向导").font(.headline)
            Text("完成授权以解锁完整体验").font(.caption).foregroundStyle(theme.muted).padding(.bottom, 18)
            ForEach(Array(wizard.activeSteps.enumerated()), id: \.element) { index, step in
                let active = wizard.currentStep == step
                let done = wizard.isComplete(step) || (step == .inputMonitoring && wizard.inputMonitoringGrantedPendingRestart)
                Button { wizard.currentStep = step } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            if done {
                                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                                    .transition(.scale.combined(with: .opacity))
                            } else {
                                Circle().strokeBorder(active ? theme.accent : theme.line, lineWidth: 1.5)
                                Text("\(index + 1)").font(.caption.bold())
                            }
                        }
                        .frame(width: 24, height: 24).animation(.spring(duration: 0.45, bounce: 0.4), value: done)
                        Text(step.title).fontWeight(active ? .semibold : .regular)
                        Spacer()
                    }
                    .foregroundStyle(active ? theme.accentText : theme.muted).padding(10)
                    .background(active ? theme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(step.rawValue > wizard.firstIncomplete.rawValue)
            }
            Spacer(minLength: 0)
        }.padding(20)
    }

    private func heading(_ icon: String, _ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .medium))
                .foregroundStyle(wizard.currentStep == .ready ? Color.green : theme.accentText)
            Text(title).font(.title2.bold())
            Text(description).foregroundStyle(theme.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func permissionCard(_ title: String, granted: Bool, subtitle: String? = nil) -> some View {
        let color = granted ? Color.green : theme.accentText
        return HStack {
            if granted {
                Image(systemName: "checkmark.circle.fill").transition(.scale)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(title)已授权 ✓")
                    if let subtitle { Text(subtitle).font(.callout).fixedSize(horizontal: false, vertical: true) }
                }
            } else {
                Image(systemName: "circle.fill").symbolEffect(.pulse, options: .repeating)
                Text("等待系统授权…")
            }
            Spacer()
        }
        .font(.headline).foregroundStyle(color).padding(14)
        .background(color.opacity(0.1), in: .rect(cornerRadius: 12))
        .animation(.spring(duration: 0.45, bounce: 0.35), value: granted)
    }

    @ViewBuilder private var location: some View {
        heading("folder.badge.plus", "将 Luthier 安装到「应用程序」",
                "直接从磁盘映像或下载目录启动，可能导致更新无法写入，或让 macOS 在下次打开时忘记授权。固定安装位置后再授权更可靠。")
        Label(wizard.bundleURL.path, systemImage: "folder").font(.callout).textSelection(.enabled)
        if let error = wizard.relocationError { Text(error).foregroundStyle(theme.emphasisText) }
        if wizard.relocating { ProgressView("正在复制并重新打开…").controlSize(.small) }
    }

    @ViewBuilder private var accessibility: some View {
        heading("accessibility", "步骤 1 · 辅助功能授权",
                "让 Mac 键位增强、按前台应用生效的快捷键和顶排媒体键正常工作。")
        permissionCard("辅助功能", granted: wizard.accessibilityGranted)
        if !wizard.accessibilityGranted {
            Text("在系统设置中找到 Luthier 并打开开关。如未列出，请点「+」添加「应用程序」中的 Luthier。")
            Text("部分 macOS 版本中名称为「设备控制和数据访问」。").font(.caption).foregroundStyle(theme.muted)
        }
    }

    @ViewBuilder private var monitoring: some View {
        heading("keyboard", "步骤 2 · 输入监控授权",
                "用于按键触发 OLED 互动、实时音频与打字频谱、实键测试，以及在打字练习中识别键盘。")
        permissionCard("输入监控", granted: wizard.inputDetectedBySystem,
                       subtitle: wizard.inputMonitoringGrantedPendingRestart ? "macOS 需要重启 Luthier 使输入监控在当前会话生效" : nil)
        if !wizard.inputDetectedBySystem {
            Text("在系统设置中打开 Luthier 开关后，若系统弹出「退出并重新打开」，请直接点击；重启后会自动回到此向导确认完成。")
                .font(.callout).lineSpacing(3).padding(12).inspectorCard(theme)
            if wizard.openedInputSettings || wizard.inputMonitoringDegraded {
                ThemedSecondaryButton("重启 Luthier 使权限生效", icon: "arrow.clockwise") {
                    wizard.relaunchToApplyPermissions(relaunch: studio.relaunchApp)
                }
            }
            DisclosureGroup("已勾选开关，但这里仍未打勾？", isExpanded: $troubleshooting) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("临时签名版本更新后，macOS 可能还保留旧版授权。请先尝试重启，仍未生效再重置两项权限。")
                    Button("重置旧授权记录") { confirmReset = true }
                }.padding(.top, 6)
            }.font(.callout).foregroundStyle(theme.muted)
        }
    }

    @ViewBuilder private var ready: some View {
        heading("checkmark.seal.fill", "准备就绪", "两项权限均已生效，可以开始使用了。")
        StudioPanel {
            VStack(alignment: .leading, spacing: 9) {
                Label("安装位置 · \(wizard.bundleURL.path)", systemImage: "folder").lineLimit(2).truncationMode(.middle)
                ForEach([OnboardingStep.accessibility, .inputMonitoring]) { step in
                    Label(step.title, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        Toggle("登录时自动启动 Luthier（开机自启）", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
            .toggleStyle(.switch).controlSize(.small)
        Label(studio.template?.model ?? "暂未检测到真实键盘，也可以先打开演示模式体验", systemImage: "keyboard")
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).inspectorCard(theme)
    }

    @ViewBuilder private var navigation: some View {
        switch wizard.currentStep {
        case .installLocation:
            ThemedSecondaryButton("暂不移动，继续检查权限", action: wizard.skipRelocation)
            ThemedPrimaryButton("一键安装到「应用程序」并重新打开") { Task { await wizard.relocate() } }
        case .accessibility:
            if wizard.accessibilityGranted {
                ThemedPrimaryButton("下一步：输入监控 →") { wizard.currentStep = .inputMonitoring }
            } else { ThemedPrimaryButton("打开辅助功能设置", action: wizard.requestAccessibility) }
        case .inputMonitoring:
            if wizard.inputReady {
                ThemedPrimaryButton("下一步：完成设置 →") { wizard.currentStep = .ready }
            } else if wizard.inputMonitoringGrantedPendingRestart {
                ThemedPrimaryButton("重启 Luthier 并完成设置", icon: "arrow.clockwise") {
                    wizard.relaunchToApplyPermissions(relaunch: studio.relaunchApp)
                }
            } else { ThemedPrimaryButton("打开输入监控设置", action: wizard.requestInputMonitoring) }
        case .ready:
            if studio.device == nil {
                ThemedSecondaryButton("打开演示模式体验") {
                    wizard.completeOnboarding()
                    studio.setDemo(true)
                }
            }
            ThemedPrimaryButton("开始使用 Luthier", action: wizard.completeOnboarding)
        }
    }
}
