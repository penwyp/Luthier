import AppKit
import Darwin
import Carbon
import KeyboardKit
import LightingEngine
import MacRemap
import SwiftUI

@main
struct LuthierApplication: App {
    @NSApplicationDelegateAdaptor(StudioLifecycle.self) private var lifecycle
    private var studio: StudioModel { lifecycle.studio }
    @Environment(\.openWindow) private var openWindow
    @AppStorage("luthier.menuBattery") private var menuBattery = true
    @State private var page: StudioPage = .lighting

    init() {
        if CommandLine.arguments.contains("--apply-update") {
            exit(SelfUpdateApplier.run(arguments: CommandLine.arguments))
        }
        if CommandLine.arguments.contains("--relaunch") {
            exit(SelfUpdateApplier.runRelaunch(arguments: CommandLine.arguments))
        }
        if CommandLine.arguments.contains("--check-permissions") {
            print("Accessibility=\(accessibilityTrusted()) ListenEvent=\(inputMonitoringTrusted()) PostEvent=\(CGPreflightPostEventAccess())")
            exit(0)
        }
    }

    var body: some Scene {
        workspace
        MenuBarExtra {
            MenuBarQuickSwitcher(studio: studio) {
                lifecycle.showStudio(from: "menuBar", using: openWindow)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: (studio.isRotating || studio.matrixRotating || studio.lightingRotating) ? "repeat" : "keyboard")
                if menuBattery, let battery = studio.status.battery { Text("\(battery.percent)%") }
            }
            .accessibilityLabel("Luthier · \(studio.connectionTitle)")
        }
        .menuBarExtraStyle(.window)
    }

    private var workspace: some Scene {
        Window("Luthier", id: "studio") {
            StudioWindow(lifecycle: lifecycle, studio: studio, page: $page)
                .frame(minWidth: 1110, minHeight: 660)
        }
        .defaultSize(width: 1330, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    lifecycle.showStudio(from: "updates", using: openWindow)
                    studio.showingUpdateSheet = true
                    Task { await studio.updater.checkForUpdates(manual: true) }
                }
                .disabled(studio.onboarding.isPresented)
                Button("权限与初始化向导…") {
                    lifecycle.showStudio(from: "permissions", using: openWindow)
                    studio.onboarding.presentWizard()
                }
                .disabled(studio.showingUpdateSheet)
            }
            CommandGroup(after: .newItem) {
                Button(StudioPage.typing.rawValue) {
                    page = .typing
                    lifecycle.showStudio(from: "typing", using: openWindow)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button(studio.interruptedSlots.isEmpty ? "保存到键盘" : studio.saveTitle) {
                    studio.saveOrRecover(using: openWindow)
                }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(page == .typing || (!studio.isBoardDirty && studio.interruptedSlots.isEmpty))
            }
        }
    }
}

enum DockVisibility: String, CaseIterable {
    case window = "主窗口打开时", always = "始终显示", never = "始终隐藏"
}

@MainActor
final class StudioLifecycle: NSObject, NSApplicationDelegate {
    private static weak var shared: StudioLifecycle?
    let studio = StudioModel(demoKeymapDirectory: TemplateRegistry.applicationSupport
        .appendingPathComponent("DemoKeymaps", isDirectory: true))
    private var signals: [any DispatchSourceSignal] = []
    private var terminating = false
    var startInBackground = UserDefaults.standard.bool(forKey: "luthier.startInBackground")
    var evaluatedOnboarding = false
    var windowOpen = false { didSet { updateDock() } }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    weak var studioWindow: NSWindow?
    var openStudioWindow: OpenWindowAction?

    func logWindow(_ event: String, _ fields: [String: String] = [:]) {
        let window = studioWindow
        var state = fields
        state["pid"] = String(ProcessInfo.processInfo.processIdentifier)
        state["active"] = String(NSApp.isActive)
        state["hidden"] = String(NSApp.isHidden)
        state["policy"] = NSApp.activationPolicy() == .regular ? "regular" : "accessory"
        state["windowOpen"] = String(windowOpen)
        if let window {
            state["window"] = String(window.windowNumber)
            state["visible"] = String(window.isVisible)
            state["key"] = String(window.isKeyWindow)
            state["miniaturized"] = String(window.isMiniaturized)
            state["onActiveSpace"] = String(window.isOnActiveSpace)
            state["occluded"] = String(!window.occlusionState.contains(.visible))
            state["frame"] = NSStringFromRect(window.frame)
            state["onScreen"] = String(NSScreen.screens.contains { $0.frame.intersects(window.frame) })
        }
        StudioLogger.shared.log("window." + event, state)
    }

    @objc private func appStateChanged(_ notification: Notification) {
        logWindow("appState", ["reason": notification.name.rawValue])
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        logWindow("reopen", ["hasVisibleWindows": String(flag)])
        guard !terminating, let openStudioWindow else { return true }
        showStudio(from: "reopen", using: openStudioWindow)
        return false
    }

    func showStudio(from source: String, using openWindow: OpenWindowAction) {
        let request = ["source": source, "request": UUID().uuidString]
        logWindow("requested", request)
        NSApp.unhide(nil)
        if let window = studioWindow, windowOpen {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "studio")
        }
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self else { return }
            let window = self.studioWindow
            let shown = window?.isVisible == true && window?.isMiniaturized == false
                && window?.isOnActiveSpace == true && window?.occlusionState.contains(.visible) == true
                && !NSApp.isHidden && NSApp.isActive
            self.logWindow(shown ? "shown" : "showUnconfirmed", request)
        }
    }

    func updateDock() {
        let visible = studio.dockVisibility == .always || (studio.dockVisibility == .window && windowOpen)
        let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            let changed = NSApp.setActivationPolicy(policy)
            logWindow("dock", ["requestedVisible": String(visible), "success": String(changed)])
        }
    }

    // terminateLater runs a nested AppKit loop. Enter it outside the main dispatch
    // queue so prepareToQuit can still resume on the main actor.
    static func requestQuit() {
        quitAfterDismissingSheets(until: .now + .seconds(2))
    }

    private static func quitAfterDismissingSheets(until deadline: ContinuousClock.Instant) {
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                guard shared?.terminating != true else { return }
                if let studio = shared?.studio {
                    studio.onboarding.isPresented = false
                    studio.showingUpdateSheet = false
                    studio.showingIconPicker = false
                }
                var hadSheets = false
                let windows = NSApp.windows
                for window in windows {
                    // A SwiftUI sheet can report its parent before attachedSheet is populated.
                    guard let sheet = window.attachedSheet ?? windows.first(where: { $0.sheetParent === window }) else { continue }
                    hadSheets = true
                    window.endSheet(sheet)
                    sheet.orderOut(nil)
                }
                // AppKit may detach a sheet asynchronously. Allow its run loop to advance.
                if hadSheets && ContinuousClock.now < deadline {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        quitAfterDismissingSheets(until: deadline)
                    }
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(appStateChanged(_:)), name: name, object: nil)
        }
        updateDock()
        if let image = studio.appIcon.image { NSApp.applicationIconImage = image }
        let bundle = Bundle.main
        StudioLogger.shared.log("app.launched", [
            "executable": bundle.executableURL?.path ?? CommandLine.arguments[0],
            "version": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "pid": String(ProcessInfo.processInfo.processIdentifier),
            "axTrusted": String(accessibilityTrusted()), "listenAccess": String(inputMonitoringTrusted()),
            "postAccess": String(CGPreflightPostEventAccess()),
            "debugEvents": String(StudioLogger.debugEvents)
        ])
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { Self.requestQuit() }
            source.resume()
            signals.append(source)
        }
        TypingBriefService.shared.start()
        Task { await studio.start() }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await studio.updater.checkIfDue(demo: studio.demo || CommandLine.arguments.contains("--demo"))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateCancel }
        terminating = true
        Task {
            await studio.prepareToQuit()
            StudioLogger.shared.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private enum StudioPage: String {
    case lighting = "动画与灯光"
    case keymap = "键位与 Mac 增强"
    case typing = "打字练习"
}

enum KeyEventPolicy {
    @MainActor static func isEditingText(_ responder: NSResponder?) -> Bool {
        responder is NSText || responder is NSTextField || responder is NSSearchField
    }

    @MainActor static func shouldSwallowForLivePreview(_ event: NSEvent, studio: StudioModel) -> Bool {
        shouldSwallowForLivePreview(
            keyCode: event.keyCode, modifiers: event.modifierFlags,
            isEditingText: isEditingText(event.window?.firstResponder),
            recording: studio.recording, frameEditorActive: studio.isFrameEditorActive,
            spectrum: studio.isSpectrumActive, interaction: studio.isInteractionActive,
            testingInput: studio.testingInput, preview: studio.shouldSwallowPreviewKeys,
            keymapActive: studio.isKeymapWorkspaceActive
        )
    }

    static func shouldSwallowForLivePreview(
        keyCode: UInt16 = 0,
        modifiers: NSEvent.ModifierFlags, isEditingText: Bool, recording: Bool,
        frameEditorActive: Bool, spectrum: Bool, interaction: Bool, testingInput: Bool, preview: Bool,
        keymapActive: Bool = false
    ) -> Bool {
        guard !isEditingText, !recording, !frameEditorActive, Int(keyCode) != kVK_Escape,
              modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
        if testingInput { return true }
        return Int(keyCode) != kVK_Tab && (keymapActive || spectrum || interaction || preview)
    }
}

private struct WindowVisibilityObserver: NSViewRepresentable {
    let studio: StudioModel
    let lifecycle: StudioLifecycle

    final class Host: NSView {
        weak var studio: StudioModel?
        weak var lifecycle: StudioLifecycle?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                lifecycle?.studioWindow = window
                lifecycle?.logWindow("attached")
                center.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: window)
                center.addObserver(self, selector: #selector(windowOpened), name: NSWindow.didBecomeKeyNotification, object: window)
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification] {
                    center.addObserver(self, selector: #selector(updateVisibility(_:)), name: name, object: window)
                }
                for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                             NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    center.addObserver(self, selector: #selector(updateVisibility(_:)), name: name, object: NSApp)
                }
            }
            // Wait for AppKit to finish attaching the view before publishing initial state.
            Task { @MainActor [weak self] in self?.updateVisibility() }
        }

        @objc private func windowClosed() {
            lifecycle?.logWindow("willClose")
            lifecycle?.windowOpen = false
            studio?.isWindowVisible = false
        }

        @objc private func windowOpened() {
            lifecycle?.windowOpen = true
            lifecycle?.logWindow("becameKey")
        }

        @objc private func updateVisibility(_ notification: Notification? = nil) {
            guard let studio else { return }
            if let notification, notification.object is NSWindow {
                lifecycle?.logWindow("visibility", ["reason": notification.name.rawValue])
            }
            studio.isAppActive = NSApp.isActive
            studio.isWindowVisible = !NSApp.isHidden && window?.isMiniaturized == false
                && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.studio = studio
        view.lifecycle = lifecycle
        return view
    }

    func updateNSView(_ view: Host, context: Context) {}
}

private struct StudioWindow: View {
    let lifecycle: StudioLifecycle
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Bindable var studio: StudioModel
    @Binding var page: StudioPage
    @State private var hasOpenedTyping = false
    @State private var typingFocus = false
    @State private var showingOledAssets = false
    @State private var settings = false
    @State private var pickingDevice = false
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument: LocalStudioDocument?

    private var oledAssetSpec: DisplaySpec? {
        guard showingOledAssets else { return nil }
        return studio.template?.oled
    }

    private var workspace: some View {
        let display = oledAssetSpec
        return ZStack {
            studioContent
                .environment(\.studioWorkspaceVisible, display == nil)
                .opacity(display == nil ? 1 : 0)
                .allowsHitTesting(display == nil)
                .accessibilityHidden(display != nil)
                .disabled(display != nil)
            if let display {
                OledAssetWorkspace(studio: studio, spec: display, onEditAsset: openOledEditor) {
                    showingOledAssets = false
                }
                .id(studio.selection)
            }
        }
        .onChange(of: studio.selection) { showingOledAssets = false }
        .onChange(of: studio.template?.id) { showingOledAssets = false }
    }

    var body: some View {
        @Bindable var onboarding = studio.onboarding
        workspace
        .background { studio.theme.background.ignoresSafeArea() }
        .background { WindowVisibilityObserver(studio: studio, lifecycle: lifecycle) }
        .onAppear {
            lifecycle.openStudioWindow = openWindow
            if !lifecycle.evaluatedOnboarding {
                lifecycle.evaluatedOnboarding = true
                onboarding.evaluateOnLaunch(demo: studio.demo, isRunningTests: AppBuildInfo.isRunningTests)
            }
            if lifecycle.startInBackground && !onboarding.isPresented {
                lifecycle.logWindow("backgroundLaunch")
                Task { @MainActor in dismiss() }
            } else {
                lifecycle.windowOpen = true
                if onboarding.isPresented { NSApp.activate(ignoringOtherApps: true) }
            }
            lifecycle.startInBackground = false
        }
        .onChange(of: studio.dockVisibility) { lifecycle.updateDock() }
        .onChange(of: studio.openOledWorkspace, initial: true) { _, opened in
            if opened {
                showingOledAssets = false
                page = .lighting
            }
        }
        .onChange(of: studio.openOledAssetManager, initial: true) { _, requested in
            guard requested else { return }
            showingOledAssets = studio.consumeOledAssetManagerRequest()
            if showingOledAssets { page = .lighting }
        }
        .onChange(of: page, initial: true) { _, current in
            studio.isKeymapWorkspaceActive = current == .keymap
            if current == .typing {
                showingOledAssets = false
                settings = false
                pickingDevice = false
            }
        }
        .background {
            WindowKeyMonitor(includeChildWindows: true) { event in
                // Neither typing nor asset editing should feed the live-preview key filter.
                guard page != .typing, oledAssetSpec == nil else { return false }
                // The demo popover needs to inspect the key before applying the same policy.
                guard !(studio.demo && studio.testingInput) else { return false }
                return KeyEventPolicy.shouldSwallowForLivePreview(event, studio: studio)
            }
        }
        .environment(\.studioTheme, studio.theme)
        .preferredColorScheme(studio.theme.scheme)
        .tint(studio.theme.accent)
        .alert("操作未完成", isPresented: Binding(get: { studio.errorMessage != nil }, set: {
            if !$0 { studio.errorMessage = nil }
        })) {
            if studio.device == nil { Button("重新发现设备") { studio.reload() } }
            Button("好", role: .cancel) { studio.errorMessage = nil }
        } message: { Text(studio.errorMessage ?? "") }
        .sheet(isPresented: $onboarding.isPresented) {
            OnboardingWizardView(studio: studio)
                .environment(\.studioTheme, studio.theme)
                .preferredColorScheme(studio.theme.scheme)
        }
        .sheet(isPresented: $studio.showingUpdateSheet) {
            UpdateSheet(updater: studio.updater)
                .environment(\.studioTheme, studio.theme)
                .preferredColorScheme(studio.theme.scheme)
        }
        .sheet(isPresented: $studio.showingIconPicker) {
            AppIconPicker(studio: studio)
                .environment(\.studioTheme, studio.theme)
                .preferredColorScheme(studio.theme.scheme)
        }
        .modifier(ProfileSwitchDialog(studio: studio))
        .modifier(OledMediaImportSheets(studio: studio))
        .onChange(of: studio.localFileAction) {
            guard let action = studio.localFileAction else { return }
            studio.localFileAction = nil
            settings = false
            switch action {
            case .importConfig: importing = true
            case .exportConfig:
                exportDocument = studio.exportConfig()
                exporting = true
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case let .success(url): studio.importConfig(url)
            case let .failure(error): studio.present(error)
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json,
                      defaultFilename: "Luthier") { result in
            switch result {
            case .success: studio.message = "本机配置已导出"
            case let .failure(error): studio.present(error)
            }
        }
    }

    private func openOledEditor(_ assetID: String) {
        guard let spec = studio.template?.oled else { return }
        studio.previewOledAsset(assetID)
        showingOledAssets = false
        page = .lighting
        studio.openOledWorkspace = true
        studio.showOledProEditor = spec.kind != .dotMatrix
    }

    private var studioContent: some View {
        let typing = page == .typing
        return VStack(spacing: 0) {
            if typing && typingFocus {
                // Keep the hidden-title-bar window draggable and clear of the traffic lights.
                TypingDragSurface().frame(height: 28)
            } else {
                header
            }
            ZStack {
                if !typing { deviceWorkspace }
                // Lazily keep one practice session across tab changes. No device is required.
                if typing || hasOpenedTyping {
                    TypingStudioView(isActive: typing, setTypingFocus: { typingFocus = $0 })
                        .onAppear { hasOpenedTyping = true }
                        .opacity(typing ? 1 : 0)
                        .allowsHitTesting(typing)
                        .accessibilityHidden(!typing)
                        .disabled(!typing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) { if !typing { notice } }
    }

    @ViewBuilder
    private var deviceWorkspace: some View {
        if studio.template != nil {
            if page == .lighting {
                LightingWorkspace(studio: studio, onOpenOledAssets: studio.requestOledAssetManager)
            } else {
                KeymapWorkspace(studio: studio) {
                    studio.openOledWorkspace = true
                    page = .lighting
                }
            }
        } else {
            ContentUnavailableView {
                Label(studio.waitingForReceiver ? "等待键盘连接" : studio.reconnecting ? "正在查找键盘" : "未连接键盘",
                      systemImage: "keyboard")
            } description: {
                if let name = studio.waitingKeyboardName {
                    Text("已检测到 USB 接收器。唤醒「\(name)」后会自动重连，也可以从左上角选择其他键盘。")
                } else {
                    Text("连接键盘后会自动发现设备。")
                }
            } actions: {
                StudioChip(title: "重新发现键盘", icon: "arrow.clockwise") { studio.reload() }
                    .disabled(studio.reconnecting)
                StudioChip(title: "打开演示模式", icon: "play.circle", selected: true) { studio.setDemo(true) }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(showConnection: true)
            headerRow(showConnection: false)
        }
    }

    private func headerRow(showConnection: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                devicePicker(showConnection: showConnection)
                StudioChip(title: "", icon: "gearshape") { settings.toggle() }
                    .accessibilityLabel("设备设置")
                    .popover(isPresented: $settings, arrowEdge: .bottom) { DeviceSettingsPopover(studio: studio) }
            }
            .padding(.leading, 9).padding(.trailing, 3).padding(.vertical, 3)
            .background(studio.theme.surface.opacity(0.8), in: Capsule())
            .overlay { Capsule().strokeBorder(studio.theme.line) }
            if let update = studio.updater.availableUpdate {
                StudioChip(title: "更新 \(update.tagName)", selected: true, compact: true) {
                    studio.showingUpdateSheet = true
                }.frame(maxWidth: 115)
            }

            Spacer(minLength: 0)
            HStack(spacing: 4) {
                StudioChip(title: StudioPage.lighting.rawValue, icon: "sparkles", selected: page == .lighting) { page = .lighting }
                StudioChip(title: StudioPage.keymap.rawValue, icon: "command", selected: page == .keymap) { page = .keymap }
                StudioChip(title: StudioPage.typing.rawValue, icon: "keyboard", selected: page == .typing) { page = .typing }
                    .help("打字练习 ⇧⌘T")
            }
            .fixedSize()
            Spacer(minLength: 0)

            HStack(spacing: 12) {
                ProfilePills(studio: studio)
                BoardSaveButton(studio: studio)
            }
            .opacity(page == .typing ? 0 : 1)
            .allowsHitTesting(page != .typing)
            .accessibilityHidden(page == .typing)
            .disabled(page == .typing)
            StudioChip(title: "", icon: studio.theme.isDark ? "moon" : "sun.max") {
                studio.theme = studio.theme.isDark ? .sakuraCream : .obsidianPro
            }
            .help("切换到\(studio.theme.isDark ? "甜美" : "暗黑")主题")
            .accessibilityLabel("切换主题")
        }
        .font(.caption)
        .padding(.leading, 78)
        .padding(.trailing, 14)
        .padding(.vertical, 9)
        .background(.bar)
        .overlay(alignment: .bottom) { studio.theme.line.frame(height: 1) }
    }

    private func devicePicker(showConnection: Bool) -> some View {
        Button { pickingDevice.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(studio.device == nil ? studio.theme.muted : studio.demo ? studio.theme.accent : Color.green)
                    .frame(width: 6, height: 6)
                Text(studio.template?.model ?? studio.waitingKeyboardName ?? "选择键盘")
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .frame(minWidth: 70, idealWidth: 133, maxWidth: 158, alignment: .leading)
                if showConnection { Text(studio.connectionTitle).foregroundStyle(studio.theme.muted).lineLimit(1).fixedSize() }
                BatteryLabel(battery: studio.status.battery)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(studio.theme.muted)
            }
            .foregroundStyle(studio.theme.text)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $pickingDevice, arrowEdge: .bottom) { DevicePickerPopover(studio: studio) }
        .accessibilityLabel(studio.demo ? "演示键盘模板" : "键盘设备")
    }

    private var notice: some View {
        let message = studio.message ?? (studio.hardwareActivity == .restoringLighting ? studio.hardwareActivity.notice : nil)
        return Group {
            if let message {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(studio.theme.accent)
                    Text(message).lineLimit(2)
                    if studio.message != nil {
                        Button("关闭提示", systemImage: "xmark") { studio.message = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                .font(.callout)
                .padding(11)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(studio.theme.line) }
                .padding(.bottom, 18)
                .task(id: studio.message) {
                    guard let current = studio.message else { return }
                    do { try await Task.sleep(for: .seconds(4)) }
                    catch { return }
                    if studio.message == current { studio.message = nil }
                }
            }
        }
    }
}

private struct TypingDragSurface: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

struct ProfilePills: View {
    let studio: StudioModel

    var body: some View {
        if studio.capability((any ProfileSwitching).self) != nil, let template = studio.template {
            HStack(spacing: 3) {
                ForEach(1...max(1, template.capabilities.profileCount), id: \.self) { number in
                    StudioChip(title: "P\(number)", selected: studio.activeProfile == UInt8(number)) {
                        studio.selectProfile(UInt8(number))
                    }
                    .accessibilityLabel("板载配置 P\(number)")
                }
            }
            .fixedSize()
        }
    }
}

struct ProfileSwitchDialog: ViewModifier {
    let studio: StudioModel

    func body(content: Content) -> some View {
        let target = studio.pendingProfile
        content.confirmationDialog(studio.activeProfile.map { "P\($0) 有未保存的板载改动" } ?? "有未保存的板载改动",
                                   isPresented: Binding(get: { studio.pendingProfile != nil }, set: {
            if !$0 { studio.pendingProfile = nil }
        }), titleVisibility: .visible) {
            if let target {
                Button(studio.activeProfile.map { "保存当前 P\($0) 并切换" } ?? "保存并切换") {
                    studio.switchProfile(target, saving: true)
                }
                .disabled(!studio.interruptedSlots.isEmpty)
                Button("直接切换到 P\(target)") { studio.switchProfile(target, saving: false) }
            }
            Button("取消", role: .cancel) { studio.pendingProfile = nil }
        } message: {
            if !studio.interruptedSlots.isEmpty { Text("请先重传或重置中断的 OLED 槽位。") }
        }
    }
}

extension StudioModel {
    func saveOrRecover(using openWindow: OpenWindowAction) {
        guard !interruptedSlots.isEmpty else { saveKeyboard(); return }
        openOledWorkspace = true
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "studio")
    }
}

struct BoardSaveButton: View {
    let studio: StudioModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if studio.capability((any FlashCommit).self) != nil {
            StudioChip(title: studio.saveTitle,
                       icon: studio.interruptedSlots.isEmpty ? (studio.isBoardDirty ? "internaldrive" : "checkmark") : "exclamationmark.triangle",
                       emphasized: studio.isBoardDirty || !studio.interruptedSlots.isEmpty) {
                studio.saveOrRecover(using: openWindow)
            }
            .disabled(studio.interruptedSlots.isEmpty && (!studio.isBoardDirty || !studio.canWriteHardware))
            .help(studio.interruptedSlots.isEmpty ? "写入当前板载 Profile" : "打开屏幕工作区，重传或重置中断槽位")
        }
    }
}

struct BatteryLabel: View {
    let battery: BatteryInfo?

    var body: some View {
        if let battery {
            let icon = battery.charging ? "battery.100percent.bolt" :
                battery.percent < 25 ? "battery.25percent" : "battery.75percent"
            Label("\(battery.percent)%", systemImage: icon).font(.caption.monospacedDigit()).fixedSize()
        }
    }
}
