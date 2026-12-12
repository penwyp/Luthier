import Foundation
import KeyboardKit

public struct OledSlotSyncItem: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case pending
        case uploading(OledUploadProgress, etaSeconds: Double?)
        case succeeded
        case cancelled
        case failed(String)
    }

    public var id: String { slotID }
    public let slotID: String
    public let assetID: String
    public let assetName: String
    public var state: State

    public init(slotID: String, assetID: String, assetName: String, state: State = .pending) {
        self.slotID = slotID
        self.assetID = assetID
        self.assetName = assetName
        self.state = state
    }
}

public struct OledSyncJob: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var items: [OledSlotSyncItem]

    public init(id: UUID = UUID(), items: [OledSlotSyncItem]) {
        self.id = id
        self.items = items
    }
}
