import LightingEngine
import MacRemap
import SwiftUI
import UniformTypeIdentifiers

struct LocalStudioDocument: FileDocument {
    struct Payload: Codable, Sendable {
        var version: Int
        var clips: [KeyframeClip]
        var remap: MacRemapConfig
    }

    static let readableContentTypes: [UTType] = [.json]
    var payload: Payload

    init(clips: [KeyframeClip], remap: MacRemapConfig) {
        payload = Payload(version: 1, clips: clips, remap: remap)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        payload = try JSONDecoder().decode(Payload.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(payload))
    }
}
