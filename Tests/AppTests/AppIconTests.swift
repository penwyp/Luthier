import AppKit
import Testing
@testable import LuthierApp

@MainActor
struct AppIconTests {
    @Test func catalogAndSelection() throws {
        let app = NSApplication.shared
        let previous = app.applicationIconImage
        let suite = "AppIconTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            app.applicationIconImage = previous
            defaults.removePersistentDomain(forName: suite)
        }
        let icons = AppIcon.sections(matching: "").flatMap(\.icons)
        #expect(icons.map(\.id) == Array(1...120))
        for icon in [AppIcon.original] + icons {
            #expect(icon.image?.isValid == true, "缺少图标 \(icon.id)")
        }
        #expect(AppIcon.sections(matching: "23").flatMap(\.icons) == [.standard])
        #expect(AppIcon.sections(matching: "猫耳").flatMap(\.icons) == [.standard])
        let model = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults)
        #expect(model.appIcon.id == 23)
        for icon in [AppIcon(id: 120), .original, .standard] {
            model.selectAppIcon(icon)
            #expect(model.appIcon == icon)
            #expect(StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults).appIcon == icon)
        }
        defaults.set(999, forKey: AppIcon.preference)
        #expect(AppIcon.saved(in: defaults) == .standard)
    }
}
