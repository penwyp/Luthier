import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import KeyboardKit

public enum DisplayAssetKind: String, Codable, Sendable {
    case rasterMedia, pixelMatrix

    func sampling(for spec: OledSpec) -> PixelSamplingMode {
        self == .pixelMatrix ? .nearest : (spec.kind == .dotMatrix ? .areaAverage : .auto)
    }
}

public struct OledAssetSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public let importedAt: Date?
    public let frameCount: Int
    public let durationMs: Int
    public let frameDelays: [Int]
    public let width: Int
    public let height: Int
    public let assetKind: DisplayAssetKind
    public let contentRevision: UInt64
    public var recipeRevision: UInt64
    public var recipe: OledRecipe
    public var receipt: OledUploadReceipt {
        .init(assetID: id, contentRevision: contentRevision, recipeRevision: recipeRevision, recipe: recipe)
    }

    public init(id: String, name: String, frameCount: Int, durationMs: Int, contentRevision: UInt64,
                recipeRevision: UInt64 = 0, recipe: OledRecipe = .init(),
                width: Int = OledEncoder.width, height: Int = OledEncoder.height,
                assetKind: DisplayAssetKind = .rasterMedia, frameDelays: [Int] = [], importedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.importedAt = importedAt
        self.frameCount = frameCount
        self.durationMs = durationMs
        self.frameDelays = frameDelays.count == frameCount ? frameDelays
            : Array(repeating: durationMs / max(1, frameCount), count: max(0, frameCount))
        self.width = width
        self.height = height
        self.assetKind = assetKind
        self.contentRevision = contentRevision
        self.recipeRevision = recipeRevision
        self.recipe = recipe
    }

    public func timeline(for spec: DisplaySpec) -> [OledTimelineStep] {
        recipe.planTimeline(sourceDelays: frameDelays, spec: spec)
    }
}

public typealias OledLibraryStore = OledAssetRepository

public actor OledAssetRepository {
    private struct Manifest: Codable {
        let id: String
        let name: String
        var importedAt: Date?
        let revision: UInt64
        let delays: [Int]
        let width: Int
        let height: Int
        let assetKind: DisplayAssetKind

        init(id: String, name: String, revision: UInt64, delays: [Int],
             width: Int, height: Int, assetKind: DisplayAssetKind, importedAt: Date? = nil) {
            self.id = id
            self.name = name
            self.importedAt = importedAt
            self.revision = revision
            self.delays = delays
            self.width = width
            self.height = height
            self.assetKind = assetKind
        }

        init(from decoder: any Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(id: data.decode(String.self, forKey: .id), name: data.decode(String.self, forKey: .name),
                          revision: data.decode(UInt64.self, forKey: .revision), delays: data.decode([Int].self, forKey: .delays),
                          width: data.decodeIfPresent(Int.self, forKey: .width) ?? OledEncoder.width,
                          height: data.decodeIfPresent(Int.self, forKey: .height) ?? OledEncoder.height,
                          assetKind: data.decodeIfPresent(DisplayAssetKind.self, forKey: .assetKind) ?? .rasterMedia,
                          importedAt: data.decodeIfPresent(Date.self, forKey: .importedAt))
        }

        var strideBytes: Int { width * height * 4 }

        var valid: Bool {
            !name.isEmpty && (1...600).contains(delays.count) &&
                delays.allSatisfy { (10...Int(UInt16.max)).contains($0) } &&
                width > 0 && height > 0 && width <= Int.max / 4 / height / delays.count
        }
    }
    private struct RecipeRecord: Codable {
        let recipe: OledRecipe
        let revision: UInt64
    }
    private let fileManager = FileManager.default
    private var manifests: [String: Manifest] = [:]
    var importIndex: OledImportIndex?

    private struct StoredAsset: Codable {
        struct Frame: Codable {
            let rgba: Data
            let delayMs: Int
        }
        let id: String
        let name: String
        let frames: [Frame]
        let recipe: OledRecipe?

        var asset: OledAsset {
            OledAsset(id: id, name: name, frames: frames.map { OledFrame(rgba: Array($0.rgba), delayMs: $0.delayMs) }, recipe: recipe)
        }
    }

    public struct Snapshot: Sendable {
        public let assets: [OledAssetSummary]
        public let issues: [String]
    }

    public let directory: URL
    public init(directory: URL = TemplateRegistry.applicationSupport.appendingPathComponent("OledLibrary", isDirectory: true)) {
        self.directory = directory
    }

    func folder(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil || Self.allBuiltIns.contains(where: { $0.id == id }) else {
            throw OledMediaError.invalidAsset
        }
        let url = directory.appendingPathComponent(id, isDirectory: true)
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw OledMediaError.invalidAsset
        }
        return url
    }

    public func summaries() throws -> [OledAssetSummary] { try load().assets }

    public func summaries(for kind: DisplayKind) throws -> [OledAssetSummary] {
        let assetKind: DisplayAssetKind = kind == .dotMatrix ? .pixelMatrix : .rasterMedia
        return try summaries().filter { $0.assetKind == assetKind }
    }

    public func load() throws -> Snapshot {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        manifests.removeAll()
        importIndex = nil
        var issues: [String] = []
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey],
                                                       options: .skipsHiddenFiles)
        var ids = Set(Self.allBuiltIns.map(\.id))
        for file in files {
            let name = file.lastPathComponent
            if UUID(uuidString: name) != nil { ids.insert(name) }
            guard file.pathExtension == "json" else { continue }
            do {
                let id = file.deletingPathExtension().lastPathComponent
                let destination = try folder(id)
                ids.insert(id)
                if fileManager.fileExists(atPath: destination.appendingPathComponent("manifest.json").path) { continue }
                guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 20_000_000 else {
                    throw OledMediaError.invalidAsset
                }
                let asset = try JSONDecoder().decode(StoredAsset.self, from: Data(contentsOf: file)).asset
                guard asset.id == id else { throw OledMediaError.invalidAsset }
                try save(asset)
                // Keep the source as a backup outside the legacy scan.
                try fileManager.moveItem(at: file, to: file.appendingPathExtension("legacy"))
            } catch { issues.append("\(name) · \(error.localizedDescription)") }
        }
        let builtInIDs = Self.allBuiltIns.map(\.id)
        var assets: [OledAssetSummary] = []
        for id in builtInIDs + ids.subtracting(builtInIDs).sorted() {
            if fileManager.fileExists(atPath: directory.appendingPathComponent(id + ".deleted").path) { continue }
            do { assets.append(try summary(id)) }
            catch { issues.append("\(id) · \(error.localizedDescription)") }
        }
        return Snapshot(assets: assets, issues: issues)
    }

    private func manifest(_ id: String) throws -> Manifest {
        if let existing = manifests[id] { return existing }
        let root = try folder(id)
        let url = root.appendingPathComponent("manifest.json")
        if !fileManager.fileExists(atPath: url.path), let item = Self.allBuiltIns.first(where: { $0.id == id }) {
            let value = Manifest(id: id, name: item.name, revision: item.contentRevision, delays: item.frameDelays,
                                 width: item.width, height: item.height, assetKind: item.assetKind)
            manifests[id] = value
            return value
        }
        var value = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        if value.importedAt == nil, !Self.allBuiltIns.contains(where: { $0.id == id }) {
            value.importedAt = try? root.resourceValues(forKeys: [.creationDateKey]).creationDate
        }
        let bin = root.appendingPathComponent("frames.bin")
        guard value.id == id, value.revision > 1, value.valid,
              try bin.resourceValues(forKeys: [.fileSizeKey]).fileSize == value.strideBytes * value.delays.count else {
            throw OledMediaError.invalidAsset
        }
        manifests[id] = value
        return value
    }

    func summary(_ id: String, refresh: Bool = false) throws -> OledAssetSummary {
        if refresh { manifests[id] = nil }
        let info = try manifest(id)
        let url = try folder(id).appendingPathComponent("recipe.json")
        let record = fileManager.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(RecipeRecord.self, from: Data(contentsOf: url))
            : RecipeRecord(recipe: .init(), revision: 0)
        let nameURL = try folder(id).appendingPathComponent("name.json")
        let name = fileManager.fileExists(atPath: nameURL.path)
            ? try JSONDecoder().decode(String.self, from: Data(contentsOf: nameURL)) : info.name
        return .init(id: id, name: name, frameCount: info.delays.count, durationMs: info.delays.reduce(0, +),
                     contentRevision: info.revision, recipeRevision: record.revision, recipe: record.recipe,
                     width: info.width, height: info.height, assetKind: info.assetKind, frameDelays: info.delays,
                     importedAt: info.importedAt)
    }

    @discardableResult
    public func savePixelFrames(id: String, name: String, width: Int, height: Int,
                                frames: [OledFrame], recipe: OledRecipe? = nil) throws -> OledAssetSummary {
        try save(.init(id: id, name: name, frames: frames, recipe: recipe,
                       width: width, height: height, assetKind: .pixelMatrix))
    }

    @discardableResult
    public func save(_ asset: OledAsset) throws -> OledAssetSummary {
        importIndex = nil
        return try store(asset)
    }

    func store(_ asset: OledAsset) throws -> OledAssetSummary {
        let destination = try folder(asset.id)
        let exists = fileManager.fileExists(atPath: destination.appendingPathComponent("manifest.json").path)
            || Self.allBuiltIns.contains { $0.id == asset.id }
        let previous = exists ? try summary(asset.id) : nil
        let recipe = asset.recipe ?? previous?.recipe ?? .init()
        var recipeRevision = previous?.recipeRevision ?? 0
        if let previous, previous.recipe != recipe {
            guard recipeRevision < .max else { throw OledMediaError.invalidAsset }
            recipeRevision += 1
        }
        // Revision 1 is reserved for generated originals. Randomize the first saved
        // revision so deleting and recreating a UUID cannot revive an old receipt.
        let prior = previous?.contentRevision ?? UInt64.random(in: 1...UInt64.max / 2)
        guard prior < .max else { throw OledMediaError.invalidAsset }
        let info = Manifest(id: asset.id, name: asset.name, revision: prior + 1,
                            delays: asset.frames.map(\.delayMs), width: asset.width,
                            height: asset.height, assetKind: asset.assetKind, importedAt: exists ? previous?.importedAt : Date())
        guard info.valid, let first = asset.frames.first,
              asset.frames.allSatisfy({ $0.rgba.count == info.strideBytes }) else { throw OledMediaError.invalidAsset }
        let staging = directory.appendingPathComponent("." + UUID().uuidString)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        try JSONEncoder().encode(info).write(to: staging.appendingPathComponent("manifest.json"))
        let record = RecipeRecord(recipe: recipe, revision: recipeRevision)
        try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("recipe.json"))
        let bin = staging.appendingPathComponent("frames.bin")
        try Data().write(to: bin)
        do {
            let handle = try FileHandle(forWritingTo: bin)
            defer { try? handle.close() }
            for frame in asset.frames {
                try Task.checkCancellation()
                try handle.write(contentsOf: frame.rgba)
            }
            guard try handle.offset() == UInt64(info.strideBytes * info.delays.count) else {
                throw OledMediaError.invalidAsset
            }
        }
        let image = try OledAsset.previewImage(first, width: info.width, height: info.height)
        try writePoster(image, at: staging.appendingPathComponent("poster.png"))
        try Task.checkCancellation()
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }
        manifests[asset.id] = info
        return try summary(asset.id)
    }

    @discardableResult
    public func saveRecipe(_ recipe: OledRecipe, for id: String) throws -> OledAssetSummary {
        var asset = try summary(id)
        guard recipe != asset.recipe else { return asset }
        importIndex = nil
        asset.recipe = recipe
        guard asset.recipeRevision < .max else { throw OledMediaError.invalidAsset }
        asset.recipeRevision += 1
        let root = try folder(id)
        if !fileManager.fileExists(atPath: root.path) {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let record = RecipeRecord(recipe: recipe, revision: asset.recipeRevision)
        try JSONEncoder().encode(record).write(to: root.appendingPathComponent("recipe.json"), options: .atomic)
        return asset
    }

    public func rename(_ id: String, to name: String) throws {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw OledMediaError.invalidAsset }
        _ = try manifest(id)
        let root = try folder(id)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: root.appendingPathComponent("name.json"), options: .atomic)
    }

    public func frame(assetID id: String, index: Int, revision: UInt64? = nil) throws -> OledFrame {
        try Task.checkCancellation()
        return try readFrame(manifest(id), index: index, revision: revision)
    }

    private func readFrame(_ info: Manifest, index: Int, revision: UInt64?) throws -> OledFrame {
        try Task.checkCancellation()
        guard info.delays.indices.contains(index), revision == nil || revision == info.revision else {
            throw OledMediaError.invalidAsset
        }
        if info.revision == 1 { return Self.builtInFrame(info.id, index) }
        let handle = try FileHandle(forReadingFrom: folder(info.id).appendingPathComponent("frames.bin"))
        defer { try? handle.close() }
        let strideBytes = info.strideBytes
        try handle.seek(toOffset: UInt64(index * strideBytes))
        guard let bytes = try handle.read(upToCount: strideBytes), bytes.count == strideBytes else {
            throw OledMediaError.invalidAsset
        }
        return OledFrame(rgba: Array(bytes), delayMs: info.delays[index])
    }

    private func defaultFraming(_ info: Manifest, spec: OledSpec) throws -> OledRecipe {
        // The pixel editor requests the native source without baking in edits from a saved recipe.
        if info.assetKind == .pixelMatrix {
            return info.width == spec.width && info.height == spec.height ? .init() : .init(cropFit: .contain)
        }
        return try summary(info.id).recipe
    }

    // Both preview and upload frame the source here. Grading and quantization follow at the display size.
    public func frame(assetID id: String, index: Int, revision: UInt64, spec: OledSpec,
                      recipe: OledRecipe? = nil) throws -> OledFrame {
        try Task.checkCancellation()
        let info = try manifest(id)
        let source = try readFrame(info, index: index, revision: revision)
        try Task.checkCancellation()
        return try OledMediaDecoder.renderFramed(source, sourceWidth: info.width, sourceHeight: info.height,
                                                 targetWidth: spec.width, targetHeight: spec.height,
                                                 recipe: recipe ?? defaultFraming(info, spec: spec),
                                                 sampling: info.assetKind.sampling(for: spec))
    }

    public func frames(assetID id: String, revision: UInt64? = nil, spec: OledSpec? = nil,
                       recipe: OledRecipe? = nil) throws -> [OledFrame] {
        let info = try manifest(id)
        var framing = recipe
        if let spec, framing == nil { framing = try defaultFraming(info, spec: spec) }
        return try info.delays.indices.map {
            try Task.checkCancellation()
            if let spec {
                return try frame(assetID: id, index: $0, revision: revision ?? info.revision, spec: spec, recipe: framing)
            }
            return try frame(assetID: id, index: $0, revision: revision)
        }
    }

    package func animationForUpload(_ asset: OledAssetSummary, spec: DisplaySpec) throws -> OledAnimation {
        try animationForUpload(OledPlaybackPlan([asset], spec: spec))
    }

    package func animationForUpload(_ plan: OledPlaybackPlan) throws -> OledAnimation {
        guard let receipt = plan.receipt else { throw OledMediaError.invalidAsset }
        let spec = plan.spec
        var frames: [OledFrame] = []
        for (asset, steps) in zip(plan.assets, plan.timelines) {
            try Task.checkCancellation()
            let part = try OledFrameProcessor.process(timeline: steps, recipe: asset.recipe, width: spec.width,
                                                       height: spec.height, format: spec.pixelFormat) { index in
                try frame(assetID: asset.id, index: index, revision: asset.contentRevision, spec: spec, recipe: asset.recipe).rgba
            }
            frames.append(contentsOf: part.frames)
        }
        return OledAnimation(frames: frames, receipt: receipt)
    }

    private func writePoster(_ image: CGImage, at url: URL) throws {
        guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw OledMediaError.invalidImage }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw OledMediaError.invalidImage }
    }

    /// Flatten edits at display resolution, leaving the originals and slot assignments intact.
    package func merge(_ assets: [OledAssetSummary], name: String, spec: DisplaySpec) throws -> OledAssetSummary {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard spec.kind == .oled, !title.isEmpty, assets.count >= 2,
              assets.allSatisfy({ $0.assetKind == .rasterMedia }) else {
            throw OledMediaError.invalidAsset
        }
        for asset in assets {
            try Task.checkCancellation()
            guard try summary(asset.id).receipt.matches(asset.receipt) else { throw OledMediaError.invalidAsset }
        }
        let frames = try animationForUpload(OledPlaybackPlan(assets, spec: spec, stillSeconds: 1)).frames
        return try save(OledAsset(name: title, frames: frames, width: spec.width, height: spec.height))
    }

    // Serialize sidecar access with save/delete. Never recreate a removed asset directory.
    private func renderedPosterURL(_ asset: OledAssetSummary) throws -> URL {
        try Task.checkCancellation()
        guard try manifest(asset.id).revision == asset.contentRevision else { throw OledMediaError.invalidAsset }
        return try folder(asset.id).appendingPathComponent(".rendered-poster")
    }

    func readRenderedPoster(_ asset: OledAssetSummary, byteCount: Int) throws -> Data? {
        let file = try renderedPosterURL(asset)
        let meta = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, meta.fileSize == byteCount else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: byteCount)
    }

    func writeRenderedPoster(_ data: Data, for asset: OledAssetSummary) throws {
        let file = try renderedPosterURL(asset)
        try data.write(to: file, options: .atomic)
    }

    public func poster(assetID id: String, spec: OledSpec) throws -> CGImage {
        let root = try folder(id)
        let url = root.appendingPathComponent("poster.png")
        let info = try manifest(id)
        if spec.width != info.width || spec.height != info.height {
            let resized = try frame(assetID: id, index: 0, revision: info.revision, spec: spec)
            return try OledAsset.previewImage(resized, spec: spec)
        }
        if fileManager.fileExists(atPath: url.path), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
           image.width == spec.width, image.height == spec.height { return image }
        let image = try OledAsset.previewImage(frame(assetID: id, index: 0), spec: spec)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try writePoster(image, at: url)
        return image
    }

    public func delete(id: String) throws {
        let root = try folder(id)
        if Self.allBuiltIns.contains(where: { $0.id == id }) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appendingPathComponent(id + ".deleted"), options: .atomic)
        }
        let legacy = directory.appendingPathComponent(id + ".json")
        if fileManager.fileExists(atPath: legacy.path) { try fileManager.removeItem(at: legacy) }
        if fileManager.fileExists(atPath: root.path) { try fileManager.removeItem(at: root) }
        manifests[id] = nil
        importIndex = nil
    }

    public static let builtIns: [OledAssetSummary] = [
        ("badge", "Luthier Badge", 1), ("companion-idle", "Pixel Companion Idle", 1),
        ("companion-wave", "Pixel Companion Wave", 12), ("equalizer", "Neon Equalizer", 12)
    ].map { .init(id: $0.0, name: $0.1, frameCount: $0.2, durationMs: $0.2 * 85, contentRevision: 1,
                  frameDelays: Array(repeating: 85, count: $0.2)) }

    private static let allBuiltIns = builtIns + dotMatrixBuiltIns

    private static func builtInFrame(_ id: String, _ frame: Int) -> OledFrame {
        if let frames = dotMatrixFrames[id] { return frames[frame] }
        if id == "companion-idle" { return companion(phase: nil) }
        if id == "companion-wave" { return companion(phase: frame) }
        if id == "badge" {
            return artwork { x, y in
                let border = (10..<174).contains(x) && (10..<87).contains(y) &&
                    (x < 12 || x >= 172 || y < 12 || y >= 85)
                if border { return RGB(32, 195, 215) }
                let k = (27..<34).contains(x) && (26..<71).contains(y) ||
                    (33..<68).contains(x) && abs(x - 35 - abs(y - 48)) < 5
                let f = (84..<91).contains(x) && (26..<71).contains(y) ||
                    (84..<116).contains(x) && ((26..<33).contains(y) || (44..<51).contains(y))
                if k || f { return RGB(198, 255, 240) }
                if (128..<158).contains(x), (26..<71).contains(y), (x + y / 2).isMultiple(of: 8) {
                    return RGB(255, 115, 45)
                }
                return RGB(3, 13, 22)
            }
        }
        return artwork { x, y in
            let bar = (x - 12) / 5
            let height = 12 + Int(56 * abs(sin(Double(bar) * 0.61 + Double(frame) * .pi / 6)))
            if (12..<172).contains(x), (x - 12) % 5 < 3, y <= 83, y >= 83 - height {
                return RGB(UInt8(255 - y * 2), UInt8(92 + y), 232)
            }
            return (y == 85 || y == 10) ? RGB(30, 48, 76) : RGB(7, 8, 20)
        }
    }

    private static func companion(phase: Int?) -> OledFrame {
        artwork { x, y in
            let px = (x - 44) / 4
            let py = (y - 13) / 4
            let shell = ((3..<21).contains(px) && (4..<16).contains(py)) ||
                ((5..<19).contains(px) && (3..<17).contains(py)) ||
                ((6..<8).contains(px) && (1..<4).contains(py)) ||
                ((16..<18).contains(px) && (1..<4).contains(py))
            let face = (5..<19).contains(px) && (6..<14).contains(py)
            if face {
                let eyes = ((7..<9).contains(px) || (15..<17).contains(px)) && (8..<10).contains(py)
                let smile = (10..<14).contains(px) && py == 11
                return eyes || smile ? RGB(226, 255, 183) : RGB(8, 29, 43)
            }
            let wave = phase.map { [0, 1, 2, 2, 1, 0, -1, -1, 0, 1, 1, 0][$0] }
            let handY = 13 - (wave ?? -2)
            let arm = (21..<26).contains(px) && abs(py - handY - (25 - px) / 2) <= 1
            if shell || arm { return py < 7 ? RGB(117, 245, 202) : RGB(53, 174, 179) }
            if y == 85, (39..<151).contains(x) { return RGB(24, 66, 77) }
            return RGB(4, 11, 18)
        }
    }

    private static func artwork(_ pixel: (Int, Int) -> RGB) -> OledFrame {
        var rgba: [UInt8] = []
        rgba.reserveCapacity(OledEncoder.width * OledEncoder.height * 4)
        for y in 0..<OledEncoder.height {
            for x in 0..<OledEncoder.width {
                let rgb = pixel(x, y)
                rgba += [rgb.red, rgb.green, rgb.blue, 255]
            }
        }
        return OledFrame(rgba: rgba, delayMs: 85)
    }
}
