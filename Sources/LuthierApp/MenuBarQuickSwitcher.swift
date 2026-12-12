import KeyboardKit
import SwiftUI

struct MenuBarQuickSwitcher: View {
    let studio: StudioModel
    @Environment(\.openWindow) private var openWindow
    @State private var brightness: Double = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(studio.template?.model ?? "Luthier").font(.headline)
                    Text(studio.connectionTitle).font(.caption).foregroundStyle(studio.theme.muted)
                }
                Spacer()
                BatteryLabel(battery: studio.status.battery)
            }
            ProfilePills(studio: studio)
            if !studio.dynamicEffectDescriptors.isEmpty { effectMenu }
            if studio.isDirect || !studio.dynamicEffectDescriptors.isEmpty { backlight }
            if let oled = studio.template?.oled, studio.capability((any OledSlots).self) != nil {
                Divider()
                HStack {
                    Text(studio.displayTitle).font(.caption.weight(.semibold))
                    ForEach(oled.slots, id: \.id) { slot in
                        StudioChip(title: "槽位 \(slot.id)", selected: studio.activeOledSlot == slot.id) {
                            studio.showSlot(slot.id)
                        }
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 6) {
                    ForEach(0..<oled.nativePresets, id: \.self) { index in
                        let preset = oled.presetDescriptor(at: index)
                        StudioChip(title: preset.title, icon: preset.symbol, selected: studio.showingNative(index)) {
                            studio.showNative(UInt8(index))
                        }
                    }
                }
            }
            if let error = studio.errorMessage {
                Text(error).font(.caption).foregroundStyle(studio.theme.emphasisText).lineLimit(3)
            } else if let message = studio.message {
                Text(message).font(.caption).foregroundStyle(studio.theme.muted).lineLimit(2)
            }
            Divider()
            HStack {
                BoardSaveButton(studio: studio)
                Spacer()
                ThemedSecondaryButton("打开主窗口", icon: "macwindow") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "studio")
                }
            }
            Toggle("开机自启", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
            Divider()
            Menu("更多") {
                Button(studio.demo ? "退出演示模式" : "进入演示模式") { studio.setDemo(!studio.demo) }
            }
            .menuStyle(.borderlessButton).font(.caption).foregroundStyle(studio.theme.muted).fixedSize()
        }
        .padding(16)
        .frame(width: 355)
        .foregroundStyle(studio.theme.text)
        .toggleStyle(.switch)
        .controlSize(.small)
        .background { studio.theme.background }
        .environment(\.studioTheme, studio.theme)
        .preferredColorScheme(studio.theme.scheme)
        .tint(studio.theme.accent)
        .modifier(ProfileSwitchDialog(studio: studio))
    }

    @ViewBuilder private var effectMenu: some View {
        let catalog = studio.dynamicEffectDescriptors
        let available = studio.canWriteHardware || (studio.liveEffectTask != nil && !studio.isUploading)
        HStack(spacing: 10) {
            Text("键盘灯效").font(.caption.weight(.semibold))
            Spacer(minLength: 0)
            ThemedSelectMenu("键盘灯效", options: catalog.map { Optional($0.id) },
                             selection: Binding(get: { studio.editingDynamicEffect?.effectID }, set: { id in
                guard let descriptor = catalog.first(where: { $0.id == id }) else { return }
                studio.setDynamicEffect(studio.quickDynamicEffect(descriptor))
            }), icon: "lightbulb", compact: true) { id in
                guard let descriptor = catalog.first(where: { $0.id == id }) else { return "选择灯效" }
                return "\(descriptor.title) · \(descriptor.englishName)"
            }
            .disabled(!available)
        }
        if !available {
            Text(studio.device == nil ? "请先连接键盘" : studio.hardwareActivity.notice)
                .font(.caption).foregroundStyle(studio.theme.muted)
        }
    }

    @ViewBuilder private var backlight: some View {
        if studio.isDirect {
            HStack(spacing: 7) {
                Slider(value: Binding(get: { studio.directBrightness * 100 },
                                      set: { studio.setDirectBrightness($0 / 100) }), in: 0...100, step: 1) {
                    Text("动画亮度")
                }
                Text("\(Int((studio.directBrightness * 100).rounded()))%").font(.caption.monospacedDigit())
            }
            .disabled(studio.directState != .running)
        } else if !studio.canAdjustBacklight {
            Text(studio.unrecognizedEffectNotice ?? "切换灯效后可调节亮度和颜色").font(.caption).foregroundStyle(studio.theme.muted)
        } else {
            onboardBacklight
        }
    }

    private var onboardBacklight: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("RGB 背光", isOn: Binding(get: { studio.adjustableBacklight?.brightness != 0 }, set: {
                studio.setBacklight(enabled: $0, brightness: UInt8(max(1, brightness)))
            }))
            HStack(spacing: 7) {
                Slider(value: Binding(get: { brightness }, set: { value in
                    brightness = value
                    studio.setBacklight(enabled: true, brightness: UInt8(value), immediate: false)
                }), in: 1...100, step: 1) { Text("亮度") }
                Text("\(Int(brightness))%").font(.caption.monospacedDigit())
            }
            if studio.staticEffectDescriptor != nil {
                HStack(spacing: 9) {
                    ForEach(Array([RGB(255, 232, 208), RGB(68, 206, 224), RGB(120, 112, 255), RGB(255, 80, 117)].enumerated()),
                            id: \.offset) { swatch in
                        Button { studio.setBacklight(enabled: true, brightness: UInt8(brightness), color: swatch.element) } label: {
                            Circle().fill(Color(rgb: swatch.element)).frame(width: 17, height: 17)
                                .overlay { Circle().strokeBorder(.primary.opacity(0.17)) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("RGB \(swatch.element.red), \(swatch.element.green), \(swatch.element.blue)")
                    }
                }
            }
        }
        .disabled(studio.isUploading)
        .onChange(of: studio.adjustableBacklight, initial: true) {
            guard let value = studio.adjustableBacklight?.brightness else { return }
            brightness = Double(value > 0 ? value : studio.restoreBrightness)
        }
    }
}
