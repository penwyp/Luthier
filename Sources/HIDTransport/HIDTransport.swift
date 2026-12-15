import Foundation
import KeyboardKit

public enum TransportError: Error, Equatable, Sendable {
    case missingEndpoint(EndpointRole)
    case invalidReportSize
    case invalidRequest
    case io(Int32)
    case enumeration(Int32)
    case opening(EndpointRole, Int32)
    case timeout
    case nak
    case disconnected
    case ambiguousEndpoint
    case invalidTemplate
}

public enum ResponseDisposition: Sendable, Equatable {
    case matched, nak
    /// Deliver the report to input subscribers without completing the request.
    case unsolicited
    /// Ignore stale or irrelevant reports.
    case unrelated
}

public protocol ResponseClassifier: Sendable {
    func classify(payload: [UInt8], expectedPrefix: [UInt8]) -> ResponseDisposition
}

public struct PrefixResponseClassifier: ResponseClassifier {
    public init() {}

    public func classify(payload: [UInt8], expectedPrefix: [UInt8]) -> ResponseDisposition {
        guard !expectedPrefix.isEmpty, !payload.isEmpty else { return .unrelated }
        return payload.starts(with: expectedPrefix) ? .matched : .unsolicited
    }
}

public enum TimeoutRecoveryPolicy: Sendable, Equatable {
    case markUnsynchronized
    /// Includes the initial attempt. Only opt in for idempotent or transaction-tagged protocols.
    case retryWithResync(maxAttempts: Int)
}

public protocol HIDTransport: Sendable {
    func send(role: EndpointRole, payload: [UInt8]) async throws
    func sendFeature(role: EndpointRole, payload: [UInt8]) async throws
    /// The buffer length and returned bytes include the ID for numbered reports.
    func getFeature(role: EndpointRole, reportID: UInt8?, length: Int) async throws -> [UInt8]
    func request(role: EndpointRole, payload: [UInt8], expectPrefix: [UInt8], timeout: Duration) async throws -> [UInt8]
    func requestBatch(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8], timeout: Duration) async throws -> [UInt8]
    func inputs(role: EndpointRole) async -> AsyncStream<[UInt8]>
}

public extension HIDTransport {
    func sendFeature(role: EndpointRole, payload: [UInt8]) async throws {
        throw TransportError.invalidRequest
    }

    func getFeature(role: EndpointRole, reportID: UInt8?, length: Int) async throws -> [UInt8] {
        throw TransportError.invalidRequest
    }

    func request(role: EndpointRole, payload: [UInt8], expectPrefix: [UInt8]) async throws -> [UInt8] {
        try await request(role: role, payload: payload, expectPrefix: expectPrefix, timeout: .seconds(1))
    }
}

public enum ReportFraming {
    public static func output(_ payload: [UInt8], endpoint: EndpointDescriptor) throws -> [UInt8] {
        guard (1...4096).contains(endpoint.payloadSize), payload.count <= endpoint.payloadSize else {
            throw TransportError.invalidReportSize
        }
        var report: [UInt8] = endpoint.reportId.map { [$0] } ?? []
        report += payload
        report += [UInt8](repeating: 0, count: endpoint.reportSize - report.count)
        return report
    }

    public static func input(_ report: [UInt8], reportID: UInt32, endpoint: EndpointDescriptor) -> [UInt8]? {
        guard !report.isEmpty, report.count <= (endpoint.inputReportSize ?? endpoint.reportSize) else { return nil }
        if let id = endpoint.reportId {
            guard reportID == UInt32(id), report.first == id, report.count > 1 else { return nil }
            return Array(report.dropFirst())
        }
        return reportID == 0 ? report : nil
    }
}

struct InputReport: Sendable {
    let role: EndpointRole
    let payload: [UInt8]
    // Timestamp in the HID callback, before the queue hop to the session actor.
    let receivedAt = ContinuousClock.now
}

/// Only policy-checked, framed bytes may reach a physical or simulated write.
struct PreparedReport: Sendable {
    let endpoint: EndpointDescriptor
    let bytes: [UInt8]

    fileprivate init(endpoint: EndpointDescriptor, payload: [UInt8], policy: FramePolicy) throws {
        try policy.check(endpoint: endpoint, frame: payload)
        guard endpoint.reportType != .input else { throw TransportError.invalidRequest }
        self.endpoint = endpoint
        bytes = try ReportFraming.output(payload, endpoint: endpoint)
    }
}

actor ReportSession {
    private struct Pending {
        let id: UUID
        let startedAt: ContinuousClock.Instant
        let role: EndpointRole
        let prefix: [UInt8]
        let continuation: CheckedContinuation<[UInt8], Error>
        let timer: Task<Void, Never>
    }

    typealias Output = @Sendable (PreparedReport) throws -> [InputReport]
    private let endpoints: [EndpointRole: EndpointDescriptor]
    private let policy: FramePolicy
    private let classifier: any ResponseClassifier
    private let timeoutRecovery: TimeoutRecoveryPolicy
    private let readFeature: SimTransport.FeatureResponder
    private let output: Output
    private let gate = AsyncGate()
    private var pending: Pending?
    private var unsynchronized = Set<EndpointRole>()
    private var subscribers: [EndpointRole: [UUID: AsyncStream<[UInt8]>.Continuation]] = [:]
    private var closed = false

    init(endpoints: [EndpointDescriptor], policy: FramePolicy, classifier: any ResponseClassifier,
         timeoutRecovery: TimeoutRecoveryPolicy, readFeature: @escaping SimTransport.FeatureResponder,
         output: @escaping Output) {
        self.endpoints = Dictionary(endpoints.map { ($0.role, $0) }, uniquingKeysWith: { first, _ in first })
        self.policy = policy
        self.classifier = classifier
        self.timeoutRecovery = timeoutRecovery
        self.readFeature = readFeature
        self.output = output
    }

    nonisolated func send(role: EndpointRole, payload: [UInt8], feature: Bool = false) async throws {
        try await gate.perform { try await self.sendOne(role: role, payload: payload, feature: feature) }
    }

    nonisolated func getFeature(role: EndpointRole, reportID: UInt8?, length: Int) async throws -> [UInt8] {
        try await gate.perform {
            try await self.readOne(role: role, reportID: reportID, length: length)
        }
    }

    nonisolated func request(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8],
                             timeout: Duration) async throws -> [UInt8] {
        try await gate.perform {
            try await self.exchange(role: role, payloads: payloads, expectPrefix: expectPrefix, timeout: timeout)
        }
    }

    private func endpoint(for role: EndpointRole, feature: Bool) throws -> EndpointDescriptor {
        guard !closed else { throw TransportError.disconnected }
        guard var endpoint = endpoints[role] else { throw TransportError.missingEndpoint(role) }
        if feature {
            endpoint.reportType = .feature
            endpoint.reportSize = endpoint.featureReportSize ?? endpoint.reportSize
        }
        return endpoint
    }

    private func readOne(role: EndpointRole, reportID: UInt8?, length: Int) throws -> [UInt8] {
        let endpoint = try endpoint(for: role, feature: true)
        guard (1...4096).contains(length), length <= endpoint.reportSize else {
            throw TransportError.invalidReportSize
        }
        let bytes = try readFeature(endpoint, reportID, length)
        guard !bytes.isEmpty, bytes.count <= length else { throw TransportError.invalidReportSize }
        if let reportID, bytes.first != reportID { throw TransportError.invalidRequest }
        return bytes
    }

    private func prepare(_ payload: [UInt8], role: EndpointRole, feature: Bool = false) throws -> PreparedReport {
        try PreparedReport(endpoint: endpoint(for: role, feature: feature), payload: payload, policy: policy)
    }

    private func sendOne(role: EndpointRole, payload: [UInt8], feature: Bool) throws {
        for input in try output(prepare(payload, role: role, feature: feature)) { receive(input) }
    }

    private func exchange(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8],
                          timeout: Duration) async throws -> [UInt8] {
        guard !payloads.isEmpty, !expectPrefix.isEmpty, timeout > .zero else { throw TransportError.invalidRequest }
        guard !unsynchronized.contains(role) else { throw TransportError.disconnected }
        var attempt = 1
        while true {
            try Task.checkCancellation()
            // Recheck the entire batch, including any dynamic policy, before every transmission.
            let reports = try payloads.map { try prepare($0, role: role) }
            do {
                return try await transmit(reports, role: role, expectPrefix: expectPrefix, timeout: timeout)
            } catch TransportError.timeout {
                guard case let .retryWithResync(maxAttempts) = timeoutRecovery, attempt < maxAttempts else {
                    throw TransportError.timeout
                }
                attempt += 1
            }
        }
    }

    private func transmit(_ reports: [PreparedReport], role: EndpointRole, expectPrefix: [UInt8],
                          timeout: Duration) async throws -> [UInt8] {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let startedAt = ContinuousClock.now
                let deadline = startedAt + timeout
                let timer = Task { [weak self] in
                    do {
                        try await Task.sleep(until: deadline, clock: .continuous)
                        await self?.abort(id: id, error: TransportError.timeout)
                    } catch {}
                }
                pending = Pending(id: id, startedAt: startedAt, role: role, prefix: expectPrefix,
                                  continuation: continuation, timer: timer)
                do {
                    var inputs: [InputReport] = []
                    for report in reports {
                        try Task.checkCancellation()
                        inputs += try output(report)
                    }
                    for input in inputs { receive(input) }
                } catch {
                    abort(id: id, error: error)
                }
            }
        } onCancel: {
            Task { await self.abort(id: id, error: CancellationError()) }
        }
    }

    func receive(_ report: InputReport) {
        guard !closed else { return }
        // A callback already buffered before a retry cannot acknowledge the new attempt.
        if let pending, pending.role == report.role, report.receivedAt >= pending.startedAt {
            switch classifier.classify(payload: report.payload, expectedPrefix: pending.prefix) {
            case .nak:
                complete(pending, result: .failure(TransportError.nak), rejection: report.payload)
                return
            case .matched:
                complete(pending, result: .success(report.payload))
                return
            case .unsolicited: break
            case .unrelated: return
            }
        }
        for continuation in subscribers[report.role, default: [:]].values {
            continuation.yield(report.payload)
        }
    }

    func inputs(role: EndpointRole) -> AsyncStream<[UInt8]> {
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .bufferingNewest(128))
        guard !closed, endpoints[role] != nil else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        subscribers[role, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(role: role, id: id) }
        }
        return stream
    }

    private func removeSubscriber(role: EndpointRole, id: UUID) {
        subscribers[role]?.removeValue(forKey: id)
    }

    private func abort(id: UUID, error: Error) {
        guard let pending, pending.id == id else { return }
        // Without protocol-level correlation a late echo could satisfy a subsequent request.
        if timeoutRecovery == .markUnsynchronized || error as? TransportError != .timeout {
            unsynchronized.insert(pending.role)
        }
        complete(pending, result: .failure(error))
    }

    private func complete(_ pending: Pending, result: Result<[UInt8], Error>, rejection: [UInt8]? = nil) {
        self.pending = nil
        pending.timer.cancel()
        if case let .failure(error) = result, !(error is CancellationError) {
            // Only protocol headers belong in diagnostics, never arbitrary HID reports.
            func header(_ bytes: [UInt8]) -> String {
                bytes.prefix(4).map { String(format: "%02X", $0) }.joined(separator: " ")
            }
            var fields = [
                "role": pending.role.rawValue, "expectedPrefix": header(pending.prefix),
                "elapsed": String(describing: pending.startedAt.duration(to: .now)),
                "error": String(describing: error)
            ]
            if let rejection {
                fields["replyPrefix"] = header(rejection)
                fields["replyBytes"] = String(rejection.count)
            }
            StudioLogger.shared.log("hid.requestFailed", fields)
        }
        pending.continuation.resume(with: result)
    }

    func close() {
        closed = true
        if let pending { complete(pending, result: .failure(TransportError.disconnected)) }
        for group in subscribers.values {
            for continuation in group.values { continuation.finish() }
        }
        subscribers.removeAll()
    }
}

public final class SimTransport: HIDTransport {
    public typealias Responder = @Sendable (EndpointDescriptor, [UInt8]) throws -> [[UInt8]]
    public typealias FeatureResponder = @Sendable (EndpointDescriptor, UInt8?, Int) throws -> [UInt8]
    private let session: ReportSession

    /// The responder receives both Output and Set Feature writes. Get Feature reads use featureResponder.
    public init(endpoints: [EndpointDescriptor], policy: FramePolicy,
                classifier: any ResponseClassifier = PrefixResponseClassifier(),
                timeoutRecovery: TimeoutRecoveryPolicy = .markUnsynchronized,
                responder: @escaping Responder = { _, _ in [] },
                featureResponder: @escaping FeatureResponder = { _, _, _ in throw TransportError.invalidRequest }) {
        session = ReportSession(endpoints: endpoints, policy: policy, classifier: classifier,
                                timeoutRecovery: timeoutRecovery, readFeature: featureResponder) { report in
            let endpoint = report.endpoint
            let payload = endpoint.reportId == nil ? report.bytes : Array(report.bytes.dropFirst())
            return try responder(endpoint, payload).map { InputReport(role: endpoint.role, payload: $0) }
        }
    }

    public func send(role: EndpointRole, payload: [UInt8]) async throws {
        try await session.send(role: role, payload: payload)
    }

    public func sendFeature(role: EndpointRole, payload: [UInt8]) async throws {
        try await session.send(role: role, payload: payload, feature: true)
    }

    public func getFeature(role: EndpointRole, reportID: UInt8?, length: Int) async throws -> [UInt8] {
        try await session.getFeature(role: role, reportID: reportID, length: length)
    }

    public func request(role: EndpointRole, payload: [UInt8], expectPrefix: [UInt8],
                        timeout: Duration) async throws -> [UInt8] {
        try await requestBatch(role: role, payloads: [payload], expectPrefix: expectPrefix, timeout: timeout)
    }

    public func requestBatch(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8],
                             timeout: Duration) async throws -> [UInt8] {
        try await session.request(role: role, payloads: payloads, expectPrefix: expectPrefix, timeout: timeout)
    }

    public func inputs(role: EndpointRole) async -> AsyncStream<[UInt8]> { await session.inputs(role: role) }

    public func inject(role: EndpointRole, payload: [UInt8]) async {
        await session.receive(InputReport(role: role, payload: payload))
    }

    deinit {
        let session = self.session
        Task { await session.close() }
    }
}
