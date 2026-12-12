import DriverASUSRog
import Foundation
import HIDTransport
import KeyboardKit
import os
import Testing

struct PolicyTests {
    private let command = EndpointDescriptor(role: .command, usagePage: 0xff00, usage: 1,
                                             reportId: nil, reportSize: 64)
    private let receiver = EndpointDescriptor(role: .receiver, usagePage: 0xff02, usage: 1,
                                              reportId: 1, reportSize: 64)
    private let deniedPrefixes: [[UInt8]] = [
        [0xb0], [0xa2], [0x50, 0x40], [0x50, 0x60], [0x50, 0x61], [0x80],
        [0x51, 0x52], [0x51, 0x42], [0x51, 0x56], [0x51, 0x37],
        [0x51, 0x18], [0x51, 0x26], [0x53], [0x54], [0x51, 0x30], [0x51, 0x35], [0x51, 0x41],
        [0x75], [0x51, 0x62], [0x51, 0x63], [0x6c], [0xc0, 0x82], [0xc0, 0x83], [0xc1], [0xe0], [0x52],
        [0x51, 0x21], [0x51, 0x22], [0x51, 0x23], [0x51, 0x24], [0x51, 0x2d],
        [0x51, 0x4f], [0x51, 0x50], [0x51, 0x51], [0x51, 0x54], [0x51, 0x55], [0x51, 0x57],
        [0x51, 0x58], [0x51, 0x59], [0x51, 0x5a], [0x51, 0x5b], [0x51, 0x5c], [0x51, 0x61],
        [0x67, 0, 0, 0, 3, 1],
    ]

    @Test func everyDenyHasAnExplicitReasonAndTakesPrecedence() throws {
        let policy = try rogPolicy()
        for prefix in deniedPrefixes {
            for endpoint in [command, receiver] {
                let frame = prefix + [0, 0, 0, 0]
                do {
                    try policy.check(endpoint: endpoint, frame: frame)
                    Issue.record("Allowed forbidden prefix \(prefix)")
                } catch let PolicyError.forbidden(deniedEndpoint, hex, reason) {
                    #expect(deniedEndpoint == endpoint)
                    #expect(hex.hasPrefix(prefix.map { String(format: "%02X", $0) }.joined(separator: " ")))
                    #expect(!reason.contains("allow-list"))
                    #expect(!reason.contains("permits paired list"))
                }
            }
        }

        let allowCalls = OSAllocatedUnfairLock(initialState: 0)
        let denyFirst = FramePolicy(denyReason: { _, _ in "hard stop" }, allowRejection: { _, _ in
            allowCalls.withLock { $0 += 1 }
            return nil
        })
        #expect(throws: PolicyError.forbidden(endpoint: command, frameHex: "B0", reason: "hard stop")) {
            try denyFirst.check(endpoint: command, frame: [0xb0])
        }
        #expect(allowCalls.withLock { $0 } == 0)
    }

    @Test func documentedAllowListAndParameterBoundaries() throws {
        let policy = try rogPolicy()
        let reads: [[UInt8]] = [
            [0x12, 0], [0x12, 1], [0x12, 3], [0x12, 0x12], [0x12, 0x14, 2], [0x12, 0x15], [0x12, 0x16],
            [0x21, 0], [0x22, 1], [0x23, 0], [0x23, 4], [0x24, 0], [0x24, 3], [0x27, 0],
        ]
        let writes: [[UInt8]] = [
            [0x74, 0, 0, 0, 0], [0x74, 0, 0, 0, 1], [0x50, 0x55],
            [0x51, 0, 0, 0, 6], [0x51, 0x0c, 0, 0, 100], [0x51, 0x20, 31, 0x9f, 110, 0],
            [0x51, 0x2c, 4, 2, 20, 80, 0, 0, 1, 2, 0, 1, 2, 3, 100, 4, 5, 6], [0x51, 0x31, 0, 0, 3], [0x51, 0x38, 0, 0, 255],
            [0x51, 0x39, 0, 0, 2], [0x51, 0x3a, 0, 0, 50], [0x51, 0x60, 0, 0, 0, 1],
            [0x61, 0, 0, 0, 5], [0x61, 1, 0, 0, 1, 0, 0, 0], [0x61, 2, 0, 0, 0, 0, 1], [0x61, 3],
            [0x6b, 1, 0, 0, 1, 0, 0, 0], [0x6b, 2, 0, 0, 0, 0, 1], [0x6b, 3], [0x6b, 4, 0, 0, 5],
            [0x63, 0], [0x64, 0], [0x65, 0], [0x66, 0],
            [0x67, 0, 0, 0, 0, 0], [0x67, 0, 0, 0, 2, 3], [0x67, 1], [0x67, 2],
            [0x68, 0, 0, 0, 100], [0x69, 0, 0, 0, 1], [0x6a, 0, 0, 0, 4, 1], [0x6a, 1, 0, 0, 4],
            [0x71, 0, 0, 0, 7, 1], [0x71, 1, 0, 0, 7, 164, 0, 0, 0], [0x71, 2, 0, 0, 7],
        ]
        for frame in reads + writes { try policy.check(endpoint: command, frame: frame) }

        let ledIDs: [UInt8] = [0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80, 88, 96, 1]
        let maxLEDs = try #require(try RogFrame.directColors(ledIDs.map { ($0, RGB(1, 2, 3)) }).first)
        try policy.check(endpoint: command, frame: maxLEDs)
        let invalid: [[UInt8]] = [
            [], [0xff], [0x12, 2], [0x12, 0x14, 3], [0x23, 5], [0x24, 4], [0x74, 0],
            [0x74, 0, 0, 0, 2], [0x74, 0, 1, 0, 1], [0xc0, 0x81, 0, 0], [0xc0, 0x81, 15, 0],
            [0xc0, 0x81, 1, 0, 255, 0, 0, 0], [0xc0, 0x81, 1, 0, 0, 0],
            [0xc0, 0x81, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0], [0x67, 0, 0, 0, 3, 0],
            [0x67, 0, 0, 0, 2, 4], [0x51, 0x2c, 4, 2, 20, 80, 0, 0], [0x51, 0x2c, 10, 0, 0, 0, 0, 0], [0x69, 0, 0, 0, 2],
            [0x61, 0, 0, 0, 6], [0x6b, 0], [0x6a, 1, 0, 0, 5], [0xa0, 0],
        ]
        for frame in invalid {
            #expect(throws: PolicyError.self) { try policy.check(endpoint: command, frame: frame) }
        }
        try policy.check(endpoint: receiver, frame: [0xa0, 0])
        try policy.check(endpoint: receiver, frame: [0xa1, 0])
        #expect(throws: PolicyError.self) { try policy.check(endpoint: receiver, frame: [0x12, 0]) }
        let events = EndpointDescriptor(role: .events, usagePage: 0xffc0, usage: 1, reportId: 3, reportSize: 21)
        #expect(throws: PolicyError.self) { try policy.check(endpoint: events, frame: [0x12, 0]) }
    }

    @Test func noDeniedFrameIsEmittedEvenInBatch() async throws {
        let emitted = OSAllocatedUnfairLock(initialState: 0)
        let sim = SimTransport(endpoints: [command], policy: try rogPolicy()) { _, _ in
            emitted.withLock { $0 += 1 }
            return []
        }
        await #expect(throws: PolicyError.self) { try await sim.send(role: .command, payload: [0xb0, 0]) }
        await #expect(throws: PolicyError.self) {
            try await sim.requestBatch(role: .command, payloads: [[0x12, 0], [0x50, 0x40]], expectPrefix: [0x12, 0],
                                       timeout: .seconds(1))
        }
        #expect(emitted.withLock { $0 } == 0)
        try await sim.send(role: .command, payload: [0x12, 0])
        #expect(emitted.withLock { $0 } == 1)
    }

    private func rogPolicy() throws -> FramePolicy {
        let registry = TemplateRegistry(overrideDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return RogFramePolicy.make(template: try #require(try registry.load().templates.first))
    }
}
