public enum PolicyError: Error, Sendable, Equatable, CustomStringConvertible {
    case forbidden(endpoint: EndpointDescriptor, frameHex: String, reason: String)

    public var description: String {
        switch self {
        case let .forbidden(endpoint, frameHex, reason):
            "Forbidden HID frame on \(endpoint.role.rawValue) [\(frameHex)]: \(reason)"
        }
    }
}

public struct FramePolicy: Sendable {
    public typealias Decision = @Sendable (EndpointDescriptor, [UInt8]) -> String?

    private let denyReason: Decision
    private let allowRejection: Decision

    public init(denyReason: @escaping Decision, allowRejection: @escaping Decision) {
        self.denyReason = denyReason
        self.allowRejection = allowRejection
    }

    public func check(endpoint: EndpointDescriptor, frame: [UInt8]) throws {
        let rejection = denyReason(endpoint, frame) ?? allowRejection(endpoint, frame)
        if let rejection {
            let hex = frame.map { byte in
                let digits = String(byte, radix: 16, uppercase: true)
                return byte < 16 ? "0" + digits : digits
            }.joined(separator: " ")
            throw PolicyError.forbidden(endpoint: endpoint, frameHex: hex, reason: rejection)
        }
    }
}
