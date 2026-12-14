import CoreGraphics
import DriverSimulated
import Foundation
import ImageIO
import KeyboardKit
import LightingEngine
import MacRemap
import OledStudio
import Testing
import UniformTypeIdentifiers

struct LightingEngineTests {
    @Test(arguments: [81, 61])
    func shadersAreDeterministic(keyCount: Int) throws {
        let layout = try #require(isolatedTemplates().load().templates.first { $0.layout.keys.count == keyCount }?.layout)
        let key = try #require(layout.keys.first)
        let primary = RGB(230, 40, 60)
        let secondary = RGB(2, 180, 245)
        let event = KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: 0.5)
        for mode in PerKeyShaderMode.allCases {
            let paint = [key.id: primary]
            let first = PerKeyShader.render(time: 0.75, layout: layout, events: [event], mode: mode,
                                            primary: primary, secondary: secondary, speed: 1, paint: paint)
            let second = PerKeyShader.render(time: 0.75, layout: layout, events: [event], mode: mode,
                                             primary: primary, secondary: secondary, speed: 1, paint: paint)
            #expect(first == second)
            #expect(first.count == keyCount)
            if mode == .paint { #expect(first[key.id] == primary) }
        }
    }

    @Test func paletteAndRippleDecay() throws {
        #expect(PALETTE_256.count == 256)
        #expect(Set(PALETTE_256.map { [ $0.red, $0.green, $0.blue ] }).count == 256)
        let layout = try #require(isolatedTemplates().load().templates.first?.layout)
        let key = try #require(layout.keys.first)
        let event = KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: 1)
        func frame(_ time: Double) -> [String: RGB] {
            PerKeyShader.render(time: time, layout: layout, events: [event], mode: .typingRipple,
                                primary: RGB(255, 255, 255), secondary: RGB(255, 255, 255), speed: 1)
        }
        let early = try #require(frame(1)[key.id])
        let fading = try #require(frame(1.07)[key.id])
        #expect(early.red > fading.red && fading.red > 0)
        #expect(frame(2.5).values.allSatisfy { $0 == RGB(0, 0, 0) })
    }

    @Test func keyframeHoldAndInterpolationAcrossUnpaintedKeys() {
        let keys = ["a", "b", "untouched"]
        let red = RGB(200, 0, 0)
        let blue = RGB(0, 0, 120)
        let black = RGB(0, 0, 0)
        var clip = KeyframeClip(name: "Two frames", templateID: "fixture", frames: [
            Keyframe(holdMs: 100, colors: ["a": red]),
            Keyframe(holdMs: 300, colors: ["b": blue]),
        ])
        #expect(clip.sample(at: 99, keys: keys) == ["a": red, "b": black, "untouched": black])
        #expect(clip.sample(at: 100, keys: keys) == ["a": black, "b": blue, "untouched": black])
        #expect(clip.sample(at: 399, keys: keys)["b"] == blue)
        #expect(clip.sample(at: 400, keys: keys)["a"] == red)

        clip.interpolate = true
        #expect(clip.sample(at: 50, keys: keys) == ["a": RGB(100, 0, 0), "b": RGB(0, 0, 60), "untouched": black])
        #expect(clip.sample(at: 99.99, keys: keys) == clip.sample(at: 100, keys: keys))
        #expect(clip.sample(at: 250, keys: keys) == clip.sample(at: 50, keys: keys))
        #expect(clip.sample(at: 399.99, keys: keys) == clip.sample(at: 400, keys: keys))
    }

    @Test func keyframeBrightnessScalesInterpolatedColors() throws {
        let layout = try #require(isolatedTemplates().load().templates.first?.layout)
        let key = try #require(layout.keys.first)
        let clip = KeyframeClip(name: "Fade", templateID: "fixture", frames: [
            Keyframe(holdMs: 100, colors: [key.id: RGB(200, 120, 48)]),
            Keyframe(holdMs: 100),
        ], interpolate: true)
        let frame = PerKeyShader.render(time: 0.05, layout: layout, events: [], mode: .keyframeClip,
                                        primary: RGB(255, 255, 255), secondary: RGB(255, 255, 255),
                                        speed: 1, clip: clip, brightness: 0.25)
        #expect(frame[key.id] == RGB(25, 15, 6))
        #expect(layout.keys.dropFirst().allSatisfy { frame[$0.id] == RGB(0, 0, 0) })
    }

    @Test func keyframeClipStoreReopensSavedClipsAndClearsDeletedClips() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("clips.json")
        let writer = KeyframeClipStore(url: url)
        #expect(try await writer.load().isEmpty)
        let clip = KeyframeClip(name: "夜空", templateID: "fixture", frames: [
            Keyframe(holdMs: 75, colors: ["KeyA": RGB(44, 66, 88)]), Keyframe(holdMs: 190),
        ], interpolate: true)
        try await writer.save([clip])
        let reader = KeyframeClipStore(url: url)
        #expect(try await reader.load() == [clip])
        try await writer.save([])
        #expect(try await reader.load().isEmpty)
    }

    @Test func onboardPreviewUsesEffectKindPositionAndTime() throws {
        let layout = try #require(isolatedTemplates().load().templates.first?.layout)
        let key = try #require(layout.keys.first)
        let press = KeyRipple(x: key.x + key.w / 2, y: key.y + key.h / 2, time: 0)
        func frame(_ kind: EffectKind, at time: Double, brightness: UInt8 = 50) -> [String: RGB] {
            let effect = LightingEffect(kind: kind, color: RGB(80, 160, 240), secondaryColor: RGB(200, 40, 80),
                                        brightness: brightness, speed: 50)
            return PerKeyShader.renderOnboard(effect, time: time, layout: layout, events: [press])
        }
        #expect(frame(.static, at: 0).count == layout.keys.count)
        #expect(frame(.static, at: 0).values.allSatisfy { $0 == RGB(40, 80, 120) })
        #expect(frame(.static, at: 0) == frame(.static, at: 1))
        for kind in EffectKind.allCases where kind != .static {
            #expect(frame(kind, at: 0) != frame(kind, at: 1), "Preview should animate for \(kind)")
            #expect(frame(kind, at: 1, brightness: 0).values.allSatisfy { $0 == RGB(0, 0, 0) })
        }
        for kind in [EffectKind.rainbow, .starryNight] {
            let colors = frame(kind, at: 0)
            #expect(colors.values.contains { $0 != colors[key.id] })
        }
        #expect(frame(.reactive, at: 0).filter { $0.value != RGB(0, 0, 0) }.keys.sorted() == [key.id])
    }
}

struct OledStudioTests {
    @Test func recipeTrimsFramesClampsFrameRateAndAdjustsTones() throws {
        let spec = try smallOledSpec()
        let frames = [
            oledFrame([255, 0, 0, 255], delay: 50),
            oledFrame([64, 128, 192, 255], delay: 180),
            oledFrame([80, 144, 208, 255], delay: 100),
            oledFrame([0, 0, 255, 255], delay: 50),
        ]
        var asset = OledAsset(name: "Trim", frames: frames,
                              recipe: OledRecipe(trimStart: 1, trimEnd: 2, fpsOverride: 60, brightness: 0.75, contrast: 1.5))
        let processed = try asset.processedAnimation(spec: spec)
        #expect(processed.frames == [
            oledFrame([24, 97, 173, 255], delay: 80),
            oledFrame([41, 113, 189, 255], delay: 80),
        ])
        asset.recipe?.fpsOverride = 8
        #expect(try asset.processedAnimation(spec: spec).frames.map(\.delayMs) == [125, 125])
        asset.recipe?.fpsOverride = nil
        #expect(try asset.processedAnimation(spec: spec).frames.map(\.delayMs) == [180, 100])
    }

    @Test func floydSteinbergPreviewMatchesEncodedRGB565Words() throws {
        let spec = try smallOledSpec()
        let frame = oledFrame([128, 128, 128, 255], delay: 80)
        let asset = OledAsset(name: "Dither", frames: [frame], recipe: OledRecipe(dither: true))
        let processed = try asset.processedAnimation(spec: spec)
        let pixels: [UInt8] = [
            132, 130, 132, 255, 123, 125, 123, 255, 132, 130, 132, 255, 123, 130, 123, 255,
            123, 130, 123, 255, 132, 125, 132, 255, 123, 130, 123, 255, 132, 125, 132, 255,
        ]
        #expect(processed.frames == [OledFrame(rgba: pixels, delayMs: 80)])
        #expect(try asset.processedAnimation(spec: spec) == processed)
        #expect(try OledEncoder.quantizePreview(rgba: pixels, w: spec.width, h: spec.height) == pixels)
        let encoded = try OledEncoder.encode(processed, w: spec.width, h: spec.height, minDelayMs: spec.minFrameMs)
        // The wire format stores columns bottom-first and 565 words little-endian.
        #expect(encoded == [1, 0, 232, 3, 15, 124, 16, 132, 240, 131, 239, 123, 15, 124, 16, 132, 240, 131, 15, 124])
        let undithered = try OledAsset(name: "No dither", frames: [frame]).processedAnimation(spec: spec)
        #expect(undithered.frames[0].rgba != pixels)
    }

    private func smallOledSpec() throws -> OledSpec {
        let json = #"{"width":4,"height":2,"maxFrames":4,"minFrameMs":80,"nativePresets":0,"slots":[]}"#
        return try JSONDecoder().decode(OledSpec.self, from: Data(json.utf8))
    }

    private func oledFrame(_ pixel: [UInt8], delay: Int) -> OledFrame {
        OledFrame(rgba: Array(repeating: pixel, count: 8).flatMap { $0 }, delayMs: delay)
    }

    @Test func mergeFlattensEditsInOrderAndRejectsOverflow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OledAssetRepository(directory: directory)
        let spec = try smallOledSpec()
        let red = oledFrame([255, 0, 0, 255], delay: 110)
        let blue = oledFrame([0, 0, 255, 255], delay: 90)
        var edit = OledRecipe()
        edit.trimStart = 1
        edit.brightness = 0.5
        let a = try await library.save(.init(name: "A", frames: [red, blue, red], recipe: edit, width: 4, height: 2))
        let b = try await library.save(.init(name: "B", frames: [red], width: 4, height: 2))
        let merged = try await library.merge([b, a, b], name: "BAB", spec: spec)
        let result = try await library.animationForUpload(merged, spec: spec)
        let original = try await library.animationForUpload(a, spec: spec)
        #expect(result.frames.map(\.delayMs) == [1000, 90, 110, 1000])
        #expect(Array(result.frames[1...2]) == original.frames)
        #expect(merged.id != a.id && merged.id != b.id)
        await #expect(throws: OledMediaError.self) {
            try await library.merge([a, b, a], name: "too many", spec: spec)
        }
    }

    @Test func rotationOnlyChangesTheDisplayedSlotAndStopsCleanly() async throws {
        let template = try #require(try isolatedTemplates().load().templates.first { $0.id == "asus.rog.azoth-extreme-se.ansi" })
        let simulator = try SimulatedDevice(template: template)
        let engine = DualSlotInteractionEngine()
        try await engine.start(device: simulator, mode: .rotation(first: "A", second: "B", interval: .milliseconds(200), random: false))
        #expect(await simulator.snapshot().selectedSlot == "A")
        let deadline = ContinuousClock.now + .seconds(3)
        while await simulator.snapshot().selectedSlot != "B", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await engine.stop()
        try await Task.sleep(for: .milliseconds(250))
        let state = await simulator.snapshot()
        #expect(state.selectedSlot == "B" && state.oledSlots.isEmpty)
    }

    @Test func quantizedPreviewAndEncoding() throws {
        let pixel: [UInt8] = [255, 127, 26, 255]
        let rgba = Array(repeating: pixel, count: OledEncoder.width * OledEncoder.height).flatMap { $0 }
        let frame = OledFrame(rgba: rgba, delayMs: 15)
        let still = OledAsset(name: "Still", frames: [frame])
        let sequence = OledAsset(name: "Sequence", frames: [frame, OledFrame(rgba: rgba, delayMs: 75)])
        let stillBytes = try still.encoded()
        let sequenceBytes = try sequence.encoded()
        let encodedPixels = try OledEncoder.encodeFrame(rgba: rgba, w: OledEncoder.width, h: OledEncoder.height)
        #expect(Array(stillBytes.prefix(4)) == [1, 0, 232, 3])
        #expect(Array(sequenceBytes.prefix(6)) == [2, 0, 40, 0, 75, 0])
        #expect(Array(stillBytes.dropFirst(4)) == encodedPixels)
        #expect(Array(sequenceBytes.dropFirst(6)) == encodedPixels + encodedPixels)
        #expect(sequenceBytes == (try OledEncoder.encode(sequence.animation)))

        let image = try #require(try still.previewFrames().first)
        let data = try #require(image.dataProvider?.data) as Data
        #expect(image.width == OledEncoder.width && image.height == OledEncoder.height)
        #expect(Array(data.prefix(4)) == [255, 125, 24, 255])
        #expect(Array(data) == (try OledEncoder.quantizePreview(rgba: rgba, w: image.width, h: image.height)))
    }

    @Test(arguments: [DualSlotInteractionEngine.Trigger.typing, .any, .enter])
    func dualSlotRecognizesNewKeyPressesAndExtendsTyping(_ trigger: DualSlotInteractionEngine.Trigger) async throws {
        let template = try #require(try isolatedTemplates().load().templates.first { ($0.oled?.slots.count ?? 0) >= 2 })
        let simulator = try SimulatedDevice(template: template)
        let slots = try #require(template.oled?.slots)
        let idle = slots[0].id, active = slots[1].id
        let letter = try #require(template.layout.keys.first { $0.hidUsage == 0x04 }?.id)
        let enter = try #require(template.layout.keys.first { $0.hidUsage == 0x28 }?.id)
        let engine = DualSlotInteractionEngine()
        func expectSlot(_ slot: String) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while await simulator.snapshot().selectedSlot != slot, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(await simulator.snapshot().selectedSlot == slot)
        }

        try await engine.start(device: simulator, mode: .dualSlot(active: active, idle: idle,
                                                                  duration: .milliseconds(600), trigger: trigger))
        #expect(await simulator.snapshot().selectedSlot == idle)
        try await simulator.emit(.keys(layer: .base, pressed: [letter]))
        if trigger == .enter {
            try await Task.sleep(for: .milliseconds(160))
            #expect(await simulator.snapshot().selectedSlot == idle)
            try await simulator.emit(.keys(layer: .base, pressed: [letter, enter]))
            try await expectSlot(active)
        } else {
            try await expectSlot(active)
            try await Task.sleep(for: .milliseconds(350))
            try await simulator.emit(.keys(layer: .base, pressed: []))
            try await simulator.emit(.keys(layer: .base, pressed: [letter]))
            // The first press has expired, but the second should keep the active slot visible.
            try await Task.sleep(for: .milliseconds(360))
            #expect(await simulator.snapshot().selectedSlot == active)
            try await expectSlot(idle)
            try await simulator.emit(.keys(layer: .base, pressed: [letter]))
            try await Task.sleep(for: .milliseconds(160))
            #expect(await simulator.snapshot().selectedSlot == idle)
        }
        try await engine.stop()
    }

    @Test(arguments: OneShotRetriggerPolicy.allCases)
    func oneShotPlaysOnDeviceAndReturnsAfterRequestedCycles(_ policy: OneShotRetriggerPolicy) async throws {
        let template = try #require(try isolatedTemplates().load().templates.first { ($0.oled?.slots.count ?? 0) >= 2 })
        let slots = try #require(template.oled?.slots)
        let simulator = try SimulatedDevice(template: template)
        let engine = DualSlotInteractionEngine()
        let options = DualSlotOptions(playbackMode: .oneShot, cycleDuration: .milliseconds(400), oneShotRetrigger: policy)
        try await engine.start(device: simulator, mode: .dualSlot(active: slots[1].id, idle: slots[0].id,
                                                                 duration: .seconds(5), trigger: .screen, options: options))
        try await simulator.emit(.oledDoubleTap)
        let deadline = ContinuousClock.now + .seconds(2)
        while await simulator.snapshot().selectedSlot != slots[1].id, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await simulator.snapshot().selectedSlot == slots[1].id)
        try await simulator.emit(.oledDoubleTap)
        try await simulator.emit(.oledDoubleTap)
        try await Task.sleep(for: .milliseconds(550))
        #expect(await simulator.snapshot().selectedSlot == slots[policy == .ignore ? 0 : 1].id)
        try await Task.sleep(for: .milliseconds(400))
        #expect(await simulator.snapshot().selectedSlot == slots[0].id)
        try await engine.stop()
    }

    @Test func petReturnsToIdleAndSpectrumSkipsFlash() async throws {
        let template = try #require(try isolatedTemplates().load().templates.first { $0.oled != nil })
        let simulator = try SimulatedDevice(template: template)
        let slots = try #require(template.oled?.slots)
        let active = try #require(slots.first?.id)
        let idle = try #require(slots.dropFirst().first?.id)
        let engine = DualSlotInteractionEngine()
        try await engine.start(device: simulator, mode: .dualSlot(active: active, idle: idle, duration: .milliseconds(300)))
        #expect(await simulator.snapshot().selectedSlot == idle)
        try await simulator.emit(.oledDoubleTap)
        var deadline = ContinuousClock.now + .seconds(1)
        while await simulator.snapshot().selectedSlot != active, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await simulator.snapshot().selectedSlot == active)
        deadline = ContinuousClock.now + .seconds(1)
        while await simulator.snapshot().selectedSlot != idle, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await simulator.snapshot().selectedSlot == idle)

        try await engine.start(device: simulator, mode: .spectrum(style: 3))
        let enter = try #require(template.layout.keys.first { $0.hidUsage == 0x28 })
        try await simulator.emit(.keys(layer: .base, pressed: [enter.id]))
        deadline = ContinuousClock.now + .seconds(1)
        while await simulator.snapshot().spectrumLevels.allSatisfy({ $0 == 0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        let spectrum = await simulator.snapshot()
        #expect(spectrum.spectrumLayout == 1 && spectrum.spectrumStyle == 3)
        #expect(spectrum.spectrumLevels.count == 32 && spectrum.spectrumLevels.contains(where: { $0 > 0 }))
        try await engine.stop()
        #expect(await simulator.snapshot().spectrumLevels.allSatisfy { $0 == 0 })
        #expect(await simulator.snapshot().flashSaves == 0)
    }

    @Test func imageImportAndBuiltInLibrary() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gif = directory.appendingPathComponent("sample.gif")
        let builtIns = OledLibraryStore.builtIns
        #expect(builtIns.map { $0.frameCount } == [1, 1, 12, 12])
        let library = OledLibraryStore(directory: directory)
        let frames = try await library.frames(assetID: builtIns[2].id).prefix(2).map { try OledAsset.previewImage($0) }
        let writer = try #require(CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 2, nil))
        for image in frames.prefix(2) {
            let options = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.025]] as CFDictionary
            CGImageDestinationAddImage(writer, image, options)
        }
        #expect(CGImageDestinationFinalize(writer))
        let asset = try await OledMediaDecoder().decode(gif, crop: .contain, maxFrames: 2)
        #expect(asset.frames.count == 2)
        #expect(asset.frames.allSatisfy { $0.delayMs >= 40 })
        #expect(asset.frames[0].rgba != asset.frames[1].rgba)

        try await library.save(asset)
        let saved = try await library.load()
        #expect(saved.issues.isEmpty)
        #expect(saved.assets.last?.id == asset.id)
        #expect(try await library.frames(assetID: asset.id) == asset.frames)
    }
}

struct MacRemapTests {
    @Test(arguments: [MacAction.openApp(bundleID: "com.example.editor", name: "编辑器"), .shortcut(name: "工作模式"), .disabled]
          + SystemPresetAction.allCases.map(MacAction.system) + KeyboardControlAction.allCases.map(MacAction.keyboard))
    func actionRoundTripsInRule(_ action: MacAction) throws {
        let rule = HostRemapRule(input: .init(keyCode: 18, modifiers: .option), action: action,
                                 appScope: ["com.example.editor"], enabled: false)
        let data = try JSONEncoder().encode(rule)
        let restored = try JSONDecoder().decode(HostRemapRule.self, from: data)
        #expect(restored == rule)
    }

    @Test func legacyRuleAndScopedPresetsOverrideFunctionRow() throws {
        let data = Data(#"""
        {"id":"00000000-0000-0000-0000-000000000001","input":{"keyCode":122,"modifiers":0},"action":{"media":{"_0":16}}}
        """#.utf8)
        let old = try JSONDecoder().decode(HostRemapRule.self, from: data)
        #expect(old.enabled && old.action == .media(.playPause))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(old.action), as: UTF8.self) == #"{"media":{"_0":16}}"#)
        let global = MacAction.keyboard(.nextLightingEffect)
        let scoped = MacAction.system(.screenshotArea)
        #expect(!global.needsPostAccess && scoped.needsPostAccess)
        var config = MacRemapConfig()
        config.macFunctionRowEnabled = true
        config.customRules = [.init(input: old.input, action: global),
                              .init(input: old.input, action: scoped, appScope: ["editor"])]
        let evaluator = RuleEvaluator(config: config)
        #expect(evaluator.evaluate(keyCode: 122, flags: [], hwFnHeld: false, frontmostBundleID: nil) == .perform(global))
        #expect(evaluator.evaluate(keyCode: 122, flags: [], hwFnHeld: false, frontmostBundleID: "editor") == .perform(scoped))
    }

    @Test func disabledRulesDoNotMaskGlobalRulesOrPassThrough() {
        let input = KeyCombo(keyCode: 18, modifiers: .option)
        var config = MacRemapConfig()
        config.customRules = [
            HostRemapRule(input: input, action: .disabled, appScope: ["com.example.editor"], enabled: false),
            HostRemapRule(input: input, action: .missionControl),
        ]
        func decision(_ config: MacRemapConfig) -> RemapDecision {
            RuleEvaluator(config: config).evaluate(keyCode: 18, flags: .option, hwFnHeld: false,
                                                    frontmostBundleID: "com.example.editor")
        }
        #expect(decision(config) == .perform(.missionControl))
        config.customRules[1].enabled = false
        #expect(decision(config) == .passThrough)
        config.customRules[0].enabled = true
        #expect(decision(config) == .perform(.disabled))
    }

    @Test func conflictCheckerReportsReplacementPrecedenceAndSystemShortcut() {
        let functionKey = KeyCombo(keyCode: 122)
        let global = HostRemapRule(input: functionKey, action: .missionControl)
        let overlapping = HostRemapRule(input: functionKey, action: .spotlight,
                                        appScope: ["com.example.editor", "com.example.mail"])
        let disjoint = HostRemapRule(input: functionKey, action: .spotlight, appScope: ["com.example.other"])
        let scoped = HostRemapRule(input: functionKey, action: .disabled, appScope: ["com.example.editor"])
        #expect(RuleConflictChecker.check(candidate: scoped, existing: [global, overlapping, disjoint, scoped],
                                          macFunctionRowEnabled: true) ==
            [.overridesGlobal(global), .replacesExisting(overlapping), .overridesMacFunctionRow(122)])
        let newGlobal = HostRemapRule(input: functionKey, action: .disabled)
        #expect(RuleConflictChecker.check(candidate: newGlobal, existing: [global, overlapping],
                                          macFunctionRowEnabled: false) == [.replacesExisting(global), .shadowedByScoped(overlapping)])
        let system = HostRemapRule(input: .init(keyCode: 49, modifiers: .command), action: .disabled)
        #expect(RuleConflictChecker.check(candidate: system, existing: [], macFunctionRowEnabled: true) ==
            [.systemShortcutWarning("⌘Space")])
    }

    @Test func functionRowAndPreservation() {
        var config = MacRemapConfig()
        config.macFunctionRowEnabled = true
        config.fnToggleModifier = .option
        let evaluator = RuleEvaluator(config: config)
        let functionCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        let actions: [MacAction?] = [
            .media(.brightnessDown), .media(.brightnessUp), .missionControl, .spotlight, nil, nil,
            .media(.previous), .media(.playPause), .media(.next), .media(.mute), .media(.volumeDown), .media(.volumeUp),
        ]
        for (code, action) in zip(functionCodes, actions) {
            #expect(evaluator.evaluate(keyCode: code, flags: [], hwFnHeld: false, frontmostBundleID: nil)
                    == (action.map(RemapDecision.perform) ?? .passThrough))
            for modifier: MacModifiers in [.command, .control, .option, .shift, .function] {
                #expect(evaluator.evaluate(keyCode: code, flags: modifier, hwFnHeld: false, frontmostBundleID: nil)
                        == .passThrough)
            }
            #expect(evaluator.evaluate(keyCode: code, flags: [], hwFnHeld: true, frontmostBundleID: nil) == .passThrough)
        }
    }

    @Test func combinesSingleKeyComboAndScopedRules() {
        let escape = MacAction.key(KeyCombo(keyCode: 53))
        let forwardDelete = MacAction.key(KeyCombo(keyCode: 117))
        let control = MacAction.key(KeyCombo(keyCode: 59))
        var config = MacRemapConfig()
        config.customRules = [
            HostRemapRule(input: .init(keyCode: 51), action: escape),
            HostRemapRule(input: .init(keyCode: 51, modifiers: .option), action: forwardDelete),
            HostRemapRule(input: .init(keyCode: 51), action: control, appScope: ["com.example.editor"]),
            HostRemapRule(input: .init(keyCode: 57), action: control, appScope: ["com.example.editor"]),
        ]
        let evaluator = RuleEvaluator(config: config)
        func result(_ key: UInt16, _ flags: MacModifiers = [], app: String? = nil) -> RemapDecision {
            evaluator.evaluate(keyCode: key, flags: flags, hwFnHeld: false, frontmostBundleID: app)
        }
        #expect(result(51) == .perform(escape))
        #expect(result(51, .option) == .perform(forwardDelete))
        #expect(result(51, [.option, .command]) == .passThrough)
        #expect(result(51, app: "com.example.editor") == .perform(control))
        #expect(result(51, app: "com.example.other") == .perform(escape))
        #expect(result(57, app: "com.example.editor") == .perform(control))
        #expect(result(57) == .passThrough)
    }

    @Test func hidutilCommandJSONIsScopedAndUsesKeyboardPage() throws {
        let target = HidutilTarget(vendorID: 42, productID: 123, locationID: 55)
        let matching = try HidutilRemapper.matchingJSON(for: target)
        let properties = try JSONDecoder().decode([String: Int].self, from: Data(matching.utf8))
        #expect(properties == ["VendorID": 42, "ProductID": 123, "LocationID": 55,
                               "PrimaryUsagePage": 1, "PrimaryUsage": 6])
        let mapping = HidutilMapping(sourceUsage: 42, destinationUsage: 41)
        let payload = try HidutilRemapper.mappingsJSON([mapping])
        let mappings = try JSONDecoder().decode([String: [[String: UInt64]]].self, from: Data(payload.utf8))
        #expect(mappings == ["UserKeyMapping": [[
            "HIDKeyboardModifierMappingSrc": 0x70000002a, "HIDKeyboardModifierMappingDst": 0x700000029,
        ]]])
        #expect(throws: HidutilError.self) { try HidutilRemapper.mappingsJSON([mapping, mapping]) }
        #expect(throws: HidutilError.self) {
            try HidutilRemapper.matchingJSON(for: HidutilTarget(vendorID: 0, productID: 42))
        }
    }
}

struct NoHardcodingTests {
    @Test func swiftUISourcesContainNoModelIdentifiers() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources = project.appendingPathComponent("Sources/LuthierApp")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8).lowercased()
            #expect(source.range(of: "0x[0-9a-f]+", options: .regularExpression) == nil, "\(file.lastPathComponent) contains a wire literal")
            for forbidden in ["azoth", "asus", "0x0b05", "1cef", "1ace"] {
                #expect(!source.contains(forbidden), "\(file.lastPathComponent) contains \(forbidden)")
            }
        }
    }
}

private func isolatedTemplates() -> TemplateRegistry {
    TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
}
