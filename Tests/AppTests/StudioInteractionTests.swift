import DriverSimulated
import Foundation
import KeyboardKit
import OledStudio
import Testing
@testable import LuthierApp

struct DevicePickerFilterTests {
    @Test func indexedSearchCombinesBrandFormFactorAndFeatures() throws {
        let templates = try TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)).load().templates
        let matrix = try #require(templates.first { $0.oled?.kind == .dotMatrix })
        let split = try #require(templates.first { $0.layout.resolvedKnobs.count > 1 })
        let mono = try #require(templates.first { $0.oled?.pixelFormat == .mono1Bit })
        let brands = (0..<10).map { "Brand\($0)" }
        let catalog = (0..<180).map { i in
            var board = [matrix, split, mono][i % 3]
            board.id = "catalog.example-\(i)"
            board.model = "Series-\(i)"
            board.vendor = brands[i % brands.count]
            // Each brand and layout pair repeats every 30 boards, alternating advanced-key support.
            if !(i / 30).isMultiple(of: 2) { board.advancedKeys = nil }
            return board
        }
        let filter = DevicePickerFilter(templates: catalog)
        #expect(filter.vendors == brands)
        let advanced = filter.matches(query: "BrAnD0 98% 100键", features: [.advanced, .matrix])
        #expect(advanced.map(\.id) == [0, 60, 120].map { catalog[$0].id })
        let alice = filter.matches(query: "aliCE", vendor: "Brand1", features: [.multipleKnobs])
        #expect(alice.map(\.id) == [1, 31, 61, 91, 121, 151].map { catalog[$0].id })
        #expect(filter.matches(query: "catalog.example-179").map(\.id) == [catalog[179].id])
        #expect(filter.matches(query: "series179", features: [.oled]).map(\.id) == [catalog[179].id])
        #expect(filter.matches(features: [.oled, .matrix]).isEmpty)
        var total = 0
        let elapsed = ContinuousClock().measure {
            for _ in 0..<100 {
                total += filter.matches(query: "series", vendor: "Brand1", features: [.matrix]).count
            }
        }
        #expect(total == 600)
        #expect(elapsed < .seconds(1))
    }
}

@MainActor
struct StudioInteractionTests {
    private func makeStudio(_ template: KeyboardTemplate, directory: URL) throws -> (StudioModel, SimulatedDevice) {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let studio = StudioModel(workspaceNotifications: NotificationCenter(), defaults: defaults,
                                 library: .init(directory: directory))
        let device = try SimulatedDevice(template: template)
        let choice = StudioModel.DeviceChoice(id: UUID(), device: device)
        studio.demo = true
        studio.choices = [choice]
        studio.selection = choice.id
        return (studio, device)
    }

    @Test func descriptorDraftsKeepTypesAndRemainRetryableUntilReadback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = TemplateRegistry(overrideDirectory: directory)
        var template = try #require(registry.load().templates.first { $0.oled?.kind == .dotMatrix })
        let travel = NumericSettingSpec(id: "travel", title: "行程", unit: "mm", min: 0.1, max: 4, step: 0.1)
        let slider = DeviceSettingDescriptor(id: travel.id, group: "按键", title: travel.title,
                                             control: .slider(travel), defaultValue: .double(2), requiresWired: true)
        let flag = DeviceSettingDescriptor(id: "flag", group: "按键", title: "快速触发",
                                          control: .toggle, defaultValue: .bool(false))
        template.dynamicSettings?.append(contentsOf: [slider, flag])
        let (studio, device) = try makeStudio(template, directory: directory)
        await studio.refreshStatus()
        #expect(slider.unavailableReason(on: .receiver) == "需有线连接调节")
        #expect(slider.unavailableReason(on: .wired) == nil)
        #expect(slider.numericValue(0.32) == .double(0.3))
        #expect(slider.numericValue(4.1) == .double(4))
        #expect(travel.formatted(4).contains("mm"))
        let debounce = try #require(studio.settingDescriptors.first { $0.id == "debounceMs" })
        #expect(debounce.numericValue(8.1) == .int(8))
        let mode = try #require(studio.settingDescriptors.first { $0.id == "osMode" })
        guard case let .segmented(options) = mode.control, let last = options.last else {
            Issue.record("缺少系统选项")
            return
        }
        studio.editSetting(mode.id, value: mode.optionValue(last))
        studio.editSetting(flag.id, value: .bool(true))
        studio.editSetting(slider.id, value: slider.numericValue(0.32))
        #expect(studio.settings.confirmed[slider.id] == .double(2))
        #expect(studio.settings.drafts.count == 3)
        let lease = try await device.acquireDirectLighting()
        studio.applySettings()
        await studio.operationTask?.value
        #expect(studio.settings.failures.count == 3)
        #expect(studio.settings.confirmed[flag.id] == .bool(false))
        try await lease.release()
        studio.applySettings()
        await studio.operationTask?.value
        let values = try await device.readSettings()
        #expect(studio.settings.drafts.isEmpty && studio.settings.failures.isEmpty)
        #expect(studio.settings.confirmed == values)
        #expect(values[mode.id] == .option(last.value))
        #expect(values[slider.id] == .double(0.3))
        #expect(values[flag.id] == .bool(true))
        #expect(studio.isBoardDirty)
    }

    @Test func legacySettingsApplyImmediatelyUsingOptionCodes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let template = try #require(TemplateRegistry(overrideDirectory: directory).load().templates.first {
            $0.dynamicSettings == nil && $0.capabilities.deviceSettings == true && $0.capabilities.battery
        })
        let (studio, _) = try makeStudio(template, directory: directory)
        await studio.refreshStatus()
        #expect(studio.settingDescriptors.count == 4)
        let idle = try #require(studio.settingDescriptors.first { $0.id == "idleSleep" })
        guard case let .picker(options) = idle.control, let last = options.last else {
            Issue.record("缺少休眠选择器")
            return
        }
        studio.editSetting(idle.id, value: idle.optionValue(last))
        await studio.operationTask?.value
        #expect(studio.status.battery?.idle == .max)
        #expect(studio.settings.confirmed[idle.id] == .uint8(.max))
        #expect(studio.settings.drafts.isEmpty)
    }

    @Test func matrixEditsInvalidateReceiptsAndCoalesceWithoutChangingPresets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let template = try #require(TemplateRegistry(overrideDirectory: directory).load().templates.first {
            $0.oled?.kind == .dotMatrix
        })
        let (studio, _) = try makeStudio(template, directory: directory)
        let slot = try #require(template.oled?.slots.first?.id)
        studio.assets = try await studio.library.summaries()
        let preset = try #require(studio.displayAssets.first)
        studio.previewOledAsset(preset.id)
        await studio.pixelLoadTask?.value
        let initial = try #require(studio.pixelEditor?.frame)
        studio.paintPixel(x: 0, y: 0, color: RGB(123, 12, 42))
        let id = try #require(studio.pixelEditor?.id)
        #expect(id != preset.id)
        #expect(studio.oledPreview.matrixFrame?.rgba.prefix(4) == [123, 12, 42, 255])
        await studio.pixelSaveTasks[id]?.value
        let first = try #require(studio.selectedOledAsset)
        #expect(first.contentRevision > 1)
        #expect(try await studio.library.frame(assetID: preset.id, index: 0, revision: preset.contentRevision) == initial)
        studio.assignAsset(id, to: slot)
        studio.syncOledSlots([(slot: slot, asset: first)])
        await studio.uploadTask?.value
        #expect(studio.isOledSynced(slot))
        await studio.pixelLoadTask?.value
        #expect(studio.pixelEditor?.canUndo == true)
        studio.duplicatePixelFrame()
        studio.setPixelDuration(500)
        for x in 0..<first.width { studio.paintPixel(x: x, y: 0, color: RGB(12, 34, 56)) }
        #expect(!studio.isOledSynced(slot))
        #expect(studio.pixelSaveTasks[id] != nil)
        let expected = try #require(studio.pixelEditor?.frames)
        studio.createPixelAsset()
        let blank = try #require(studio.pixelEditor?.id)
        await studio.pixelSaveTasks[id]?.value
        await studio.pixelSaveTasks[blank]?.value
        let saved = try #require(studio.assignedAsset(slot))
        #expect(studio.pixelEditor?.id == blank)
        #expect(saved.contentRevision == first.contentRevision + 1)
        #expect(saved.frameCount == first.frameCount + 1)
        #expect(try await studio.library.frames(assetID: id, revision: saved.contentRevision) == expected)
        #expect(studio.actionableOledSlots.contains(slot))
    }
}
