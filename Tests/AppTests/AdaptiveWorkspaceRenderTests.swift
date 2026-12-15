import AppKit
import DriverSimulated
import KeyboardKit
import MacRemap
import OledStudio
import SwiftUI
import Testing
@testable import LuthierApp

@MainActor
struct AdaptiveWorkspaceRenderTests {
    @Test(.serialized, arguments: AppTheme.allCases)
    func nativeOLEDEvidencePilot(theme: AppTheme) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "NativeOLEDEvidence.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let template = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.id == "asus.rog.azoth-extreme-se.ansi"
        })
        let spec = try #require(template.oled)
        let device = try SimulatedDevice(template: template, uploadStepDelay: .zero)
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: root))
        studio.demo = true
        studio.theme = theme
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.choices = [choice]
        studio.selection = choice.id
        studio.assets = OledAssetRepository.builtIns
        defer {
            studio.stopMatrixRotation()
            studio.statusTask?.cancel()
        }
        let roles = try #require(studio.matrixSlots)
        let first = try #require(studio.displayAssets.first)
        let second = try #require(studio.displayAssets.dropFirst().first)
        let third = try #require(studio.displayAssets.dropFirst(2).first)
        let lunar = OledAssetPair(name: "月光", a: first.id, b: second.id)
        let rain = OledAssetPair(name: "雨声", a: second.id, b: third.id)
        let unused = OledAssetPair(name: "未加入 · 晨光", a: third.id, b: first.id)
        studio.oledAssetPairs = [lunar, rain, unused]

        // Native renders of the actual view with isolated fixture state; not input automation.
        try await check(OledTimedReplacement(studio: studio), theme, "pilot-01-empty-roster", 309, 280)
        studio.addToPairRotationQueue([lunar.id])
        try await check(OledTimedReplacement(studio: studio), theme, "pilot-02-one-candidate", 309, 320)
        let before = await device.snapshot()
        studio.runVisibleMatrixRotationPlan(timed: true)
        #expect(studio.matrixRotationTask == nil && !studio.matrixRotating)

        studio.matrixRotationDraft = .init(scope: .a, random: true, minutes: 15)
        studio.addToPairRotationQueue([rain.id])
        studio.matrixRotationDraft = .init(scope: .pair, random: false, minutes: 15)
        try await check(OledRotationRosterSheet(studio: studio), theme, "pilot-03-roster-editor", 450, 380)

        studio.runVisibleMatrixRotationPlan(timed: true)
        let deadline = ContinuousClock.now + .seconds(8)
        while studio.matrixRotating && studio.nextMatrixRotationDate == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(studio.visibleMatrixRotationPlan == .init(scope: .pair, random: false, minutes: 15))
        #expect(studio.nextMatrixRotationDate != nil)
        let after = await device.snapshot()
        #expect(after.oledSlots[roles.a]?.receipt == first.receipt)
        #expect(after.oledSlots[roles.b]?.receipt == second.receipt)
        #expect(before.flashSaves == after.flashSaves)
        try await check(OledTimedReplacement(studio: studio), theme, "pilot-04-running-inspector", 309, 320)
        try await check(OledRotationRosterSheet(studio: studio), theme, "pilot-05-running-sheet", 450, 350)
        try await check(LightingWorkspace(studio: studio, initialPage: .oled,
                                          onOpenOledAssets: studio.requestOledAssetManager),
                        theme, "pilot-06-running-window", 1110, 660)

        studio.stopMatrixRotation()
        // Fixture explicitly reproduces the acknowledged A / interrupted B split for visual review.
        studio.mirror?.interruptedOledSlots = [roles.b]
        studio.mirror?.interruptedOledReceipts[roles.b] = third.receipt
        studio.currentOledSyncSlotIDs = [roles.a, roles.b]
        studio.syncJob = .init(items: [
            .init(slotID: roles.a, assetID: first.id, assetName: first.name, state: .succeeded),
            .init(slotID: roles.b, assetID: third.id, assetName: third.name, state: .cancelled),
        ])
        try await check(OledAssetWorkspace(studio: studio, spec: spec, close: {}),
                        theme, "pilot-07-interrupted-manager", 1110, 660)
        try await check(OledSyncFooter(studio: studio), theme, "pilot-08-interrupted-footer", 344, 225)
        #expect(await device.snapshot().flashSaves == before.flashSaves)
    }

    @Test(.serialized, arguments: AppTheme.allCases)
    func quickSwitcher(theme: AppTheme) async throws {
        _ = NSApplication.shared
        let unused = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let template = try #require(TemplateRegistry(overrideDirectory: unused).load().templates.first {
            $0.id == "asus.rog.azoth-extreme-se.ansi"
        })
        let suite = "MenuRender.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: .init(directory: unused))
        studio.theme = theme
        let choice = StudioModel.DeviceChoice(id: UUID(), device: try SimulatedDevice(template: template))
        studio.choices = [choice]
        studio.selection = choice.id
        studio.status.activeProfile = 6
        studio.status.battery = .init(percent: 100, charging: true)
        studio.status.oledPage = 0
        let effect = try #require(studio.dynamicEffectDescriptors.first { $0.legacyKind == .starryNight })
        studio.effectReadback = studio.quickDynamicEffect(effect)
        studio.effectReadback?.brightness = 55
        studio.demo = true
        studio.mirror = .init(serial: "TEST")
        studio.mirror?.interruptedOledSlots = ["A"]
        let view = MenuBarQuickSwitcher(studio: studio)
        let size = NSHostingView(rootView: view).fittingSize
        #expect(size.width <= 380 && size.height <= 520)
        let bitmap = try await check(view, theme, "快捷面板", size.width, size.height, drawBackground: false)
        for x in [0, bitmap.pixelsWide - 1] {
            for y in [0, bitmap.pixelsHigh - 1] {
                #expect(bitmap.colorAt(x: x, y: y)?.alphaComponent == 0)
            }
        }
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                            backing: .buffered, defer: false)
        panel.backgroundColor = .white
        panel.isOpaque = true
        panel.contentView = NSHostingView(rootView: view)
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(!panel.isOpaque && panel.backgroundColor.alphaComponent == 0)
        #expect(panel.contentView?.layer?.masksToBounds == true)
        #expect(panel.contentView?.layer?.cornerRadius == 22)

        let asset = try #require(OledLibraryStore.builtIns.first)
        studio.assets = [asset]
        studio.assignAsset(asset.id, to: "A")
        try await check(OledSyncFooter(studio: studio), theme, "中断恢复", 344, 120)
        let spec = try #require(template.oled)
        studio.assets = OledAssetRepository.builtIns
        studio.rotation = .init(selected: true)
        try await check(OledInteractionControls(studio: studio, spec: spec, idle: "A", active: "B"),
                        theme, "自动轮播", 306, 216)
        try await check(OledMergeSheet(studio: studio, spec: spec), theme, "合并动画", 716, 460)
    }

    @Test(.serialized, arguments: AppTheme.allCases)
    func screenPlayback(theme: AppTheme) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "PlaybackRender.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults, library: .init(directory: root))
        studio.demo = true
        studio.theme = theme
        studio.assets = OledAssetRepository.builtIns + OledAssetRepository.dotMatrixBuiltIns
        let templates = try TemplateRegistry(overrideDirectory: root).load().templates
        for (id, title) in [("sim.qmk-8layer-mono", "单槽"), ("asus.rog.azoth-extreme.ansi", "OLED"),
                            ("vgn.v98pro-v4-1k.ansi", "点阵")] {
            let template = try #require(templates.first { $0.id == id })
            let choice = StudioModel.DeviceChoice(id: UUID(), device: try SimulatedDevice(template: template))
            studio.choices = [choice]
            studio.selection = choice.id
            let spec = try #require(template.oled)
            studio.oledPlaylist.assetIDs = studio.displayAssets.prefix(3).reversed().map(\.id)
            for asset in studio.displayAssets { _ = try await studio.posters.poster(asset, spec: spec) }
            try await check(OledPlaybackSection(studio: studio, spec: spec), theme, "屏幕播放-\(title)", 306, 296)
            try await check(OledPlaylistSheet(studio: studio, spec: spec), theme, "播放列表-\(title)", 708, 524)
        }
    }

    @Test(.serialized, arguments: AppTheme.allCases)
    func oledMatrixFitsMainWindowWithoutWriting(theme: AppTheme) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MatrixRender.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let template = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.id == "asus.rog.azoth-extreme-se.ansi"
        })
        let spec = try #require(template.oled)
        let device = try SimulatedDevice(template: template, uploadStepDelay: .zero)
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: root))
        studio.demo = true
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.choices = [choice]
        studio.selection = choice.id
        studio.assets = OledAssetRepository.builtIns
        defer { studio.statusTask?.cancel() }

        let before = await device.snapshot()
        let view = OledAssetWorkspace(studio: studio, spec: spec, close: {})
        try await check(view, theme, "OLED 矩阵空状态", 1110, 660)

        let a = try #require(studio.displayAssets.first)
        let b = try #require(studio.displayAssets.dropFirst().first)
        studio.oledAssetPairs = [
            .init(name: "夜间推进 · A/B", a: a.id, b: b.id),
            .init(name: "长名称与失效素材 · 允许重新配对", a: b.id, b: "missing"),
        ]
        studio.slotAssignments = ["A": a.id]
        try await check(view, theme, "OLED 矩阵", 1110, 660)
        try await check(view, theme, "OLED 矩阵宽视图", 1440, 810)
        try await check(LightingWorkspace(studio: studio, initialPage: .oled,
                                          onOpenOledAssets: studio.requestOledAssetManager),
                        theme, "OLED 工作区工具条入口", 1110, 660)
        let slots = try #require(studio.matrixSlots)
        studio.appendToPlaylist([a.id], slot: slots.a)
        studio.appendToPlaylist([b.id], slot: slots.b)
        try await check(OledQueueCards(studio: studio, spec: spec, standby: slots.a, trigger: slots.b),
                        theme, "待机与触发队列", 590, 88)
        studio.currentOledSyncSlotIDs = [slots.a, slots.b]
        studio.syncJob = .init(items: [
            .init(slotID: slots.a, assetID: a.id, assetName: a.name, state: .succeeded),
            .init(slotID: slots.b, assetID: b.id, assetName: b.name, state: .failed("模拟中断")),
        ])
        try await check(OledSyncProgressRows(studio: studio), theme, "同步分别报告两边结果", 304, 96)
        try await check(view, theme, "素材管理内共享同步回执", 1110, 660)
        studio.syncJob = nil
        studio.currentOledSyncSlotIDs = []
        let after = await device.snapshot()
        #expect(after.oledSlots == before.oledSlots)
        #expect(studio.slotAssignments == ["A": a.id])
        #expect(studio.matrixRotationTask == nil)
        #expect(after.flashSaves == before.flashSaves)
        #expect(OledAssetWorkspaceSection.available(hasPairSlots: studio.matrixSlots != nil) == [.pairs, .library])
        studio.requestOledAssetManager()
        #expect(studio.consumeOledAssetManagerRequest())
        #expect(!studio.consumeOledAssetManagerRequest())

        let single = try #require(TemplateRegistry(overrideDirectory: root).load().templates.first {
            $0.id == "sim.qmk-8layer-mono"
        })
        let singleChoice = StudioModel.DeviceChoice(id: UUID(), device: try SimulatedDevice(template: single))
        studio.choices = [singleChoice]
        studio.selection = singleChoice.id
        #expect(OledAssetWorkspaceSection.available(hasPairSlots: studio.matrixSlots != nil) == [.library])
        let singleSpec = try #require(single.oled)
        try await check(OledAssetWorkspace(studio: studio, spec: singleSpec, close: {}),
                        theme, "OLED 单槽素材库", 1110, 660)
        studio.requestOledAssetManager()
        studio.choices = []
        studio.selection = nil
        #expect(!studio.consumeOledAssetManagerRequest())
        studio.requestOledAssetManager()
        #expect(!studio.openOledAssetManager)
    }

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
        try await check(AppIconPicker(studio: studio), theme, "应用图标", 660, 560)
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

    @Test(.serialized, arguments: AppTheme.allCases)
    func v9ActionLibrary(theme: AppTheme) async throws {
        _ = NSApplication.shared
        let unused = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let template = try #require(TemplateRegistry(overrideDirectory: unused).load().templates.first {
            $0.id == "asus.rog.azoth-extreme.ansi"
        })
        let defaults = try #require(UserDefaults(suiteName: "TestLibrary.\(UUID())"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: unused))
        studio.demo = true
        studio.theme = theme
        let device = try SimulatedDevice(template: template)
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.choices = [choice]
        studio.selection = choice.id
        await studio.refreshStatus()
        let layout = template.layout
        let key = try #require(layout.keys.first { $0.id == "F1" })
        let actions: [MacAction] = [.system(.screenshotArea), .system(.lockScreen), .system(.spaceLeft),
                                    .keyboard(.backlightToggle), .keyboard(.nextLightingEffect)]
        for (index, action) in actions.enumerated() {
            let code = try #require(layout.keys.first { $0.id == "F\(index + 1)" }?.macKeyCode)
            studio.saveRule(input: .init(keyCode: code), action: action, scope: nil)
            #expect(KeymapWorkspace.functionRowLegend(for: action) == action.actionSymbol)
        }
        let workspace = KeymapWorkspace(studio: studio, initialKey: key.id)
        let result = try await check(workspace, theme, "keymap", 1536, 896)
        try await check(KeymapWorkspace(studio: studio, initialKey: "KeyA"), theme, "recorder", 1110, 640)
        let settings = try await check(KeymapWorkspace(studio: studio), theme, "settings", 1536, 896)
        try compareChassis(result, settings, width: 1536)
        for section in [ActionPickerPopover.Category.common, .hardware, .system, .keys] {
            let picker = ActionPickerPopover(studio: studio, layout: layout, key: key, canRestore: true,
                                             selected: actions.first, quick: section == .common, category: section) { _ in }
            try await check(picker, theme, "actions-\(section.rawValue)", 344, 410)
        }
        let picker = ActionPickerPopover(studio: studio, layout: layout, key: key) { _ in }
        for query in ["区域截屏", "screenshotArea", "⇧⌘4"] {
            #expect(picker.results(for: query).map(\.choice) == [.action(.system(.screenshotArea))])
        }
        #expect(picker.results(for: "viewfinder").map(\.choice) == [.action(.system(.screenshotArea)), .action(.system(.screenshotFull))])
        #expect(picker.results(for: "F1").contains { $0.choice == .original })
        #expect(!picker.results(for: "恢复").contains { $0.choice == .restore })
    }

    @Test(.serialized, arguments: AppTheme.allCases)
    func v8WorkspaceGeometry(theme: AppTheme) async throws {
        _ = NSApplication.shared
        let unused = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let template = try #require(TemplateRegistry(overrideDirectory: unused).load().templates.first {
            $0.id == "asus.rog.azoth-extreme.ansi"
        })
        let spec = try #require(template.oled)
        let defaults = try #require(UserDefaults(suiteName: "TestRender.\(UUID())"))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: unused))
        studio.demo = true
        studio.theme = theme
        let simulator = try SimulatedDevice(template: template)
        let choice = StudioModel.DeviceChoice(id: UUID(), device: simulator)
        studio.choices = [choice]
        studio.selection = choice.id
        await studio.refreshStatus()
        let projection = KeyboardProjection(bounds: template.layout.boundingBox,
                                            fitting: CGSize(width: 2000, height: 1000), maxUnit: KeyboardStage.maxUnit)
        #expect(projection.unit == 54)
        let width: CGFloat = 1536, height: CGFloat = 896
        let rainbow = try #require(studio.dynamicEffectDescriptors.first { $0.legacyKind == .rainbow })
        studio.selectDynamicEffect(rainbow)
        await studio.liveEffectTask?.value
        #expect(studio.isBoardDirty && studio.lightingDraft == nil)
        let onboard = try await check(LightingWorkspace(studio: studio), theme, "onboard", width, height)
        let steady = try #require(studio.dynamicEffectDescriptors.first { $0.legacyKind == .static })
        studio.selectDynamicEffect(steady)
        await studio.liveEffectTask?.value
        let solid = try await check(LightingWorkspace(studio: studio), theme, "onboard-static", width, height)
        try comparePixels(onboard, solid, width: width, regions: [
            CGRect(x: 1166, y: 68, width: 320, height: 20),   // guidance above the grid
            CGRect(x: 1172, y: 161, width: 315, height: 55),  // unaffected second row
            CGRect(x: 1172, y: 445, width: 85, height: 34),   // parameter section heading
            CGRect(x: 1148, y: 826, width: 360, height: 47),  // footer
        ])
        for page in [LightingWorkspace.Page.live, .frames] {
            let view = LightingWorkspace(studio: studio, initialPage: page)
            let result = try await check(view, theme, page == .live ? "live" : "frames", width, height)
            try compareChassis(onboard, result, width: width)
        }
        for layer in studio.firmwareLayers {
            let view = KeymapWorkspace(studio: studio, initialLayer: .layer(layer.index))
            let result = try await check(view, theme, "layer-\(layer.index)", width, height)
            try compareChassis(onboard, result, width: width)
            // Sample the gap between 1 and 2, clear of their legends and the edge highlights.
            let scale = CGFloat(result.pixelsWide) / width
            func green(_ x: Int) throws -> CGFloat {
                let sample = result.colorAt(x: Int(CGFloat(x) * scale), y: Int(291 * scale))
                return try #require(sample?.usingColorSpace(.sRGB)).greenComponent
            }
            let face = try green(241)
            let gap = try (241...257).filter { try green($0) < face - 0.02 }
            #expect((4...7).contains(gap.count))
        }

        studio.assets = OledAssetRepository.builtIns
        let asset = try #require(studio.assets.last)
        studio.previewOledAsset(asset.id)
        studio.oledPreview.playing = false
        await studio.oledPreview.play(asset: asset, spec: spec, renderer: studio.renderer)
        #expect(studio.oledPreview.image != nil)
        for tab in OledEditorTab.allCases {
            studio.oledEditorTab = tab
            let result = try await check(LightingWorkspace(studio: studio, initialPage: .oled),
                                         theme, "oled-\(tab.rawValue)", width, height)
            try compareChassis(onboard, result, width: width)
            try await check(OledProEditorSheet(studio: studio, spec: spec), theme, "pro-\(tab.rawValue)", 780, 520)
            if ProcessInfo.processInfo.environment["LUTHIER_PREVIEW_DIR"] != nil {
                try await check(LightingWorkspace(studio: studio, initialPage: .oled), theme, "compact-\(tab.rawValue)", 1110, 590)
            }
        }
        let paths = ["城市/夜景/街灯.mp4", "城市/夜景/霓虹.mp4", "城市/晨光.png", "城市/车站.png",
                     "表情/挥手.gif", "表情/眨眼.apng", "表情/跳跃.mov", "收藏.luthier-oled"]
        let folder = OledFolderImport(slot: "A", files: paths.map { path in
            let url = unused.appendingPathComponent(path)
            return .init(url: url, path: path, type: url.pathExtension)
        }, unreadable: 1)
        try await check(OledFolderImportSheet(batch: folder) { _ in }, theme, "oled-批量导入", 540, 464)
        try await check(OledAssetGrid(studio: studio, spec: spec).defaultAppStorage(defaults).padding(12),
                        theme, "oled-素材库", 330, 460)
        let videos = [4.0, 4.8].map { seconds in
            OledVideoImportBatch.Video(url: unused.appendingPathComponent("样片-\(seconds).mp4"),
                                       metadata: .init(durationSeconds: seconds, nominalFPS: 25, width: 1472, height: 776))
        }
        let batch = OledVideoImportBatch(videos: videos, spec: spec, slot: nil)
        try await check(OledVideoImportSheet(batch: batch) { _, _ in }, theme, "oled-视频导入", 492, 460)
        let calibration = try #require(DisplaySlotCalibration(referenceFrames: 100, referenceDelayMs: 40, measuredDurationMs: 16000))
        let calibrated = OledVideoImportBatch(videos: videos, spec: spec, slot: "B",
                                              calibrations: ["B": calibration])
        try await check(OledVideoImportSheet(batch: calibrated) { _, _ in }, theme, "oled-校准导入", 492, 500)
        studio.assignAsset(asset.id, to: "B")
        await studio.refreshMirror()
        studio.mirror?.oledSlotTimings["B"] = .init(frameCount: 100, totalDelayMs: 4000, averageDelayMs: 40)
        try await studio.setSlotCalibration(calibration, for: "B")
        #expect(studio.uploadedCycleMs("B") == 16000 && studio.calibratedSlot(for: asset) == "B")
        studio.oledEditorTab = .timeline
        try await check(LightingWorkspace(studio: studio, initialPage: .oled), theme, "compact-校准时间轴", 1110, 590)
        try await check(OledProEditorSheet(studio: studio, spec: spec), theme, "pro-校准时间轴", 780, 520)
        for mode in DualSlotPlaybackMode.allCases {
            studio.dualSlotPlaybackMode = mode
            studio.dualSlotOneShotRetrigger = .queueOne
            let controls = HStack(alignment: .top, spacing: 0) {
                ThemedCollapsibleSection("双槽互动", isExpanded: .constant(true)) {
                    OledInteractionControls(studio: studio, spec: spec, idle: "A", active: "B")
                }.padding(12).frame(width: 312)
                ThemedCollapsibleSection("槽位速度校准", isExpanded: .constant(true)) {
                    OledCalibrationRows(studio: studio, spec: spec)
                }.padding(12).frame(width: 312)
            }.foregroundStyle(theme.text)
            try await check(controls, theme, "oled-\(mode.rawValue)", 624, 510)
        }
        var still = try #require(studio.assets.first { $0.frameCount == 1 })
        still.recipe = OledRecipe(saturation: 1.32, gamma: 1.1, cropFit: .contain, zoom: 1.15, panX: -0.4,
                                  rotationQuarterTurns: 1, background: RGB(25, 30, 65))
        studio.assets = [still]
        studio.previewOledAsset(still.id)
        await studio.oledPreview.play(asset: still, spec: spec, renderer: studio.renderer)
        try await check(OledProEditorSheet(studio: studio, spec: spec), theme, "pro-静图留白", 780, 520)
        #expect(!FileManager.default.fileExists(atPath: unused.path))
    }

    // At this viewport the capped chassis spans (112,155)–(1034,573).
    private func compareChassis(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep, width: CGFloat) throws {
        try comparePixels(lhs, rhs, width: width, regions: [
            CGRect(x: 92, y: 144, width: 64, height: 60),
            CGRect(x: 984, y: 144, width: 64, height: 60),
            CGRect(x: 100, y: 558, width: 946, height: 26),
        ])
    }

    private func comparePixels(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep, width: CGFloat,
                               regions: [CGRect]) throws {
        let scale = CGFloat(lhs.pixelsWide) / width
        let left = try #require(lhs.bitmapData), right = try #require(rhs.bitmapData)
        let bpp = lhs.bitsPerPixel / 8
        try #require(lhs.bytesPerRow == rhs.bytesPerRow && lhs.pixelsHigh == rhs.pixelsHigh && bpp > 0)
        for region in regions {
            let rect = region.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            try #require(rect.maxY <= CGFloat(lhs.pixelsHigh) && Int(rect.maxX) * bpp <= lhs.bytesPerRow)
            var changed = 0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                let offset = y * lhs.bytesPerRow + Int(rect.minX) * bpp
                if memcmp(left + offset, right + offset, Int(rect.width) * bpp) != 0 { changed += 1 }
            }
            #expect(changed == 0, "区域 \(region) 有 \(changed) 行像素变化")
        }
    }

    @discardableResult
    private func check(_ view: some View, _ theme: AppTheme, _ name: String,
                       _ width: CGFloat, _ height: CGFloat, drawBackground: Bool = true) async throws -> NSBitmapImageRep {
        // Yield the main RunLoop between AppKit renders so concurrent main-actor timers run on time.
        try await Task.sleep(for: .milliseconds(20))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let content = view.frame(width: width, height: height).background { if drawBackground { theme.background } }
            .environment(\.studioTheme, theme).environment(\.colorScheme, theme.scheme).tint(theme.accent)
        let host = NSHostingView(rootView: content)
        // Keep the search field off-window so it cannot acquire keyboard focus.
        host.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        // Filmstrip thumbnails start after a brief debounce.
        try await Task.sleep(for: .milliseconds(name.hasSuffix("时间轴") ? 340 : 30))
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds == bounds, "\(name) · \(theme.title)")
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LUTHIER_PREVIEW_DIR"] {
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: root.appendingPathComponent("\(theme.rawValue)-\(name).png"))
        }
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
        return bitmap
    }
}
