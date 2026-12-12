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

public protocol HIDTransport: Sendable {
    func send(role: EndpointRole, payload: [UInt8]) async throws
    func request(role: EndpointRole, payload: [UInt8], expectPrefix: [UInt8], timeout: Duration) async throws -> [UInt8]
    func requestBatch(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8], timeout: Duration) async throws -> [UInt8]
    func inputs(role: EndpointRole) async -> AsyncStream<[UInt8]>
}

public extension HIDTransport {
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
        guard !report.isEmpty, report.count <= endpoint.reportSize else { return nil }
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
}

actor ReportSession {
    private struct Pending {
        let id: UUID
        let role: EndpointRole
        let prefix: [UInt8]
        let continuation: CheckedContinuation<[UInt8], Error>
        let timer: Task<Void, Never>
    }

    typealias Output = @Sendable (EndpointDescriptor, [UInt8], [UInt8]) throws -> [InputReport]
    private let endpoints: [EndpointRole: EndpointDescriptor]
    private let policy: FramePolicy
    private let output: Output
    private let gate = AsyncGate()
    private var pending: Pending?
    private var unsynchronized = Set<EndpointRole>()
    private var subscribers: [EndpointRole: [UUID: AsyncStream<[UInt8]>.Continuation]] = [:]
    private var closed = false

    init(endpoints: [EndpointDescriptor], policy: FramePolicy, output: @escaping Output) {
        self.endpoints = Dictionary(endpoints.map { ($0.role, $0) }, uniquingKeysWith: { first, _ in first })
        self.policy = policy
        self.output = output
    }

    nonisolated func send(role: EndpointRole, payload: [UInt8]) async throws {
        try await gate.perform { try await self.sendOne(role: role, payload: payload) }
    }

    nonisolated func request(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8],
                             timeout: Duration) async throws -> [UInt8] {
        try await gate.perform {
            try await self.exchange(role: role, payloads: payloads, expectPrefix: expectPrefix, timeout: timeout)
        }
    }

    private struct PreparedReport {
        let endpoint: EndpointDescriptor
        let payload: [UInt8]
        let bytes: [UInt8]
    }

    private func prepare(_ payload: [UInt8], role: EndpointRole) throws -> PreparedReport {
        guard !closed else { throw TransportError.disconnected }
        guard let endpoint = endpoints[role] else { throw TransportError.missingEndpoint(role) }
        try policy.check(endpoint: endpoint, frame: payload)
        return PreparedReport(endpoint: endpoint, payload: payload,
                              bytes: try ReportFraming.output(payload, endpoint: endpoint))
    }

    private func emit(_ report: PreparedReport) throws -> [InputReport] {
        try output(report.endpoint, report.payload, report.bytes)
    }

    private func sendOne(role: EndpointRole, payload: [UInt8]) throws {
        for input in try emit(prepare(payload, role: role)) { receive(input) }
    }

    private func exchange(role: EndpointRole, payloads: [[UInt8]], expectPrefix: [UInt8],
                          timeout: Duration) async throws -> [UInt8] {
        guard !payloads.isEmpty, !expectPrefix.isEmpty, timeout > .zero else { throw TransportError.invalidRequest }
        guard !unsynchronized.contains(role) else { throw TransportError.disconnected }
        // Preflight the whole batch before issuing any reports or starting its ACK timer.
        let reports = try payloads.map { try prepare($0, role: role) }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let deadline = ContinuousClock.now + timeout
                let timer = Task { [weak self] in
                    do {
                        try await Task.sleep(until: deadline, clock: .continuous)
                        await self?.abort(id: id, error: TransportError.timeout)
                    } catch {}
                }
                pending = Pending(id: id, role: role, prefix: expectPrefix, continuation: continuation, timer: timer)
                do {
                    var inputs: [InputReport] = []
                    for report in reports {
                        try Task.checkCancellation()
                        inputs += try emit(report)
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
        if let pending, pending.role == report.role {
            if report.payload.starts(with: [0xff, 0xaa]) {
                complete(pending, result: .failure(TransportError.nak))
                return
            }
            if report.payload.starts(with: pending.prefix) {
                complete(pending, result: .success(report.payload))
                return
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
        // The wire protocol has no transaction IDs. A late echo cannot identify its request.
        unsynchronized.insert(pending.role)
        complete(pending, result: .failure(error))
    }

    private func complete(_ pending: Pending, result: Result<[UInt8], Error>) {
        self.pending = nil
        pending.timer.cancel()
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
    private let session: ReportSession

    public init(endpoints: [EndpointDescriptor], policy: FramePolicy, responder: @escaping Responder = { _, _ in [] }) {
        session = ReportSession(endpoints: endpoints, policy: policy) { endpoint, _, report in
            let payload = endpoint.reportId == nil ? report : Array(report.dropFirst())
            return try responder(endpoint, payload).map { InputReport(role: endpoint.role, payload: $0) }
        }
    }

    public func send(role: EndpointRole, payload: [UInt8]) async throws {
        try await session.send(role: role, payload: payload)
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
