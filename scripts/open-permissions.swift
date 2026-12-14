import AppKit

let settingsID = "com.apple.systempreferences"
let settings = URL(fileURLWithPath: "/System/Applications/System Settings.app")
let canArrange = AXIsProcessTrusted()

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

func mainWindow(_ app: NSRunningApplication) -> AXUIElement? {
    let element = AXUIElementCreateApplication(app.processIdentifier)
    return (attribute(element, kAXWindowsAttribute) as? [AXUIElement])?.first
}

func openPane(_ anchor: String, titles: Set<String>) async throws -> NSRunningApplication {
    // Reuse a matching pane on repeated invocations without navigating the other window away.
    if canArrange {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: settingsID) {
            if let window = mainWindow(app), let title = attribute(window, kAXTitleAttribute) as? String,
               titles.contains(title) {
                app.activate()
                return app
            }
        }
    }
    let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(anchor)")!
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    return try await NSWorkspace.shared.open([url], withApplicationAt: settings, configuration: config)
}

func arrange(_ apps: [NSRunningApplication]) async throws {
    guard canArrange, let screen = NSScreen.main, let primary = NSScreen.screens.first else {
        print("若两个窗口重叠，请拖动前面的窗口。")
        return
    }
    // AppKit uses a bottom-left origin. Accessibility uses the primary screen's top left.
    let area = screen.visibleFrame
    for _ in 0..<40 {
        let windows = apps.compactMap(mainWindow)
        if windows.count == 2 {
            for (index, window) in windows.enumerated() {
                guard let raw = attribute(window, kAXSizeAttribute) else { continue }
                var size = CGSize.zero
                guard AXValueGetValue(raw as! AXValue, .cgSize, &size) else { continue }
                let offset = max(0, min(size.width + 12, area.width - size.width - 12)) / 2
                var point = CGPoint(x: area.midX - size.width / 2 + (index == 0 ? -offset : offset),
                                    y: primary.frame.maxY - area.maxY + max(0, area.height - size.height) / 2)
                if let position = AXValueCreate(.cgPoint, &point) {
                    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
                }
            }
            return
        }
        try await Task.sleep(for: .milliseconds(100))
    }
}

do {
    let input = try await openPane("ListenEvent", titles: ["输入监控", "Input Monitoring"])
    let access = try await openPane("Accessibility", titles: ["辅助功能", "Accessibility", "设备控制和数据访问", "Device Control & Data Access"])
    try await arrange([input, access])
} catch {
    FileHandle.standardError.write(Data("打开权限设置失败：\(error.localizedDescription)\n".utf8))
    exit(1)
}
