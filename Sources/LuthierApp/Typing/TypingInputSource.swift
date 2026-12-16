import Carbon
import Foundation

/// Temporarily select an enabled keyboard at lesson boundaries. No keystroke monitoring.
@MainActor
final class TypingInputSource {
    struct Source {
        let id: String
        let languages: [String]

        var language: String? {
            if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" { return "en" }
            let tags = languages.compactMap { $0.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first }
            // Some Chinese IMEs also advertise English, even in their Chinese input mode.
            if tags.contains("zh") || id.hasPrefix("com.apple.inputmethod.SCIM.")
                || id.hasPrefix("com.apple.inputmethod.TCIM.") { return "zh" }
            return tags.first == "en" ? "en" : nil
        }
    }

    struct Snapshot {
        let current: Source
        let enabled: [Source]
        let recentID: String?
        let select: @MainActor (String) -> Bool
    }

    private let read: @MainActor (String) -> Snapshot?
    private var session: (original: String, applied: String)?
    private var preferred: [String: String] = [:]

    init() { read = Self.systemSnapshot }
    init(read: @escaping @MainActor (String) -> Snapshot?) { self.read = read }

    func activate(_ language: String) -> String? {
        guard language == "zh" || language == "en" else { return nil }
        let label = language == "zh" ? "中文" : "英文"
        let hint = "请手动切换到\(label)输入法。"
        guard let state = read(language) else { return hint }
        let current = state.current
        if current.id != session?.applied {
            // A manual change becomes the new baseline, including across consecutive lessons.
            session = nil
            if let tag = current.language { preferred[tag] = current.id }
        }
        guard current.language != language else { return nil }

        let choices = state.enabled.filter { $0.language == language }.map(\.id)
        guard !choices.isEmpty else { return "请在系统设置中添加\(label)输入法。" }
        let priority = [preferred[language], state.recentID, "com.apple.keylayout.ABC"].compactMap { $0 }
        var tried = Set<String>()
        for id in priority + choices where choices.contains(id) && tried.insert(id).inserted {
            if state.select(id) {
                session = (session?.original ?? current.id, id)
                return nil
            }
        }
        return hint
    }

    func restore() {
        defer { session = nil }
        guard let session, let state = read("") else { return }
        guard state.current.id == session.applied else {
            if let tag = state.current.language { preferred[tag] = state.current.id }
            return
        }
        if session.original != session.applied, state.enabled.contains(where: { $0.id == session.original }) {
            _ = state.select(session.original)
        }
    }

    private static func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(value).takeUnretainedValue()
    }

    private static func describe(_ source: TISInputSource) -> Source? {
        guard let id = property(source, kTISPropertyInputSourceID) as? String else { return nil }
        return Source(id: id, languages: property(source, kTISPropertyInputSourceLanguages) as? [String] ?? [])
    }

    private static func systemSnapshot(_ language: String) -> Snapshot? {
        guard let active = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let current = describe(active),
              let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() else { return nil }
        var sources = [String: TISInputSource]()
        var enabled = [Source]()
        for index in 0..<CFArrayGetCount(list) {
            guard let pointer = CFArrayGetValueAtIndex(list, index) else { continue }
            let source = Unmanaged<TISInputSource>.fromOpaque(pointer).takeUnretainedValue()
            guard property(source, kTISPropertyInputSourceCategory) as? String == (kTISCategoryKeyboardInputSource as String),
                  property(source, kTISPropertyInputSourceIsSelectCapable) as? Bool == true,
                  let item = describe(source) else { continue }
            sources[item.id] = source
            enabled.append(item)
        }

        var recentID: String?
        if !language.isEmpty, let recent = TISCopyInputSourceForLanguage(language as CFString)?.takeRetainedValue() {
            recentID = describe(recent)?.id
        }
        return Snapshot(current: current, enabled: enabled, recentID: recentID) { [sources] id in
            guard let source = sources[id] else { return false }
            return TISSelectInputSource(source) == noErr
        }
    }
}
