import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import KeyboardKit

public struct OledAssetSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public let frameCount: Int
    public let durationMs: Int
    public let contentRevision: UInt64
    public var recipeRevision: UInt64
    public var recipe: OledRecipe
    public var receipt: OledUploadReceipt {
        .init(assetID: id, contentRevision: contentRevision, recipeRevision: recipeRevision)
    }

    public init(id: String, name: String, frameCount: Int, durationMs: Int, contentRevision: UInt64,
                recipeRevision: UInt64 = 0, recipe: OledRecipe = .init()) {
        self.id = id
        self.name = name
        self.frameCount = frameCount
        self.durationMs = durationMs
        self.contentRevision = contentRevision
        self.recipeRevision = recipeRevision
        self.recipe = recipe
    }
}

public typealias OledLibraryStore = OledAssetRepository

public actor OledAssetRepository {
    private struct Manifest: Codable {
        let id: String
        let name: String
        let revision: UInt64
        let delays: [Int]
    }
    private struct RecipeRecord: Codable {
        let recipe: OledRecipe
        let revision: UInt64
    }
    private let fileManager = FileManager.default
    private let strideBytes = OledEncoder.width * OledEncoder.height * 4
    private var manifests: [String: Manifest] = [:]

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

    private func folder(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil || Self.builtIns.contains(where: { $0.id == id }) else {
            throw OledMediaError.invalidAsset
        }
        let url = directory.appendingPathComponent(id, isDirectory: true)
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw OledMediaError.invalidAsset
        }
        return url
    }

    public func summaries() throws -> [OledAssetSummary] { try load().assets }

    public func load() throws -> Snapshot {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        manifests.removeAll()
        var issues: [String] = []
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey],
                                                       options: .skipsHiddenFiles)
        var ids = Set(Self.builtIns.map(\.id))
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
        let builtInIDs = Self.builtIns.map(\.id)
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
        if !fileManager.fileExists(atPath: url.path), let item = Self.builtIns.first(where: { $0.id == id }) {
            return Manifest(id: id, name: item.name, revision: item.contentRevision,
                            delays: Array(repeating: 85, count: item.frameCount))
        }
        let value = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        let bin = root.appendingPathComponent("frames.bin")
        guard value.id == id, value.revision > 1, !value.name.isEmpty, validDelays(value.delays),
              try bin.resourceValues(forKeys: [.fileSizeKey]).fileSize == strideBytes * value.delays.count else {
            throw OledMediaError.invalidAsset
        }
        manifests[id] = value
        return value
    }

    private func validDelays(_ delays: [Int]) -> Bool {
        (1...OledEncoder.maxFrames).contains(delays.count) &&
            delays.allSatisfy { (OledEncoder.minDelayMs...Int(UInt16.max)).contains($0) }
    }

    private func summary(_ id: String) throws -> OledAssetSummary {
        let info = try manifest(id)
        let url = try folder(id).appendingPathComponent("recipe.json")
        let record = fileManager.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(RecipeRecord.self, from: Data(contentsOf: url))
            : RecipeRecord(recipe: .init(), revision: 0)
        let nameURL = try folder(id).appendingPathComponent("name.json")
        let name = fileManager.fileExists(atPath: nameURL.path)
            ? try JSONDecoder().decode(String.self, from: Data(contentsOf: nameURL)) : info.name
        return .init(id: id, name: name, frameCount: info.delays.count, durationMs: info.delays.reduce(0, +),
                     contentRevision: info.revision, recipeRevision: record.revision, recipe: record.recipe)
    }

    @discardableResult
    public func save(_ asset: OledAsset) throws -> OledAssetSummary {
        let destination = try folder(asset.id)
        let delays = asset.frames.map(\.delayMs)
        guard let first = asset.frames.first, !asset.name.isEmpty, validDelays(delays),
              asset.frames.allSatisfy({ $0.rgba.count == strideBytes }) else { throw OledMediaError.invalidAsset }
        let staging = directory.appendingPathComponent("." + UUID().uuidString)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        let info = Manifest(id: asset.id, name: asset.name, revision: .random(in: 2...UInt64.max), delays: delays)
        try JSONEncoder().encode(info).write(to: staging.appendingPathComponent("manifest.json"))
        let record = RecipeRecord(recipe: asset.recipe ?? .init(), revision: 0)
        try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("recipe.json"))
        let bin = staging.appendingPathComponent("frames.bin")
        try Data().write(to: bin)
        let handle = try FileHandle(forWritingTo: bin)
        defer { try? handle.close() }
        for frame in asset.frames {
            try Task.checkCancellation()
            try handle.write(contentsOf: frame.rgba)
        }
        guard try handle.offset() == UInt64(strideBytes * delays.count) else { throw OledMediaError.invalidAsset }
        try writePoster(OledAsset.previewImage(first), at: staging.appendingPathComponent("poster.png"))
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
        let info = try manifest(id)
        guard info.delays.indices.contains(index), revision == nil || revision == info.revision else {
            throw OledMediaError.invalidAsset
        }
        if info.revision == 1 { return Self.builtInFrame(id, index) }
        let handle = try FileHandle(forReadingFrom: folder(id).appendingPathComponent("frames.bin"))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(index * strideBytes))
        guard let bytes = try handle.read(upToCount: strideBytes), bytes.count == strideBytes else {
            throw OledMediaError.invalidAsset
        }
        return OledFrame(rgba: Array(bytes), delayMs: info.delays[index])
    }

    // Assets retain their source raster when switching keyboards. Preview and upload
    // use the same resampling before RGB565 quantization.
    public func frame(assetID id: String, index: Int, revision: UInt64, spec: OledSpec) throws -> OledFrame {
        let source = try frame(assetID: id, index: index, revision: revision)
        if spec.width == OledEncoder.width && spec.height == OledEncoder.height { return source }
        return try OledMediaDecoder().frame(OledAsset.previewImage(source), crop: .contain,
                                            delay: source.delayMs, width: spec.width, height: spec.height)
    }

    public func frames(assetID id: String, revision: UInt64? = nil, spec: OledSpec? = nil) throws -> [OledFrame] {
        let info = try manifest(id)
        return try info.delays.indices.map {
            try Task.checkCancellation()
            if let spec { return try frame(assetID: id, index: $0, revision: revision ?? info.revision, spec: spec) }
            return try frame(assetID: id, index: $0, revision: revision)
        }
    }

    private func writePoster(_ image: CGImage, at url: URL) throws {
        guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw OledMediaError.invalidImage }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw OledMediaError.invalidImage }
    }

    public func poster(assetID id: String, spec: OledSpec) throws -> CGImage {
        let root = try folder(id)
        let url = root.appendingPathComponent("poster.png")
        if spec.width != OledEncoder.width || spec.height != OledEncoder.height {
            let resized = try frame(assetID: id, index: 0, revision: manifest(id).revision, spec: spec)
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
        if Self.builtIns.contains(where: { $0.id == id }) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appendingPathComponent(id + ".deleted"), options: .atomic)
        }
        let legacy = directory.appendingPathComponent(id + ".json")
        if fileManager.fileExists(atPath: legacy.path) { try fileManager.removeItem(at: legacy) }
        if fileManager.fileExists(atPath: root.path) { try fileManager.removeItem(at: root) }
        manifests[id] = nil
    }

    public static let builtIns: [OledAssetSummary] = [
        ("badge", "Luthier Badge", 1), ("companion-idle", "Pixel Companion Idle", 1),
        ("companion-wave", "Pixel Companion Wave", 12), ("equalizer", "Neon Equalizer", 12)
    ].map { .init(id: $0.0, name: $0.1, frameCount: $0.2, durationMs: $0.2 * 85, contentRevision: 1) }

    private static func builtInFrame(_ id: String, _ frame: Int) -> OledFrame {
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
