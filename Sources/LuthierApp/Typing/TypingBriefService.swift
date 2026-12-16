import AppKit
import Foundation

/// The only data allowed into daily.json and the reply to the settings page.
struct TypingDailySettings: Codable, Sendable {
    enum Mode: String, Codable, Sendable { case api, folder }

    let enabled: Bool
    var topics: [String]
    let language: String
    let limit: Int
    let mode: Mode
    var provider: TypingProvider.Config

    enum CodingKeys: CodingKey { case enabled, topics, language, limit, mode, provider }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        topics = try values.decode([String].self, forKey: .topics)
        language = try values.decode(String.self, forKey: .language)
        limit = try values.decode(Int.self, forKey: .limit)
        // Configurations from the local exchange version must never opt in to a network call.
        mode = try values.decodeIfPresent(Mode.self, forKey: .mode) ?? .folder
        provider = try values.decodeIfPresent(TypingProvider.Config.self, forKey: .provider) ?? .init()
    }

    mutating func validate(manual: Bool) throws {
        topics = try DailyBrief.cleanedTopics(topics)
        guard ["en", "zh"].contains(language), (1...3).contains(limit) else {
            throw DailyBrief.Failure("请选择中文或英文，每日 1 至 3 篇。")
        }
        if mode == .api && (manual || enabled) {
            provider = try TypingProvider.validate(provider)
        } else {
            // A disabled subscription may be a draft. Still reject credentials in URLs.
            if !provider.modelURL.isEmpty {
                provider.modelURL = try TypingProvider.normalizeURL(provider.modelURL, role: .model)
            }
            if !provider.searchURL.isEmpty {
                provider.searchURL = try TypingProvider.normalizeURL(provider.searchURL, role: .search)
            }
            guard provider.prompt.count <= 4_000, provider.model.utf8.count <= 256 else {
                throw TypingProvider.Failure("请缩短提示词或模型名称。")
            }
        }
    }
}

/// Credentials only exist in the incoming command. An omitted field keeps the key,
/// an empty value removes it, and a nonempty value replaces it for this address.
private struct BriefChange: Decodable {
    struct Credentials: Decodable {
        let model: String?
        let search: String?
    }

    var settings: TypingDailySettings
    let manual: Bool
    let credentials: Credentials

    struct Saved: Encodable, Sendable {
        let settings: TypingDailySettings
        let manual: Bool
    }

    static func apply(_ data: Data) throws -> Saved {
        guard data.count <= 131_072 else { throw TypingProvider.Failure("每日精选配置过大。") }
        var change = try JSONDecoder().decode(Self.self, from: data)
        try change.settings.validate(manual: change.manual)
        let config = change.settings.provider
        let edits: [(TypingProvider.Role, String, String?)] = [
            (.model, config.modelURL, change.credentials.model),
            (.search, config.searchURL, change.credentials.search)
        ]
        // Validate both edits before touching the login keychain.
        for (role, url, value) in edits {
            guard let value else { continue }
            _ = try TypingProvider.normalizeURL(url, role: role)
            if !value.isEmpty { _ = try TypingProvider.validatedKey(value) }
        }
        for (role, url, value) in edits {
            guard let value else { continue }
            if value.isEmpty {
                try TypingProvider.deleteKey(role, url: url)
            } else {
                try TypingProvider.saveKey(value, for: role, url: url)
            }
        }
        return Saved(settings: change.settings, manual: change.manual)
    }
}

/// Schedules updates only while Luthier is running. A manual check does not turn on the timer.
@MainActor
final class TypingBriefService: NSObject {
    static let shared = TypingBriefService()
    let directory = TypingStorage.root.appendingPathComponent("Daily", isDirectory: true)
    private let online = TypingStorage.root.appendingPathComponent("Generated", isDirectory: true)
    weak var client: TypingStudioView.Coordinator?
    private var settings: TypingDailySettings?
    private var timer: Timer?
    private var pending: Task<Void, Never>?
    private var revision = 0
    private var saving = false
    private var failure: (message: String, retryAfter: Date)?

    private struct Status: Encodable {
        let message: String
        let failed: Bool
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(resume(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(resume(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        guard let raw = TypingStorage.read("daily"),
              var saved = try? JSONDecoder().decode(TypingDailySettings.self, from: raw),
              (try? saved.validate(manual: false)) != nil else { return }
        schedule(saved, manual: false)
    }

    func configure(from data: Data) {
        guard !saving else { return }
        saving = true
        revision += 1
        pending?.cancel()
        pending = nil
        Task {
            do {
                let saved = try await Task.detached(priority: .utility) {
                    try BriefChange.apply(data)
                }.value
                let encoded = try JSONEncoder().encode(saved.settings)
                try TypingStorage.save("daily", json: String(decoding: encoded, as: UTF8.self))
                saving = false
                client?.send("typingSaved", saved)
                schedule(saved.settings, manual: saved.manual)
            } catch {
                saving = false
                let message = Self.message(error, fallback: "每日精选配置未保存，请检查输入与本地存储。")
                client?.send("typingSaved", ["error": message])
            }
        }
    }

    private func schedule(_ value: TypingDailySettings, manual: Bool) {
        settings = value
        failure = nil
        timer?.invalidate()
        timer = nil
        if value.enabled {
            timer = Timer.scheduledTimer(timeInterval: 900, target: self, selector: #selector(check(_:)),
                                         userInfo: nil, repeats: true)
        }
        if value.enabled || manual {
            poll(manual: manual)
        } else {
            client?.present(.init(day: "", status: "disabled", items: []))
        }
    }

    @objc private func check(_ timer: Timer) { poll() }
    @objc private func resume(_ notification: Notification) { poll() }

    func poll(manual: Bool = false) {
        guard !saving, pending == nil, let current = settings, current.enabled || manual else { return }
        if let failure, failure.retryAfter > Date() {
            sendStatus(failure.message, failed: true)
            return
        }
        let token = revision
        let api = current.mode == .api
        let mailbox = DailyBrief(directory: api ? online : directory)
        let query = DailyBrief.Settings(enabled: true, topics: current.topics,
                                        language: current.language, limit: current.limit)
        pending = Task {
            defer { if token == revision { pending = nil } }
            do {
                var result = try await mailbox.check(query, input: api ? .provider(nil) : .folder)
                guard token == revision else { return }
                if let request = result.pendingRequest {
                    client?.present(result)
                    sendStatus("正在搜索和整理今日素材…")
                    let reply = try await TypingProvider().process(request: request, config: current.provider)
                    guard token == revision, !Task.isCancelled else { return }
                    result = try await mailbox.check(query, input: .provider(reply))
                    guard token == revision else { return }
                    guard result.status != "waiting" else {
                        throw DailyBrief.Failure("日期或选题已变更，请重新检查今日精选。")
                    }
                }
                failure = nil
                client?.present(result)
            } catch {
                guard token == revision, !Task.isCancelled else { return }
                let message = Self.message(error, fallback: "更新失败，请检查每日素材目录和服务配置。")
                failure = (message, Date().addingTimeInterval(900))
                sendStatus(message, failed: true)
            }
        }
    }

    private func sendStatus(_ message: String, failed: Bool = false) {
        client?.send("typingProviderStatus", Status(message: message, failed: failed))
    }

    private static func message(_ error: Error, fallback: String) -> String {
        (error as? TypingProvider.Failure)?.errorDescription
            ?? (error as? DailyBrief.Failure)?.errorDescription ?? fallback
    }
}

private extension DailyBrief {
    /// Run the file transaction off the main actor while keeping cancellation from the caller.
    func check(_ settings: Settings, input: Input) async throws -> Result {
        try Task.checkCancellation()
        return try poll(settings, input: input)
    }
}
