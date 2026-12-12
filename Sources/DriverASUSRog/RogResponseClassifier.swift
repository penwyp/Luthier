import HIDTransport

public struct RogResponseClassifier: ResponseClassifier {
    public init() {}

    public func classify(payload: [UInt8], expectedPrefix: [UInt8]) -> ResponseDisposition {
        if payload.starts(with: [0xff, 0xaa]) { return .nak }
        return PrefixResponseClassifier().classify(payload: payload, expectedPrefix: expectedPrefix)
    }
}
