import AppKit
import KeyboardKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// One retained practice tab. Inactive tabs stop counting time and relinquish keyboard focus.
struct TypingStudioView: NSViewRepresentable {
    let isActive: Bool
    let setTypingFocus: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        controller.add(context.coordinator, name: "typing")
        let boot = TypingStorage.bootstrapScript()
        controller.addUserScript(WKUserScript(source: boot, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = false
        view.uiDelegate = context.coordinator
        context.coordinator.view = view
        context.coordinator.isActive = isActive
        context.coordinator.setTypingFocus = setTypingFocus
        if let index = Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Typing") {
            context.coordinator.index = index.standardizedFileURL
            view.navigationDelegate = context.coordinator
            view.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        } else {
            view.loadHTMLString("<p>未找到打字练习资源，请重新构建 Luthier。</p>", baseURL: nil)
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.setTypingFocus = setTypingFocus
        guard coordinator.isActive != isActive else { return }
        coordinator.isActive = isActive
        if !isActive, let responder = view.window?.firstResponder as? NSView,
           responder === view || responder.isDescendant(of: view) {
            view.window?.makeFirstResponder(nil)
        }
        view.isHidden = !isActive
        coordinator.syncActivity()
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "typing")
        coordinator.discovery?.cancel()
        coordinator.inputSource.restore()
        coordinator.keyboard.stop()
        NotificationCenter.default.removeObserver(coordinator)
        view.uiDelegate = nil
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
        weak var view: WKWebView?
        var index: URL?
        var isActive = false
        var setTypingFocus: ((Bool) -> Void)?
        var discovery: Task<Void, Never>?
        private var ready = false
        let inputSource = TypingInputSource()
        let keyboard = TypingKeyboardMonitor()
        private var keyboardWatching = false
        private var language = ""

        private var canWatchKeyboard: Bool {
            isActive && ready && keyboardWatching && NSApp.isActive &&
                view?.window?.isKeyWindow == true
        }

        private func syncKeyboard() {
            if canWatchKeyboard { keyboard.start() }
            else { keyboard.stop() }
        }

        private var lastInputHint: String?

        private func syncInputSource() {
            guard isActive, ready, !language.isEmpty, NSApp.isActive, view?.window?.isKeyWindow == true else {
                inputSource.restore()
                return
            }
            let hint = inputSource.activate(language)
            if let hint, hint != lastInputHint { send("typingError", hint) }
            lastInputHint = hint
        }

        @objc private func inputWindowChanged(_ note: Notification) {
            if note.name == NSWindow.didResignKeyNotification || note.name == NSApplication.didResignActiveNotification {
                inputSource.restore()
                keyboard.stop()
            } else {
                syncInputSource()
                syncKeyboard()
            }
        }

        func syncActivity() {
            guard ready else { return }
            if !isActive {
                language = ""
                keyboardWatching = false
                keyboard.stop()
                inputSource.restore()
                discovery?.cancel()
            }
            send("typingActive", isActive)
            if isActive {
                Task { @MainActor [weak self] in
                    guard let self, self.isActive, let view = self.view, !view.isHidden else { return }
                    view.window?.makeFirstResponder(view)
                    self.syncInputSource()
                }
            }
        }

        private var sources = Set<String>()

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let index, action.targetFrame?.isMainFrame == true,
                  action.request.url?.standardizedFileURL == index else { return .cancel }
            return .allow
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let index, view?.url?.standardizedFileURL == index,
                  message.webView === view, let body = message.body as? [String: String],
                  let action = body["action"], let value = body["value"] else { return }
            let service = TypingBriefService.shared
            do {
                switch action {
                case "ready":
                    ready = true
                    observeWindow()
                    keyboard.onChange = { [weak self] value in self?.send("typingKeyboard", value) }
                    send("typingPrompt", TypingProvider.defaultPrompt)
                    syncActivity()
                    syncKeyboard()
                    service.client = self
                    service.poll()
                case "inputSource":
                    guard isActive, ["en", "zh", ""].contains(value) else { return }
                    language = value
                    syncInputSource()
                case "keyboardWatch":
                    guard ["true", "false"].contains(value) else { return }
                    keyboardWatching = isActive && value == "true"
                    syncKeyboard()
                case "keyboardPermission":
                    if canWatchKeyboard { keyboard.requestPermission() }
                case "focus":
                    if isActive { setTypingFocus?(value == "true") }
                case "fullscreen":
                    view?.window?.toggleFullScreen(nil)
                case "folder":
                    try TypingStorage.create(service.directory)
                    NSWorkspace.shared.open(service.directory)
                case "source":
                    guard sources.contains(value), let url = URL(string: value), url.scheme == "https" else { return }
                    NSWorkspace.shared.open(url)
                case "export":
                    saveExport(value)
                case "configure":
                    if isActive { service.configure(from: Data(value.utf8)) }
                    else { send("typingSaved", ["error": "已离开打字练习，请重新保存。"]) }
                case "keyInfo":
                    if isActive { try keyInfo(Data(value.utf8)) }
                case "discover":
                    if isActive { try discover(Data(value.utf8)) }
                case "prefs", "records", "custom":
                    try TypingStorage.save(action, json: value)
                default:
                    break
                }
            } catch {
                send("typingError", "写入失败，请检查本地存储空间并导出备份。")
            }
        }

        private struct KeyRequest: Decodable, Sendable {
            let ticket: Int
            let modelURL, searchURL: String
        }

        private struct KeyState: Encodable, Sendable {
            let ticket: Int
            let model, search: Bool
        }

        private struct ModelRequest: Decodable, Sendable {
            let ticket: Int
            let modelURL, key: String
        }

        private struct ModelList: Encodable {
            let ticket: Int
            let ids: [String]
            let error: String?
        }

        private func keyInfo(_ data: Data) throws {
            let request = try JSONDecoder().decode(KeyRequest.self, from: data)
            Task { [weak self] in
                let state = await Task.detached(priority: .userInitiated) {
                    KeyState(ticket: request.ticket,
                             model: TypingProvider.hasKey(.model, url: request.modelURL),
                             search: TypingProvider.hasKey(.search, url: request.searchURL))
                }.value
                self?.send("typingKeys", state)
            }
        }

        private func discover(_ data: Data) throws {
            let request = try JSONDecoder().decode(ModelRequest.self, from: data)
            discovery?.cancel()
            discovery = Task { [weak self] in
                let reply: ModelList
                do {
                    let ids = try await TypingProvider().models(modelURL: request.modelURL, key: request.key)
                    reply = ModelList(ticket: request.ticket, ids: ids, error: nil)
                } catch {
                    let reason = (error as? TypingProvider.Failure)?.errorDescription ?? "模型发现失败，请检查服务配置。"
                    reply = ModelList(ticket: request.ticket, ids: [], error: reason)
                }
                if !Task.isCancelled { self?.send("typingModels", reply) }
            }
        }

        private func observeWindow() {
            NotificationCenter.default.removeObserver(self)
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(inputWindowChanged(_:)),
                                                       name: name, object: view?.window)
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(inputWindowChanged(_:)),
                                                       name: name, object: NSApp)
            }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(fullscreenChanged(_:)),
                                                       name: name, object: view?.window)
            }
            send("typingFullscreen", view?.window?.styleMask.contains(.fullScreen) == true)
        }

        @objc private func fullscreenChanged(_ notification: Notification) {
            send("typingFullscreen", notification.name == NSWindow.didEnterFullScreenNotification)
        }

        func present(_ result: DailyBrief.Result) {
            sources = Set(result.items.map(\.url))
            send("typingDaily", result)
        }

        func send<T: Encodable>(_ name: String, _ value: T) {
            guard let data = try? JSONEncoder().encode(value) else { return }
            let encoded = data.base64EncodedString()
            // Only internal function names are passed. Never interpolate untrusted text as JS.
            view?.evaluateJavaScript("window.\(name)(window.decodeTyping('\(encoded)'))", completionHandler: nil)
        }

        private func saveExport(_ json: String) {
            guard let window = view?.window else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Luthier-Lessons.json"
            panel.allowedContentTypes = [.json]
            panel.beginSheetModal(for: window) { [weak self] result in
                guard result == .OK, let url = panel.url else { return }
                do { try Data(json.utf8).write(to: url, options: .atomic) }
                catch { self?.send("typingError", "导出失败，请检查目标位置。") }
            }
        }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
            guard let window = webView.window, let index, webView.url?.standardizedFileURL == index,
                  frame.isMainFrame else { completionHandler(nil); return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.beginSheetModal(for: window) { result in
                completionHandler(result == .OK ? panel.urls : nil)
            }
        }
    }
}

@MainActor
enum TypingStorage {
    static let root = TemplateRegistry.applicationSupport.appendingPathComponent("Typing", isDirectory: true)
    private static let names = ["prefs", "records", "custom", "daily"]

    static func create(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    static func read(_ key: String) -> Data? {
        guard names.contains(key) else { return nil }
        return try? Data(contentsOf: root.appendingPathComponent(key + ".json"))
    }

    static func save(_ key: String, json: String) throws {
        guard names.contains(key) else { return }
        let data = Data(json.utf8)
        _ = try JSONSerialization.jsonObject(with: data)
        try create(root)
        try data.write(to: root.appendingPathComponent(key + ".json"), options: .atomic)
    }

    static func bootstrapScript() -> String {
        var data = [String: Any]()
        for name in names {
            guard let raw = read(name), let object = try? JSONSerialization.jsonObject(with: raw) else { continue }
            data[name] = object
        }
        let bytes = (try? JSONSerialization.data(withJSONObject: data)) ?? Data("{}".utf8)
        return """
        window.decodeTyping = value => JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(value), c => c.charCodeAt(0))));
        window.initialTyping = window.decodeTyping('\(bytes.base64EncodedString())');
        """
    }
}
