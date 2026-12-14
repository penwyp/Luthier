import CryptoKit
import Foundation
import KeyboardKit

/// The preview, capacity check and upload all consume the same per-clip timeline.
package struct OledPlaybackPlan: Equatable, Sendable {
    package let assets: [OledAssetSummary]
    package let spec: DisplaySpec
    package let timelines: [[OledTimelineStep]]
    package let frameCount: Int
    package var excess: Int { max(0, frameCount - spec.maxFrames) }

    package init(_ assets: [OledAssetSummary], spec: DisplaySpec, stillSeconds: Int = 3) {
        self.assets = assets
        self.spec = spec
        timelines = assets.map { asset in
            let steps = asset.timeline(for: spec)
            guard assets.count > 1, steps.count == 1, let frame = steps.first else { return steps }
            return [.init(sourceIndex: frame.sourceIndex, delayMs: min(60, max(1, stillSeconds)) * 1_000)]
        }
        frameCount = timelines.reduce(0) { $0 + $1.count }
    }

    package static let receiptPrefix = "playlist.v1."

    package var receipt: OledUploadReceipt? {
        guard let first = assets.first, excess == 0, !timelines.contains(where: \.isEmpty) else { return nil }
        if assets.count == 1 { return first.receipt }
        // Like OledUploadReceipt.matches, compare effective settings even after undo or a coalesced save.
        struct Clip: Encodable {
            let id: String
            let content: UInt64
            let recipe: OledRecipe
            let frames: [[Int]]
        }
        let clips = zip(assets, timelines).map { asset, steps in
            Clip(id: asset.id, content: asset.contentRevision, recipe: asset.recipe,
                 frames: steps.map { [$0.sourceIndex, $0.delayMs] })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(clips) else { return nil }
        var hash = SHA256()
        hash.update(data: Data("\(spec.kind.rawValue).\(spec.pixelFormat.rawValue).\(spec.width)x\(spec.height)".utf8))
        hash.update(data: data)
        return .init(assetID: Self.receiptPrefix + Data(hash.finalize()).base64EncodedString(),
                     contentRevision: 1, recipeRevision: 0)
    }
}
