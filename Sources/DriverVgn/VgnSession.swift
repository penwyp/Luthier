import Foundation
import KeyboardKit
import HIDTransport

public enum VgnError: Error, Sendable, Equatable, LocalizedError, CustomStringConvertible {
    case pendingCapture

    public var description: String { VgnWireProfile.pendingMessage }
    public var errorDescription: String? { description }
}

/// The injected envelope is a simulator contract. A capture reference provided by
/// the caller is never sufficient to enable it on an IOKit transport.
struct VgnSession: Sendable {
    let table: VgnCommandTable
    private let endpoint: EndpointDescriptor
    private let transport: any HIDTransport
    private let policy: FramePolicy
    private let classifier: VgnResponseClassifier

    init(template: KeyboardTemplate, rule: DeviceMatchRule, transport: any HIDTransport,
         table: VgnCommandTable) throws {
        try VgnFramePolicy.validate(template: template)
        guard template.matches.contains(rule) else { throw TransportError.invalidTemplate }
        if case .verified = table.verificationState, !(transport is SimTransport) {
            throw VgnError.pendingCapture
        }
        self.table = table
        self.endpoint = try table.endpoint(for: rule)
        self.transport = transport
        self.policy = VgnFramePolicy.make(template: template, commandTable: table)
        self.classifier = VgnResponseClassifier(commandTable: table)
    }

    func exchange(_ command: VgnCommand, transaction: UInt16, body: [UInt8],
                  progress: (@Sendable (OledUploadProgress) -> Void)?) async throws -> [UInt8] {
        guard case .verified = table.verificationState, let opcode = table.opcodes[command], let ack = table.ack else {
            throw VgnError.pendingCapture
        }
        let capacity = endpoint.payloadSize - VgnPacket.headerSize
        let count = body.isEmpty ? 1 : (body.count - 1) / capacity + 1
        guard count <= UInt16.max else { throw TransportError.invalidReportSize }
        let start = ContinuousClock.now
        progress?(.init(completedPackets: 0, totalPackets: count, packetsPerSecond: 0))
        var response: [UInt8] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let part = body[(index * capacity)..<min((index + 1) * capacity, body.count)]
            let correlation = [opcode] + littleEndian(Int(transaction)) + littleEndian(index)
            let frame = correlation + littleEndian(count) + littleEndian(part.count) + part
            try policy.check(endpoint: endpoint, frame: frame)
            let prefix = [ack] + correlation
            let reply: [UInt8]
            switch endpoint.reportType {
            case .feature:
                try await transport.sendFeature(role: .command, payload: frame)
                let report = try await transport.getFeature(role: .command, reportID: endpoint.reportId,
                                                            length: endpoint.reportSize)
                reply = Array(report.dropFirst(endpoint.reportId == nil ? 0 : 1))
            case .output:
                reply = try await transport.request(role: .command, payload: frame, expectPrefix: prefix)
            case .input:
                throw TransportError.invalidRequest
            }
            response = try VgnPacket.reply(reply, prefix: prefix, classifier: classifier)
            guard response.isEmpty || (index == count - 1 && !command.hasBody && command != .commit) else {
                throw TransportError.invalidRequest
            }
            if let progress {
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                progress(.init(completedPackets: index + 1, totalPackets: count,
                               packetsPerSecond: Double(index + 1) / max(seconds, 0.001)))
            }
        }
        return response
    }
}
