import Foundation
import KeyboardKit
import MacRemap
import Testing
@testable import LuthierApp

struct MappingResolverTests {
    @Test func downstreamUsesFirmwareOutputAndScopedRulesWin() throws {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let layout = try #require(registry.load().templates.first { $0.capabilities.firmwareKeymap }?.layout)
        let del = try #require(layout.keys.first { $0.macKeyCode == MacKeyCode.forwardDelete })
        let escape = try #require(layout.keys.first { $0.macKeyCode == MacKeyCode.escape })
        let target = try #require(layout.keys.first { $0.id == "KeyA" })
        let code = try #require(escape.fwCode)
        let source = try #require(escape.hidUsage)
        let destination = try #require(target.hidUsage)
        let input = KeyCombo(keyCode: try #require(target.macKeyCode))
        let global = HostRemapRule(input: input, action: .spotlight)
        let scoped = HostRemapRule(input: input, action: .missionControl, appScope: ["editor"])
        var resolver = MappingResolver(layout: layout, firmware: [.init(keyID: del.id, layer: .base, action: .key(code))],
                                       system: [.init(sourceUsage: source, destinationUsage: destination)], running: true)
        resolver.config.l2Enabled = true
        resolver.config.customRules = [global, scoped]
        #expect(resolver.resolve(del).effectiveHIDUsage == source)
        #expect(resolver.resolve(del).effectiveMacKeyCode == input.keyCode)
        #expect(resolver.resolve(del).matchedRuleID == global.id)
        #expect(resolver.mergedInputs(for: del, layer: .base).contains(escape))
        #expect(resolver.conflicts(for: global).contains { conflict in
            if case let .mergedInputs(labels) = conflict { return labels.contains(escape.label) && labels.contains(del.label) }
            return false
        })
        #expect(resolver.highlights(input).isSuperset(of: [del.id, escape.id, target.id]))
        resolver.frontmostBundleID = "editor"
        #expect(resolver.resolve(del).matchedRuleID == scoped.id)
        #expect(resolver.resolve(del).finalAction == .missionControl)
        resolver.postingDenied = true
        #expect(resolver.resolve(del).finalAction == nil)
        resolver.config.customRules[1].action = .disabled
        #expect(resolver.resolve(del).finalAction == .disabled)
        resolver.running = false
        #expect(resolver.resolve(del).finalAction == nil)
    }

    @Test func fnAndDisabledAreDistinctFromBareKey() throws {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let layout = try #require(registry.load().templates.first { $0.capabilities.firmwareKeymap }?.layout)
        let key = try #require(layout.keys.first { $0.macKeyCode == MacKeyCode.escape })
        var resolver = MappingResolver(layout: layout, running: true)
        resolver.config.l2Enabled = true
        resolver.config.customRules = [.init(input: .init(keyCode: MacKeyCode.escape), action: .spotlight)]
        #expect(resolver.resolve(key, layer: .fn).input?.modifiers == .function)
        #expect(resolver.resolve(key, layer: .fn).finalAction == nil)
        resolver.firmware = [.init(keyID: key.id, layer: .base, action: .disabled)]
        #expect(resolver.resolve(key).input == nil)
        #expect(resolver.resolve(key).effectiveHIDUsage == nil)
        #expect(resolver.resolve(key, layer: .fn).firmwareAction == .restoreDefault)
    }
}
