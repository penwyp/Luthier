import Foundation

/// Shared validation and once-a-day cache for file exchange and online editing.
/// Only the file exchange mode accepts a response from disk.
struct DailyBrief: Sendable {
    enum Input: Sendable {
        case folder
        case provider(Data?)

        var isOnline: Bool {
            if case .provider = self { return true }
            return false
        }
    }

    struct Settings: Codable, Sendable {
        var enabled: Bool
        var topics: [String]
        var language: String
        var limit: Int

        init(enabled: Bool = false, topics: [String] = [], language: String = "en", limit: Int = 2) {
            self.enabled = enabled
            self.topics = topics
            self.language = language
            self.limit = limit
        }
    }

    struct Item: Codable, Sendable {
        let id, title, text, language, source, url, publishedAt, topic: String
    }

    struct Result: Codable, Sendable {
        let day, status: String
        let items: [Item]
        // Only native code needs the request. It never crosses the WebKit bridge.
        var pendingRequest: Data? = nil
        enum CodingKeys: CodingKey { case day, status, items }
    }

    private struct Request: Codable {
        let version: Int
        let requestID, day, timeZone, language: String
        let topics: [String]
        let limit: Int
    }

    private struct Candidate: Codable {
        let title, text, language, source, url, publishedAt, topic: String
        let relevance: Double
    }

    private struct Response: Codable {
        let version: Int
        let requestID, day: String
        let items: [Candidate]
    }

    private struct Accepted: Codable {
        let request: Request
        let acceptedAt: Date
        let items: [Candidate]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let lock = NSLock()
    private static let zone = "Asia/Shanghai"
    private let directory: URL

    init(directory: URL) { self.directory = directory }

    func poll(_ settings: Settings, now: Date = Date(), input: Input = .folder) throws -> Result {
        let day = Self.dayString(now)
        guard settings.enabled else { return Result(day: day, status: "disabled", items: []) }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let folder = directory.appendingPathComponent(day, isDirectory: true)
        let acceptedFile = folder.appendingPathComponent("accepted.json")
        let requestFile = folder.appendingPathComponent("request.json")
        let responseFile = folder.appendingPathComponent("response.json")
        var waiting = Result(day: day, status: "waiting", items: [])
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Failure("每日素材目录不能是符号链接")
        }

        // A completed day always wins, including a deliberately empty batch.
        if let saved = try read(Accepted.self, from: acceptedFile) {
            guard saved.request.day == day, Self.dayString(saved.acceptedAt) == day,
                  saved.request.version == 1, (1...3).contains(saved.request.limit),
                  saved.items.count <= saved.request.limit,
                  saved.items.allSatisfy({ validate($0, against: saved.request, now: saved.acceptedAt) != nil })
            else { throw Failure("当日素材缓存未通过校验") }
            return result(for: saved, online: input.isOnline)
        }

        let topics = try Self.cleanedTopics(settings.topics)
        guard ["en", "zh"].contains(settings.language), (1...3).contains(settings.limit) else {
            throw Failure("请选择中文或英文，每日 1 至 3 篇")
        }
        let request: Request
        if let prior = try read(Request.self, from: requestFile),
           prior.version == 1, prior.day == day, prior.timeZone == Self.zone,
           prior.language == settings.language, prior.topics == topics, prior.limit == settings.limit,
           UUID(uuidString: prior.requestID) != nil {
            request = prior
        } else {
            request = Request(version: 1, requestID: UUID().uuidString, day: day, timeZone: Self.zone,
                              language: settings.language, topics: topics, limit: settings.limit)
            try write(request, to: requestFile)
            if !input.isOnline { return waiting }
        }

        let response: Response
        switch input {
        case .folder:
            guard let file = try read(Response.self, from: responseFile) else { return waiting }
            response = file
        case .provider(nil):
            waiting.pendingRequest = try JSONEncoder().encode(request)
            return waiting
        case .provider(let data?):
            guard data.count <= 131_072, let online = try? JSONDecoder().decode(Response.self, from: data)
            else { throw Failure("无法解析每日精选结果。") }
            response = online
        }
        guard response.requestID == request.requestID, response.day == day else { return waiting }
        guard response.version == 1, response.items.count <= 12 else {
            throw Failure("每日素材需要 v1 格式，候选不得超过 12 条")
        }
        let eligible = response.items.compactMap { validate($0, against: request, now: now) }
            .sorted { a, b in
                if a.item.relevance != b.item.relevance { return a.item.relevance > b.item.relevance }
                if a.published != b.published { return a.published > b.published }
                return a.item.url < b.item.url
            }
        if eligible.isEmpty && !response.items.isEmpty {
            throw Failure("没有通过时效、来源与正文检查的素材，请更新响应")
        }

        var seen = Set<String>()
        // The 48-hour freshness window overlaps at most two previous Shanghai days.
        for offset in 1...2 {
            let previous = Self.dayString(now.addingTimeInterval(-Double(offset) * 86_400))
            let file = directory.appendingPathComponent(previous).appendingPathComponent("accepted.json")
            if let saved = try? read(Accepted.self, from: file) {
                for item in saved.items { seen.formUnion(keys(for: item)) }
            }
        }
        var selected: [Candidate] = []
        for (item, _) in eligible {
            let identities = keys(for: item)
            guard seen.isDisjoint(with: identities) else { continue }
            seen.formUnion(identities)
            selected.append(item)
            if selected.count == request.limit { break }
        }
        let accepted = Accepted(request: request, acceptedAt: now, items: selected)
        try Task.checkCancellation()
        try write(accepted, to: acceptedFile)
        return result(for: accepted, online: input.isOnline)
    }

    private func result(for saved: Accepted, online: Bool) -> Result {
        let day = saved.request.day
        let namespace = online ? "brief.api" : "brief"
        let items = saved.items.enumerated().map { index, c in
            Item(id: "\(namespace).\(day).\(index + 1)", title: c.title, text: c.text, language: c.language,
                 source: c.source, url: c.url, publishedAt: c.publishedAt, topic: c.topic)
        }
        return Result(day: day, status: items.isEmpty ? "empty" : "ready", items: items)
    }

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: zone)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func cleanedTopics(_ topics: [String]) throws -> [String] {
        var labels: [String] = []
        for topic in topics {
            let label = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { continue }
            guard plain(label, max: 40) else { throw Failure("每个主题请使用 1 至 40 个纯文本字符") }
            if !labels.contains(label) { labels.append(label) }
        }
        guard labels.count <= 5 else { throw Failure("最多可订阅 5 个主题") }
        return labels.isEmpty ? ["AI", "开发工具", "系统工程"] : labels
    }

    private static func plain(_ value: String, max: Int) -> Bool {
        guard !value.isEmpty, value.count <= max, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              value.range(of: #"[<>]|\p{Zl}|\p{Zp}|https?://|www\."#, options: [.regularExpression, .caseInsensitive]) == nil
        else { return false }
        return true
    }

    private func validate(_ c: Candidate, against request: Request, now: Date) -> (item: Candidate, published: Date)? {
        guard c.language == request.language, request.topics.contains(c.topic), Self.plain(c.topic, max: 40),
              (0.8...1).contains(c.relevance), Self.plain(c.title, max: 120), Self.plain(c.source, max: 80),
              Self.plain(c.text, max: 1_200), c.url.utf8.count <= 2_048,
              let parts = URLComponents(string: c.url, encodingInvalidCharacters: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, host.contains("."),
              parts.user == nil, parts.password == nil, parts.url != nil,
              c.publishedAt.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$"#,
                                  options: .regularExpression) != nil else { return nil }
        let iso = ISO8601DateFormatter()
        if c.publishedAt.contains(".") { iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
        guard let published = iso.date(from: c.publishedAt),
              (0.0...172_800.0).contains(now.timeIntervalSince(published)) else { return nil }
        switch c.language {
        case "en":
            let words = c.text.split(separator: " ").filter { $0.contains(where: \.isLetter) }
            guard (40...120).contains(words.count), c.text.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        case "zh":
            let han = c.text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }
            guard (80...200).contains(c.text.count), han.count >= 40,
                  c.text.unicodeScalars.allSatisfy({ scalar in
                      let v = scalar.value
                      return (32...126).contains(v) || (0x3400...0x9FFF).contains(v)
                          || (0x3000...0x303F).contains(v) || (0xFF01...0xFF60).contains(v)
                          || "“”‘’—…·".unicodeScalars.contains(scalar)
                  }) else { return nil }
        default: return nil
        }
        return (c, published)
    }

    private func keys(for c: Candidate) -> [String] {
        func fold(_ text: String) -> String {
            text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var parts = URLComponents(string: c.url)
        let lowerHost = parts?.host?.lowercased()
        parts?.host = lowerHost
        parts?.scheme = "https"
        parts?.fragment = nil
        if parts?.port == 443 { parts?.port = nil }
        let query = parts?.queryItems?.filter { !$0.name.lowercased().hasPrefix("utm_") }
        parts?.queryItems = query?.isEmpty == true ? nil : query
        return ["url:" + (parts?.string ?? c.url), "title:" + fold(c.title), "text:" + fold(c.text)]
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: file, options: .atomic)
    }

    private func read<T: Decodable>(_ type: T.Type, from file: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              size <= 131_072 else { throw Failure("每日素材文件须为 128 KiB 以内的常规文件") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 131_073), data.count <= 131_072,
              let decoded = try? JSONDecoder().decode(type, from: data) else {
            throw Failure("无法解析 \(file.lastPathComponent)，请检查每日素材协议")
        }
        return decoded
    }
}
