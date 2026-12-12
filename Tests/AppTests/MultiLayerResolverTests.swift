import DriverGenericMac
import Foundation
import KeyboardKit
import MacRemap
import Testing
@testable import LuthierApp

struct MultiLayerResolverTests {
    private let a = KeyDescriptor(id: "KeyA", label: "A", x: 0, y: 0, fwCode: 40, hidUsage: 4, macKeyCode: 0)
    private let b = KeyDescriptor(id: "KeyB", label: "B", x: 1, y: 0, fwCode: 50, hidUsage: 5, macKeyCode: 11)
    private let d = KeyDescriptor(id: "KeyD", label: "D", x: 2, y: 0, fwCode: 70, hidUsage: 7, macKeyCode: 2)
    private var layout: KeyboardLayout { .init(width: 3, height: 1, keys: [a, b, d]) }
    private let layers: [FirmwareLayerDescriptor] = [
        .init(id: "base", index: 0, name: "基础"),
        .init(id: "game", index: 1, name: "游戏"),
        .init(id: "fn", index: 4, name: "Fn", isFnSemantic: true),
        .init(id: "custom", index: 7, name: "自定义"),
    ]

    @Test func transparentWalksSparseLayersAndStopsAtExplicitActions() {
        var resolver = MappingResolver(layout: layout, layers: layers, firmware: [
            .init(keyID: a.id, layer: .base, action: .key(50)),
            .init(keyID: a.id, layer: .layer(1), action: .key(70)),
            .init(keyID: a.id, layer: .layer(4), action: .transparent),
            .init(keyID: a.id, layer: .layer(7), action: .transparent),
        ])
        #expect(resolver.resolve(a, layer: .layer(7)).primaryOutputKey == d)
        resolver.firmware[1] = .init(keyID: a.id, layer: .layer(1), action: .disabled)
        let disabled = resolver.resolve(a, layer: .layer(7))
        #expect(disabled.firmwareAction == .disabled)
        #expect(disabled.input == nil)
        resolver.firmware[1] = .init(keyID: a.id, layer: .layer(1), action: .restoreDefault)
        #expect(resolver.resolve(a, layer: .layer(7)).primaryOutputKey == a)
        resolver.firmware.remove(at: 1)
        #expect(resolver.resolve(a, layer: .layer(7)).primaryOutputKey == b)
        resolver.firmware[0] = .init(keyID: a.id, layer: .base, action: .transparent)
        #expect(resolver.resolve(a, layer: .layer(7)).primaryOutputKey == a)
    }

    @Test func onlyActiveLayerSuppliesFunctionFlagEvenWhenOutputIsInherited() {
        var resolver = MappingResolver(layout: layout, layers: layers, firmware: [
            .init(keyID: a.id, layer: .layer(1), action: .key(50)),
            .init(keyID: a.id, layer: .layer(4), action: .transparent),
            .init(keyID: a.id, layer: .layer(7), action: .transparent),
        ], running: true)
        let fn = HostRemapRule(input: .init(keyCode: 11, modifiers: [.function, .shift]), action: .spotlight)
        resolver.config.l2Enabled = true
        resolver.config.customRules = [fn]
        #expect(resolver.resolve(a, layer: .layer(1), modifiers: .shift).input?.modifiers == .shift)
        #expect(resolver.resolve(a, layer: .layer(4), modifiers: .shift).matchedRuleID == fn.id)
        #expect(resolver.resolve(a, layer: .layer(7), modifiers: .shift).finalAction == nil)
        #expect(resolver.highlights(fn.input).contains(a.id))
    }

    @Test func advancedOutputsWarnAfterSystemRemapIncludingSecondaryStages() throws {
        let macro = MacroDefinition(id: "m", name: "BD", steps: [
            .init(usage: 5, isDown: true, delayMs: 0), .init(usage: 7, isDown: true, delayMs: 10),
        ])
        var resolver = MappingResolver(layout: layout, layers: layers, macros: [macro],
                                       system: [.init(sourceUsage: 7, destinationUsage: 4)], running: true)
        let rule = HostRemapRule(input: .init(keyCode: 0), action: .disabled, appScope: ["editor"])
        resolver.config.l2Enabled = true
        resolver.config.customRules = [rule]
        for (action, primary) in [(FirmwareAction.modTap(tapUsage: 5, holdUsage: 7, termMs: 150), b),
                                  (.dks(.init(down1: 5, down2: 0, up1: 7, up2: 0)), b),
                                  (.macro(id: macro.id, name: macro.name), b), (.toggle(usage: 7), d),
                                  (.socd(.init(partnerKeyID: d.id, resolution: .neutral)), a),
                                  (.rapidSelect(partnerKeyID: d.id), a)] {
            resolver.firmware = [.init(keyID: a.id, layer: .layer(7), action: action)]
            resolver.frontmostBundleID = nil
            #expect(resolver.resolve(a, layer: .layer(7)).advancedConflict == nil)
            resolver.frontmostBundleID = "editor"
            let resolved = resolver.resolve(a, layer: .layer(7))
            #expect(resolved.firmwareAction == action)
            #expect(resolved.hasAdvancedTrigger)
            #expect(resolved.primaryOutputKey == primary)
            let warning = try #require(resolved.advancedConflict)
            #expect(warning.contains("Mac L2") && warning.contains(a.id) && warning.contains("拦截"))
            #expect(resolver.conflicts(for: rule).contains(.advancedTriggerWarning(warning)))
        }
        for action in [FirmwareAction.consumer(4), .layerSwitch(.momentary, targetLayer: 4)] {
            resolver.firmware = [.init(keyID: a.id, layer: .base, action: action)]
            let result = resolver.resolve(a)
            #expect(result.hasAdvancedTrigger && result.firmwareAction == action)
            #expect(result.primaryOutputKey == nil && result.advancedConflict == nil)
        }
    }

    @Test func socdDetectsReusedKeysAndSelfPairsWithinOneLayer() {
        let pair = SOCDPair(id: "ad", keyA: a.id, keyB: d.id, resolution: .neutral)
        var other = SOCDPair(id: "db", keyA: d.id, keyB: b.id, resolution: .lastInputPriority, layer: .layer(4))
        #expect(validateSOCDPairs([pair, other]).isEmpty)
        other.layer = .base
        #expect(validateSOCDPairs([pair, other]).contains { $0.contains(d.id) && $0.contains("重复") })
        other.keyA = b.id
        #expect(validateSOCDPairs([other]).contains { $0.contains(b.id) && $0.contains("自身") })
        let resolver = MappingResolver(layout: layout, socdPairs: [pair])
        #expect(resolver.resolve(d).hasAdvancedTrigger)
    }

    private struct TestDevice: KeyboardDevice {
        let template: KeyboardTemplate
        let identity: DeviceIdentity
        func readStatus() -> DeviceStatus { DeviceStatus() }
        func capability<C>(_ type: C.Type) -> C? { nil }
    }

    @MainActor @Test func dedicatedReceiverUsesTransportIdentityWhileOmniAndUnknownAreBlocked() throws {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var template = try #require(registry.load().templates.first { $0.id == "asus.rog.azoth-extreme.ansi" })
        let omni = try #require(template.matches.first { $0.link == .receiver })
        #expect(omni.resolvedReceiverTopology == .sharedMultiDevice)
        #expect(GenericMacDevice.connection(transport: "USB", vid: omni.vid, pid: omni.pid,
                                            rules: template.matches) == .receiver)
        let usb = try #require(template.matches.first { $0.link == .wired })
        #expect(GenericMacDevice.connection(transport: "USB", vid: usb.vid, pid: usb.pid,
                                            rules: template.matches) == .wired)
        template.firmwareLayers = layers
        let studio = StudioModel(workspaceNotifications: NotificationCenter())
        studio.demo = false
        func target(_ topology: ReceiverTopology?) -> HidutilTarget? {
            let identity = DeviceIdentity(link: .receiver, vid: 11, pid: 22, serial: nil,
                                          transportProductID: 33, locationID: 44, receiverTopology: topology)
            let choice = StudioModel.DeviceChoice(id: UUID(), device: TestDevice(template: template, identity: identity))
            studio.choices = [choice]
            studio.selection = choice.id
            return studio.hidutilTarget
        }
        #expect(target(nil) == nil)
        #expect(target(omni.resolvedReceiverTopology) == nil)
        let dedicated = try #require(target(.dedicatedSingleDevice))
        #expect(dedicated == HidutilTarget(vendorID: 11, productID: 33, locationID: 44))
        #expect(try HidutilRemapper.matchingJSON(for: dedicated).contains(#""LocationID":44"#))
        let sameModel = HidutilTarget(vendorID: 11, productID: 33, locationID: 55)
        let mappings = [HidutilMapping(sourceUsage: 4, destinationUsage: 5)]
        studio.remapConfig.hidutilRules = [.init(target: sameModel, mappings: mappings)]
        #expect(studio.storedSystemMappings.isEmpty)
        studio.remapConfig.hidutilRules.append(.init(target: dedicated, mappings: mappings))
        #expect(studio.storedSystemMappings == mappings)
        #expect(studio.resolver(layout).layers == layers)
    }
}
