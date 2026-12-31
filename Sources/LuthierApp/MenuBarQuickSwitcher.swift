import AppKit
import KeyboardKit
import SwiftUI

struct MenuBarQuickSwitcher: View {
    let studio: StudioModel
    let openStudio: () -> Void
    @State private var brightness: Double = 80
    private var theme: AppTheme { studio.theme }

    var body: some View {
        if #available(macOS 15, *) {
            panel.containerBackground(.clear, for: .window)
        } else {
            panel
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let update = studio.updater.availableUpdate {
                StudioChip(title: "更新 \(update.tagName)", icon: "arrow.down.circle", selected: true, compact: true) {
                    openStudio()
                    studio.showingUpdateSheet = true
                }.disabled(studio.onboarding.isPresented)
            }
            if studio.isDirect || !studio.dynamicEffectDescriptors.isEmpty {
                group {
                    if !studio.dynamicEffectDescriptors.isEmpty { effectMenu }
                    backlight
                    if studio.lightingRotating {
                        HStack {
                            Label("灯光轮播中", systemImage: "repeat").foregroundStyle(theme.accentText)
                            Spacer()
                            StudioChip(title: "停止", icon: "stop.fill", compact: true) { studio.stopLightingRotation() }
                        }
                    }
                }
            }
            if let oled = studio.template?.oled, studio.capability((any OledSlots).self) != nil {
                group { display(oled) }
            }
            if let error = studio.errorMessage {
                Text(error).font(.caption).foregroundStyle(theme.emphasisText).lineLimit(3)
            } else if let message = studio.message {
                Text(message).font(.caption).foregroundStyle(theme.muted).lineLimit(2)
            }
            footer
        }
        .padding(16)
        .frame(width: 364)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(theme.text)
        .toggleStyle(.switch)
        .controlSize(.small)
        .background { theme.background }
        .clipShape(.rect(cornerRadius: MenuPanelBackground.radius, style: .continuous))
        .background { MenuPanelBackground() }
        .environment(\.studioTheme, theme)
        .environment(\.colorScheme, theme.scheme)
        .preferredColorScheme(theme.scheme)
        .tint(theme.accent)
        .modifier(ProfileSwitchDialog(studio: studio))
    }

    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(theme.accentText)
                    .frame(width: 38, height: 38)
                    .background(theme.accent.opacity(0.12), in: .rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(studio.template?.model ?? studio.waitingKeyboardName ?? "Luthier")
                        .font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    Text(studio.connectionTitle).font(.caption).foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
                BatteryLabel(battery: studio.status.battery)
            }
            if studio.capability((any ProfileSwitching).self) != nil,
               let count = studio.template?.capabilities.profileCount, count > 0 {
                SegmentedControlRow(options: Array(1...count), selection: Binding(
                    get: { Int(studio.activeProfile ?? 0) },
                    set: { studio.selectProfile(UInt8($0)) }
                )) { "P\($0)" }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("板载配置")
            }
        }
    }

    private func group(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.text.opacity(0.055), in: .rect(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private func display(_ oled: OledSpec) -> some View {
        HStack {
            Label(studio.displayTitle, systemImage: "display").fontWeight(.semibold)
            Spacer()
            if let slot = studio.activeOledSlot {
                Text("当前显示 · \(studio.playbackRoleTitle(slot))").font(.caption).foregroundStyle(theme.muted)
            }
            if oled.nativePresets > 0 {
                Menu("内置预设") {
                    ForEach(0..<oled.nativePresets, id: \.self) { index in
                        let preset = oled.presetDescriptor(at: index)
                        Button(preset.title, systemImage: studio.showingNative(index) ? "checkmark" : preset.symbol) {
                            studio.showNative(UInt8(index))
                        }
                    }
                }
                .fixedSize().disabled(!studio.canWriteHardware)
            }
        }
        ForEach(oled.slots, id: \.id) { slot in
            let status = studio.oledSlotPresentation(slot.id)
            HStack(spacing: 6) {
                Text(studio.playbackRoleTitle(slot.id)).font(.caption.weight(.medium)).foregroundStyle(theme.accentText)
                    .frame(minWidth: 18)
                let name = studio.oledSlotAssetName(slot.id)
                Text(name).lineLimit(1).help(name)
                Spacer(minLength: 0)
                OledSlotStatusLabel(status: status)
                if status == .interrupted {
                    Button("去恢复") { openScreenWorkspace() }
                        .buttonStyle(PanelButton(selected: false, width: 55))
                } else {
                    Button("显示\(studio.playbackRoleTitle(slot.id))") { studio.showSlot(slot.id) }
                        .buttonStyle(PanelButton(selected: studio.activeOledSlot == slot.id, width: 65))
                        .disabled(!studio.canWriteHardware || !status.allowsDisplaySelection)
                        .help("只切换键盘当前显示，不同步或写入素材")
                }
            }
        }
        if studio.matrixRotating {
            HStack {
                Text("定时换片中").foregroundStyle(theme.accentText)
                Spacer()
                Button("停止定时换片") { studio.stopMatrixRotation() }
                    .buttonStyle(PanelButton(selected: true, width: 92))
            }
        }
        if studio.rotation.selected {
            HStack {
                Text(studio.isRotating ? "交替显示中" :
                     studio.configuredDualSlotMode == nil ? "交替显示 · 待同步" : "交替显示已暂停")
                Spacer()
                Button(studio.isRotating ? "暂停交替显示" : "开始交替显示") {
                    studio.setDualSlotEnabled(!studio.isRotating)
                }
                .buttonStyle(PanelButton(selected: studio.isRotating, width: 92))
                .disabled(!studio.canWriteHardware || (!studio.isRotating && studio.configuredDualSlotMode == nil))
            }
        }
    }

    private func openScreenWorkspace() {
        studio.openOledWorkspace = true
        openStudio()
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack {
                BoardSaveButton(studio: studio)
                Spacer(minLength: 0)
                if studio.template?.oled != nil {
                    Button("打开屏幕工作区", action: openScreenWorkspace)
                        .buttonStyle(PanelButton(selected: false, width: 106))
                        .accessibilityIdentifier("menu-oled-screen")
                }
            }
            HStack(spacing: 8) {
                Button(action: openStudio) {
                    Label("打开主窗口", systemImage: "macwindow")
                }
                .buttonStyle(PanelButton(selected: false, height: 34))
                if studio.template?.oled != nil {
                    Button {
                        studio.requestOledAssetManager()
                        openStudio()
                    } label: {
                        Label("OLED 素材管理", systemImage: "rectangle.split.2x1")
                    }
                    .buttonStyle(PanelButton(selected: true, height: 34))
                    .accessibilityIdentifier("menu-oled-assets")
                }
            }
            HStack {
                Toggle("开机自启", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
                    .fixedSize()
                Spacer()
                Button { StudioLifecycle.requestQuit() } label: {
                    Label("退出 Luthier", systemImage: "power")
                }
                .buttonStyle(.plain).foregroundStyle(theme.muted)
                .keyboardShortcut("q")
            }
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder private var effectMenu: some View {
        let catalog = studio.dynamicEffectDescriptors
        let available = studio.canWriteHardware || (studio.liveEffectTask != nil && !studio.isUploading)
        HStack(spacing: 10) {
            Label("键盘灯效", systemImage: "lightbulb").fontWeight(.semibold).fixedSize()
            Spacer(minLength: 0)
            ThemedSelectMenu("键盘灯效", options: catalog.map { Optional($0.id) },
                             selection: Binding(get: { studio.editingDynamicEffect?.effectID }, set: { id in
                guard let descriptor = catalog.first(where: { $0.id == id }) else { return }
                studio.setDynamicEffect(studio.quickDynamicEffect(descriptor))
            }), compact: true) { id in
                guard let descriptor = catalog.first(where: { $0.id == id }) else { return "选择灯效" }
                return "\(descriptor.title) · \(descriptor.englishName)"
            }
            .disabled(!available)
        }
        if !available {
            Text(studio.device == nil ? "请先连接键盘" : studio.hardwareActivity.notice)
                .font(.caption).foregroundStyle(theme.muted)
        }
    }

    private func brightnessRow(_ title: String, value: Binding<Double>, minimum: Double) -> some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(theme.muted)
            Slider(value: value, in: minimum...100) { Text(title) }.labelsHidden()
            Text("\(Int(value.wrappedValue.rounded()))%")
                .monospacedDigit().frame(width: 38, alignment: .trailing)
        }
    }

    @ViewBuilder private var backlight: some View {
        if studio.isDirect {
            brightnessRow("动画亮度", value: Binding(get: { studio.directBrightness * 100 },
                                                 set: { studio.setDirectBrightness($0 / 100) }), minimum: 0)
                .disabled(studio.directState != .running)
        } else if !studio.canAdjustBacklight {
            Text(studio.unrecognizedEffectNotice ?? "切换灯效后可调节亮度和颜色").font(.caption).foregroundStyle(theme.muted)
        } else {
            onboardBacklight
        }
    }

    private var onboardBacklight: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("RGB 背光").foregroundStyle(theme.muted)
                Spacer()
                if studio.staticEffectDescriptor != nil {
                    ForEach(Array([RGB(255, 232, 208), RGB(68, 206, 224), RGB(120, 112, 255), RGB(255, 80, 117)].enumerated()),
                            id: \.offset) { swatch in
                        Button { studio.setBacklight(enabled: true, brightness: UInt8(brightness), color: swatch.element) } label: {
                            Circle().fill(Color(rgb: swatch.element)).frame(width: 16, height: 16)
                                .overlay { Circle().strokeBorder(theme.text.opacity(0.18)) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("RGB \(swatch.element.red), \(swatch.element.green), \(swatch.element.blue)")
                    }
                }
                Toggle("RGB 背光", isOn: Binding(get: { studio.adjustableBacklight?.brightness != 0 }, set: {
                    studio.setBacklight(enabled: $0, brightness: UInt8(max(1, brightness)))
                })).labelsHidden().padding(.leading, 4)
            }
            brightnessRow("亮度", value: Binding(get: { brightness }, set: { value in
                brightness = value.rounded()
                studio.setBacklight(enabled: true, brightness: UInt8(brightness), immediate: false)
            }), minimum: 1)
        }
        .disabled(studio.isUploading)
        .onChange(of: studio.adjustableBacklight, initial: true) {
            guard let value = studio.adjustableBacklight?.brightness else { return }
            brightness = Double(value > 0 ? value : studio.restoreBrightness)
        }
    }
}

// MenuBarExtra supplies a window background behind the clipped SwiftUI content.
private struct MenuPanelBackground: NSViewRepresentable {
    static let radius: CGFloat = 22

    final class Host: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let content = window.contentView else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            content.wantsLayer = true
            content.layer?.cornerCurve = .continuous
            content.layer?.cornerRadius = MenuPanelBackground.radius
            content.layer?.masksToBounds = true
            window.invalidateShadow()
        }
    }

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {}
}

private struct PanelButton: ButtonStyle {
    @Environment(\.studioTheme) private var theme
    @State private var hovered = false
    let selected: Bool
    var width: CGFloat?
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, minHeight: height)
            .frame(width: width)
            .foregroundStyle(selected ? theme.accentText : theme.text)
            .background((selected ? theme.accent : theme.text)
                .opacity(configuration.isPressed ? 0.24 : hovered || selected ? 0.15 : 0.065),
                in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
