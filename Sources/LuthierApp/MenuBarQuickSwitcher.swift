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
            if studio.isDirect || studio.capability((any OnboardEffects).self) != nil { backlight }
            if let oled = studio.template?.oled, studio.capability((any OledSlots).self) != nil {
                Divider()
                HStack {
                    Text("OLED").font(.caption.weight(.semibold))
                    ForEach(oled.slots, id: \.id) { slot in
                        StudioChip(title: "Slot \(slot.id)", selected: studio.status.oledPage == slot.page) {
                            studio.showSlot(slot.id)
                        }
                    }
                }
                HStack(spacing: 4) {
                    ForEach(0..<oled.nativePresets, id: \.self) { index in
                        StudioChip(title: "#\(index)", selected: studio.showingNative(index)) { studio.showNative(UInt8(index)) }
                    }
                }
            }
            if let message = studio.message ?? studio.errorMessage {
                Text(message).font(.caption).foregroundStyle(studio.theme.pink).lineLimit(2)
            }
            Divider()
            HStack {
                BoardSaveButton(studio: studio)
                Spacer()
                Button("打开主窗口", systemImage: "macwindow") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "studio")
                }
            }
            Toggle("开机自启", isOn: Binding(get: { studio.launchAtLogin }, set: studio.setLaunchAtLogin))
            Toggle("演示模式", isOn: Binding(get: { studio.demo }, set: studio.setDemo))
        }
        .padding(16)
        .frame(width: 355)
        .background { studio.theme.background }
        .environment(\.studioTheme, studio.theme)
        .preferredColorScheme(studio.theme.scheme)
        .tint(studio.theme.accent)
        .modifier(ProfileSwitchDialog(studio: studio))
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
            Text("请先在主窗口应用一次键盘灯效").font(.caption)
        } else {
            onboardBacklight
        }
    }

    private var onboardBacklight: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("RGB 背光", isOn: Binding(get: { studio.boardEffect?.brightness != 0 }, set: {
                studio.setBacklight(enabled: $0, brightness: UInt8(max(1, brightness)))
            }))
            HStack(spacing: 7) {
                Slider(value: $brightness, in: 1...100, step: 1) {
                    Text("亮度")
                } onEditingChanged: { editing in
                    if !editing { studio.setBacklight(enabled: true, brightness: UInt8(brightness)) }
                }
                Text("\(Int(brightness))%").font(.caption.monospacedDigit())
            }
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
        .onChange(of: studio.boardEffect?.brightness, initial: true) {
            if let value = studio.boardEffect?.brightness, value > 0 { brightness = Double(value) }
        }
    }
}
