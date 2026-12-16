import AppKit
import Foundation

/// App-lifetime scheduling only. No network calls, launch agent or background key monitor.
@MainActor
final class TypingBriefService: NSObject {
    static let shared = TypingBriefService()
    let directory = TypingStorage.root.appendingPathComponent("Daily", isDirectory: true)
    weak var client: TypingStudioView.Coordinator?
    private var settings = DailyBrief.Settings()
    private var timer: Timer?
    private var pending: Task<Void, Never>?
    private var revision = 0
    private var lastFailure: String?

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(resume(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(resume(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        if let raw = TypingStorage.read("daily"),
           let saved = try? JSONDecoder().decode(DailyBrief.Settings.self, from: raw) {
            configure(saved)
        }
    }

    func configure(_ value: DailyBrief.Settings) {
        settings = value
        timer?.invalidate()
        timer = nil
        revision += 1
        lastFailure = nil
        if value.enabled {
            timer = Timer.scheduledTimer(timeInterval: 900, target: self, selector: #selector(check(_:)),
                                         userInfo: nil, repeats: true)
            poll()
        } else {
            client?.present(.init(day: "", status: "disabled", items: []))
        }
    }

    @objc private func check(_ timer: Timer) { poll() }
    @objc private func resume(_ notification: Notification) { poll() }

    func poll() {
        guard settings.enabled else { return }
        revision += 1
        let token = revision
        let mailbox = DailyBrief(directory: directory)
        let current = settings
        let previous = pending
        pending = Task {
            await previous?.value
            guard token == revision else { return }
            do {
                let result = try await Task.detached(priority: .utility) {
                    try mailbox.poll(current)
                }.value
                guard token == revision else { return }
                lastFailure = nil
                client?.present(result)
            } catch {
                guard token == revision, let client else { return }
                let message = error.localizedDescription
                if message != lastFailure { client.send("typingError", message) }
                lastFailure = message
            }
        }
    }
}
