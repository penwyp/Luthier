import Foundation
import KeyboardKit

public struct Keyframe: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var holdMs: Int
    public var colors: [String: RGB]

    public init(id: UUID = UUID(), holdMs: Int = 120, colors: [String: RGB] = [:]) {
        self.id = id
        self.holdMs = holdMs
        self.colors = colors
    }

    public var durationMs: Int { max(1, holdMs) }
}

public struct KeyframeClip: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var templateID: String
    public var frames: [Keyframe]
    public var interpolate: Bool

    public init(id: UUID = UUID(), name: String, templateID: String, frames: [Keyframe] = [Keyframe()],
                interpolate: Bool = false) {
        self.id = id
        self.name = name
        self.templateID = templateID
        self.frames = frames
        self.interpolate = interpolate
    }

    public func sample(at milliseconds: Double, keys: [String]) -> [String: RGB] {
        let black = RGB(0, 0, 0)
        guard let last = frames.indices.last else { return Dictionary(uniqueKeysWithValues: Set(keys).map { ($0, black) }) }
        let duration = frames.reduce(0.0) { $0 + Double($1.durationMs) }
        var elapsed = (milliseconds.isFinite ? max(0, milliseconds) : 0).truncatingRemainder(dividingBy: duration)
        for index in frames.indices {
            let frame = frames[index]
            let hold = Double(frame.durationMs)
            if elapsed < hold || index == last {
                let next = frames[index == last ? 0 : index + 1]
                return Dictionary(keys.map { key in
                    let first = frame.colors[key] ?? black
                    let color = interpolate ? PerKeyShader.mix(first, next.colors[key] ?? black, min(1, elapsed / hold)) : first
                    return (key, color)
                }, uniquingKeysWith: { first, _ in first })
            }
            elapsed -= hold
        }
        return [:]
    }
}

public actor KeyframeClipStore {
    public let url: URL

    public init(url: URL = TemplateRegistry.applicationSupport.appendingPathComponent("lighting-clips.json")) {
        self.url = url
    }

    public func load() throws -> [KeyframeClip] {
        do { return try JSONDecoder().decode([KeyframeClip].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    public func save(_ clips: [KeyframeClip]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(clips).write(to: url, options: .atomic)
    }
}
