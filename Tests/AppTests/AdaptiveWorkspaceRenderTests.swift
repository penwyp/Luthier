import AppKit
import DriverSimulated
import KeyboardKit
import OledStudio
import SwiftUI
import Testing
@testable import LuthierApp

@MainActor
struct AdaptiveWorkspaceRenderTests {
    @Test(.serialized, arguments: AppTheme.allCases)
    func adaptiveWorkspaces(theme: AppTheme) async throws {
        _ = NSApplication.shared
        // Use only bundled templates and in-memory devices. Don't start discovery,
        // migrate the user's library, or populate the on-disk poster cache.
        let unused = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let templates = try TemplateRegistry(overrideDirectory: unused).load().templates
        let defaults = try #require(UserDefaults(suiteName: "TestRender.\(UUID())"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: unused))
        studio.demo = true
        studio.demoLibrary = DevicePickerFilter(templates: studio.registry.demoTemplates(in: templates))

        func select(_ id: String) throws {
            let template = try #require(templates.first { $0.id == id })
            let choice = StudioModel.DeviceChoice(id: UUID(), device: try SimulatedDevice(template: template))
            studio.choices = [choice]
            studio.selection = choice.id
        }

        try select("vgn.v98pro-v4-1k.ansi")
        let spec = try #require(studio.template?.oled)
        let preset = try #require(OledAssetRepository.dotMatrixBuiltIns.first)
        let frames = try await studio.library.frames(assetID: preset.id, spec: spec)
        studio.pixelEditor = PixelEditor(id: preset.id, name: preset.name, width: spec.width, height: spec.height, frames: frames)
        studio.selectPixelFrame(1)
        studio.openOledWorkspace = true
        try await check(LightingWorkspace(studio: studio), theme, "点阵画板", 1110, 610)
        #expect(!studio.openOledWorkspace)
        try await check(DeviceSettingsPopover(studio: studio), theme, "设备设置", 376, 560)
        try await check(DevicePickerPopover(studio: studio), theme, "设备选择器", 440, 548)

        studio.endPixelEditing()
        try select("sim.alice-dual-knob")
        try await check(KeymapWorkspace(studio: studio, openOLED: {}), theme, "双旋钮", 1330, 760)

        try select("asus.rog.azoth-extreme.ansi")
        let slots = try #require(studio.capability((any OledSlots).self))
        studio.status.oledPage = slots.nativePage
        studio.status.oledSlot = 0
        studio.openOledWorkspace = true
        try await check(LightingWorkspace(studio: studio), theme, "OLED", 1440, 760)
        #expect(!studio.openOledWorkspace)
        #expect(!FileManager.default.fileExists(atPath: unused.path))
    }

    private func check(_ view: some View, _ theme: AppTheme, _ name: String,
                       _ width: CGFloat, _ height: CGFloat) async throws {
        // Yield the main RunLoop between AppKit renders so concurrent main-actor timers run on time.
        try await Task.sleep(for: .milliseconds(20))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let content = view.frame(width: width, height: height).background(theme.background)
            .environment(\.studioTheme, theme).environment(\.colorScheme, theme.scheme).tint(theme.accent)
        let host = NSHostingView(rootView: content)
        // Keep the search field off-window so it cannot acquire keyboard focus.
        host.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10)) // Allow the initial screen selection to update the inspector.
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds == bounds, "\(name) · \(theme.title)")
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let backing = host.convertToBacking(bounds)
        #expect(bitmap.pixelsWide == Int(backing.width) && bitmap.pixelsHigh == Int(backing.height))
        // A flat fill or the theme gradient alone must not count as rendered content.
        var edges = 0
        if let bytes = bitmap.bitmapData, bitmap.bitsPerSample == 8, bitmap.samplesPerPixel >= 3, !bitmap.isPlanar {
            let bpp = bitmap.bitsPerPixel / 8
            let rowBytes = bitmap.bytesPerRow
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 11) {
                var previous: Int?
                let row = y * rowBytes
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 11) {
                    let offset = row + x * bpp
                    let luma = (Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])) / 3
                    if let previous, abs(luma - previous) > 38 { edges += 1 }
                    previous = luma
                }
                if edges > 20 { break }
            }
        } else {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 11) {
                var previous: CGFloat?
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 11) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray) else { continue }
                    let value = color.whiteComponent * color.alphaComponent
                    if let previous, abs(value - previous) > 0.15 { edges += 1 }
                    previous = value
                }
                if edges > 20 { break }
            }
        }
        #expect(edges > 20, "\(name) · \(theme.title) 缺少可见内容")
    }
}
