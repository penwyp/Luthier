import HIDTransport

public struct VgnResponseClassifier: ResponseClassifier {
    private let table: VgnCommandTable

    public init(commandTable: VgnCommandTable = VgnWireProfile.v98ProV4) {
        table = commandTable
    }

    public func classify(payload: [UInt8], expectedPrefix: [UInt8]) -> ResponseDisposition {
        guard case .verified = table.verificationState, let marker = payload.first else { return .unrelated }
        if marker == table.event { return .unsolicited }
        guard expectedPrefix.count == 1 + VgnPacket.correlationSize, expectedPrefix.first == table.ack,
              payload.dropFirst().starts(with: expectedPrefix.dropFirst()) else { return .unrelated }
        if marker == table.nak { return .nak }
        return marker == table.ack ? .matched : .unrelated
    }
}
