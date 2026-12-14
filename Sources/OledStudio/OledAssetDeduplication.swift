import CryptoKit
import Foundation
import KeyboardKit

package struct OledImportItem: Sendable {
    package let asset: OledAssetSummary
    package let inserted: Bool
}

package struct OledDuplicate: Sendable {
    package let original: OledAssetSummary
    package let copy: OledAssetSummary
}

// Group on inexpensive metadata before reading any pixels. For example, importing
// a still image should never require hashing an entire library of videos.
private struct OledContentKey: Hashable {
    let kind: DisplayAssetKind
    let width: Int
    let height: Int
    let delays: [Int]
    let recipe: OledRecipe
}

struct OledImportIndex {
    fileprivate var candidates: [OledContentKey: [OledAssetSummary]]
    fileprivate var matches: [OledContentKey: [SHA256.Digest: String]] = [:]

    init(_ assets: [OledAssetSummary]) {
        // Built-in presets have different editing semantics. Only compare user assets.
        candidates = Dictionary(grouping: assets.filter { UUID(uuidString: $0.id) != nil }) {
            OledContentKey(kind: $0.assetKind, width: $0.width, height: $0.height,
                           delays: $0.frameDelays, recipe: $0.recipe)
        }
    }
}

extension OledAssetRepository {
    private func indexPixels(_ items: [OledAssetSummary]) throws -> (ids: [SHA256.Digest: String], copies: [OledDuplicate]) {
        let sorted = items.sorted {
            let lhs = $0.importedAt ?? .distantPast, rhs = $1.importedAt ?? .distantPast
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        var originals = [SHA256.Digest: OledAssetSummary]()
        var copies = [OledDuplicate]()
        for item in sorted {
            try Task.checkCancellation()
            let file = try FileHandle(forReadingFrom: folder(item.id).appendingPathComponent("frames.bin"))
            defer { try? file.close() }
            var hash = SHA256()
            while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                hash.update(data: chunk)
            }
            let digest = hash.finalize()
            if let original = originals[digest] {
                copies.append(.init(original: original, copy: item))
            } else {
                originals[digest] = item
            }
        }
        return (originals.mapValues(\.id), copies)
    }

    package func importAsset(_ asset: OledAsset) throws -> OledImportItem {
        if importIndex == nil { importIndex = try OledImportIndex(summaries()) }
        let key = OledContentKey(kind: asset.assetKind, width: asset.width, height: asset.height,
                                 delays: asset.frames.map(\.delayMs), recipe: asset.recipe ?? .init())
        if let candidates = importIndex?.candidates[key] {
            importIndex?.matches[key] = try indexPixels(candidates).ids
            importIndex?.candidates[key] = nil
        }
        var hash = SHA256()
        for frame in asset.frames {
            try Task.checkCancellation()
            frame.rgba.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        let digest = hash.finalize()
        if let id = importIndex?.matches[key]?[digest] {
            return try .init(asset: summary(id), inserted: false)
        }
        let saved = try store(asset)
        importIndex?.matches[key, default: [:]][digest] = saved.id
        return .init(asset: saved, inserted: true)
    }

    package func duplicates(in assets: [OledAssetSummary]) throws -> [OledDuplicate] {
        var copies = [OledDuplicate]()
        for group in OledImportIndex(assets).candidates.values where group.count > 1 {
            copies += try indexPixels(group).copies
        }
        return copies.sorted { $0.original.name.localizedStandardCompare($1.original.name) == .orderedAscending }
    }

    // Recheck both versions and the actual bytes after the user confirms the scan.
    package func deleteDuplicate(_ pair: OledDuplicate) throws {
        let original = pair.original, copy = pair.copy
        guard original.id != copy.id, UUID(uuidString: copy.id) != nil,
              try summary(original.id, refresh: true) == original, try summary(copy.id, refresh: true) == copy,
              try FileManager.default.contentsEqual(atPath: folder(original.id).appendingPathComponent("frames.bin").path,
                                                     andPath: folder(copy.id).appendingPathComponent("frames.bin").path)
        else { throw OledMediaError.invalidAsset }
        try delete(id: copy.id)
    }
}
