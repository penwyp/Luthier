import DriverASUSRog
@testable import HIDTransport
import KeyboardKit
import os
import Testing

struct HIDTransportPolicyTests {
    private let command = EndpointDescriptor(role: .command, usagePage: 0xff10, usage: 1, reportId: 7,
                                             reportSize: 32, featureReportSize: 4)
    private let allow = FramePolicy(denyReason: { _, _ in nil }, allowRejection: { _, _ in nil })

    @Test func featureReadsAndWritesUseTheNumberedFeatureReport() async throws {
        let writes = OSAllocatedUnfairLock(initialState: [[UInt8]]())
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let policy = FramePolicy(denyReason: { _, _ in nil }, allowRejection: { endpoint, frame in
            endpoint.reportType == .feature && frame.first == 0x11 ? nil : "forbidden"
        })
        let sim: any HIDTransport = SimTransport(endpoints: [command], policy: policy) { endpoint, bytes in
            #expect(endpoint.reportSize == 4)
            writes.withLock { $0.append(bytes) }
            return []
        } featureResponder: { endpoint, id, length in
            #expect(endpoint.reportType == .feature && id == 7 && length == 4)
            reads.withLock { $0 += 1 }
            return [7, 0x22, 0x33]
        }
        try await sim.sendFeature(role: .command, payload: [0x11, 0x22])
        #expect(try await sim.getFeature(role: .command, reportID: 7, length: 4) == [7, 0x22, 0x33])
        await #expect(throws: PolicyError.self) { try await sim.sendFeature(role: .command, payload: [0x12]) }
        await #expect(throws: TransportError.invalidReportSize) {
            try await sim.sendFeature(role: .command, payload: [0x11, 1, 2, 3])
        }
        for size in [0, 5] {
            await #expect(throws: TransportError.invalidReportSize) {
                _ = try await sim.getFeature(role: .command, reportID: 7, length: size)
            }
        }
        #expect(writes.withLock { $0 } == [[0x11, 0x22, 0]])
        #expect(reads.withLock { $0 } == 1)
    }

    @Test func onlyTheRogClassifierTreatsItsNakAsAnError() async throws {
        let nak: [UInt8] = [0xff, 0xaa, 0]
        let responder: SimTransport.Responder = { _, _ in [nak, [1, 2]] }
        let generic = SimTransport(endpoints: [command], policy: allow, responder: responder)
        #expect(try await generic.request(role: .command, payload: [1], expectPrefix: [1]) == [1, 2])
        #expect(PrefixResponseClassifier().classify(payload: nak, expectedPrefix: [0xff]) == .matched)
        let rog = SimTransport(endpoints: [command], policy: allow, classifier: RogResponseClassifier(),
                               responder: responder)
        await #expect(throws: TransportError.nak) {
            _ = try await rog.request(role: .command, payload: [1], expectPrefix: [0xff])
        }
    }

    @Test func customClassifierSeparatesEventsFromUnrelatedTraffic() async throws {
        struct Classifier: ResponseClassifier {
            func classify(payload: [UInt8], expectedPrefix: [UInt8]) -> ResponseDisposition {
                switch payload.first {
                case 2: .unsolicited
                case 3: .matched
                default: .unrelated
                }
            }
        }
        let sim = SimTransport(endpoints: [command], policy: allow, classifier: Classifier()) { _, _ in
            [[1], [2], [3]]
        }
        var events = await sim.inputs(role: .command).makeAsyncIterator()
        #expect(try await sim.request(role: .command, payload: [1], expectPrefix: [1]) == [3])
        await sim.inject(role: .command, payload: [4])
        #expect(await events.next() == [2])
        #expect(await events.next() == [4])
    }

    @Test func retryRearmsTheRequestAndStopsAtTheAttemptLimit() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let sim = SimTransport(endpoints: [command], policy: allow, timeoutRecovery: .retryWithResync(maxAttempts: 2)) {
            _, bytes in
            let attempt = attempts.withLock {
                $0 += 1
                return $0
            }
            return attempt == 2 || attempt == 5 ? [[bytes[0], 42]] : []
        }
        func request(_ id: UInt8) async throws -> [UInt8] {
            try await sim.request(role: .command, payload: [id], expectPrefix: [id], timeout: .milliseconds(10))
        }
        #expect(try await request(1) == [1, 42])
        await #expect(throws: TransportError.timeout) { _ = try await request(2) }
        #expect(attempts.withLock { $0 } == 4)
        #expect(try await request(3) == [3, 42])
    }

    @Test func retryCannotConsumeAReplyQueuedDuringThePreviousAttempt() async throws {
        let queued = OSAllocatedUnfairLock<InputReport?>(initialState: nil)
        let session = ReportSession(endpoints: [command], policy: allow, classifier: PrefixResponseClassifier(),
                                    timeoutRecovery: .retryWithResync(maxAttempts: 2),
                                    readFeature: { _, _, _ in [] }) { _ in
            queued.withLock { previous in
                if let previous { return [previous, InputReport(role: .command, payload: [1, 42])] }
                previous = InputReport(role: .command, payload: [1, 99])
                return []
            }
        }
        let reply = try await session.request(role: .command, payloads: [[1]], expectPrefix: [1],
                                              timeout: .milliseconds(10))
        #expect(reply == [1, 42])
    }

    @Test func probeMatchesReportTypeCapacityAndInterface() {
        let entry = HIDProbeEntry(vid: 1, pid: 2, productName: "Board Pro", manufacturer: nil, transport: "USB",
                                  maskedSerial: nil, hasSerial: false, locationID: nil, interfaceNumber: 3,
                                  primaryUsagePage: command.usagePage, primaryUsage: command.usage,
                                  maxInputReportSize: 32, maxOutputReportSize: 0, maxFeatureReportSize: 64)
        var endpoint = command
        endpoint.reportType = .feature
        var rule = DeviceMatchRule(link: .receiver, vid: 1, pid: 2, endpoints: [endpoint],
                                   receiverTopology: .dedicatedSingleDevice, productNameContains: ["PRO"],
                                   interfaceNumber: 3)
        #expect(entry.matches(rule: rule, endpoint: endpoint, schema: 2))
        rule.interfaceNumber = 4
        #expect(!entry.matches(rule: rule, endpoint: endpoint, schema: 2))
        endpoint.interfaceNumber = 3
        #expect(entry.matches(rule: rule, endpoint: endpoint, schema: 2))
        rule.productNameContains = ["OTHER"]
        #expect(!entry.matches(rule: rule, endpoint: endpoint, schema: 2))
        rule.productNameContains = nil
        endpoint.reportType = .output
        #expect(!entry.matches(rule: rule, endpoint: endpoint, schema: 2))
        endpoint.role = .events
        #expect(entry.matches(rule: rule, endpoint: endpoint, schema: 1))
        endpoint.reportType = .input
        #expect(entry.matches(rule: rule, endpoint: endpoint, schema: 2))
        endpoint.reportSize = 33
        #expect(!entry.matches(rule: rule, endpoint: endpoint, schema: 2))
    }
}
