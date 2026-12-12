import Foundation

public enum TemplateError: Error, Equatable, CustomStringConvertible {
    case invalid(String)

    public var description: String {
        switch self {
        case let .invalid(message): message
        }
    }
}

public enum TemplateValidator {
    public static func validate(_ template: KeyboardTemplate) throws {
        let layout = template.layout
        let capabilities = template.capabilities
        guard template.schema == 1, !template.id.isEmpty, !template.driver.isEmpty,
              !template.vendor.isEmpty, !template.model.isEmpty, !template.formFactor.isEmpty else {
            throw TemplateError.invalid("Invalid template metadata")
        }
        guard layout.unit == "u", layout.width.isFinite, layout.height.isFinite,
              layout.width > 0, layout.height > 0, !layout.keys.isEmpty else {
            throw TemplateError.invalid("Invalid layout dimensions")
        }

        func validateRect(_ rect: RectU, name: String) throws {
            guard rect.x >= 0, rect.y >= 0, rect.w > 0, rect.h > 0,
                  rect.x + rect.w <= layout.width, rect.y + rect.h <= layout.height else {
                throw TemplateError.invalid("Invalid rectangle for \(name)")
            }
        }

        var ids = Set<String>()
        var leds = Set<UInt8>()
        var rectangles: [(String, RectU)] = []
        for key in layout.keys {
            guard !key.id.isEmpty, ids.insert(key.id).inserted else {
                throw TemplateError.invalid("Empty or duplicate key ID \(key.id)")
            }
            if let led = key.ledId, !leds.insert(led).inserted {
                throw TemplateError.invalid("Duplicate LED ID \(led)")
            }
            rectangles.append((key.id, key.rect))
        }
        if let rect = layout.oledRect { rectangles.append(("OLED", rect)) }
        if let rect = layout.knob?.rect { rectangles.append(("knob", rect)) }
        for (index, item) in rectangles.enumerated() {
            let (name, rect) = item
            try validateRect(rect, name: name)
            if let overlap = rectangles[..<index].first(where: { _, other in
                rect.x < other.x + other.w && other.x < rect.x + rect.w &&
                    rect.y < other.y + other.h && other.y < rect.y + rect.h
            }) {
                throw TemplateError.invalid("Overlapping rectangles for \(name) and \(overlap.0)")
            }
        }

        if capabilities.perKeyDirect && leds.isEmpty {
            throw TemplateError.invalid("Direct lighting requires LED IDs")
        }
        if capabilities.knob && layout.knob == nil {
            throw TemplateError.invalid("Knob capability requires a knob descriptor")
        }
        guard (0...255).contains(capabilities.profileCount) else {
            throw TemplateError.invalid("Invalid profile count")
        }
        if capabilities.oledSlots || capabilities.oledSpectrum || capabilities.oledOverlays {
            guard template.oled != nil else { throw TemplateError.invalid("Missing OLED specification") }
        }
        if let oled = template.oled {
            guard oled.width > 0, oled.height > 0, (1...180).contains(oled.maxFrames),
                  (40...65_535).contains(oled.minFrameMs), (0...255).contains(oled.nativePresets),
                  !capabilities.oledSlots || !oled.slots.isEmpty,
                  oled.slots.allSatisfy({ !$0.id.isEmpty && $0.opcode != 0 }),
                  Set(oled.slots.map(\.id)).count == oled.slots.count,
                  Set(oled.slots.map(\.page)).count == oled.slots.count else {
                throw TemplateError.invalid("Invalid OLED specification")
            }
        }

        struct MatchIdentity: Hashable {
            let link: DeviceLink
            let vid: UInt16
            let pid: UInt16
            let pairedPid: UInt16?
        }
        var matches = Set<MatchIdentity>()
        for match in template.matches {
            let roles = Set(match.endpoints.map(\.role))
            guard match.vid != 0, match.pid != 0, match.pairedPid != 0,
                  matches.insert(MatchIdentity(link: match.link, vid: match.vid, pid: match.pid, pairedPid: match.pairedPid)).inserted,
                  roles.count == match.endpoints.count, roles.contains(.command),
                  match.endpoints.allSatisfy({
                      $0.usagePage != 0 && $0.usage != 0 && $0.reportId != 0 &&
                          (2...4096).contains($0.reportSize) && $0.payloadSize >= 2
                  }),
                  Set(match.endpoints.map { [$0.usagePage, $0.usage, UInt16($0.reportId ?? 0)] }).count
                      == match.endpoints.count,
                  (match.link == .receiver ? match.pairedPid != nil && roles.contains(.receiver)
                    : match.pairedPid == nil && !roles.contains(.receiver)) else {
                throw TemplateError.invalid("Invalid or duplicate HID match for \(template.id)")
            }
        }
    }
}

public struct TemplateSnapshot: Sendable, Equatable {
    public let templates: [KeyboardTemplate]
    public let issues: [String]
}

public struct TemplateRegistry: Sendable {
    public static var applicationSupport: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Luthier", isDirectory: true)
    }

    public let overrideDirectory: URL

    public init(overrideDirectory: URL = Self.applicationSupport.appendingPathComponent("Templates", isDirectory: true)) {
        self.overrideDirectory = overrideDirectory
    }

    /// Resolves the latest on-disk overrides, including files removed since the last lookup.
    public func load() throws -> TemplateSnapshot {
        guard let directory = Bundle.module.resourceURL?.appendingPathComponent("Templates") else {
            throw TemplateError.invalid("Missing bundled templates")
        }

        var templates: [String: KeyboardTemplate] = [:]
        for url in try jsonFiles(in: directory) {
            let template = try decode(url)
            guard templates.updateValue(template, forKey: template.id) == nil else {
                throw TemplateError.invalid("Duplicate bundled template ID \(template.id)")
            }
        }

        var issues: [String] = []
        var overridden = Set<String>()
        do {
            for url in try jsonFiles(in: overrideDirectory) {
                do {
                    let template = try decode(url)
                    guard overridden.insert(template.id).inserted else {
                        throw TemplateError.invalid("Duplicate override ID \(template.id)")
                    }
                    templates[template.id] = template
                } catch {
                    issues.append("\(url.lastPathComponent): \(error)")
                }
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The override directory is optional.
        }
        return TemplateSnapshot(templates: templates.values.sorted { $0.id < $1.id }, issues: issues)
    }

    /// Emits a new snapshot when a valid override or a validation diagnostic changes.
    public func updates(every interval: Duration = .seconds(1)) -> AsyncThrowingStream<TemplateSnapshot, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var previous: TemplateSnapshot?
                do {
                    while !Task.isCancelled {
                        let current = try load()
                        if current != previous {
                            continuation.yield(current)
                            previous = current
                        }
                        try await Task.sleep(for: max(interval, .milliseconds(50)))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func jsonFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles)
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func decode(_ url: URL) throws -> KeyboardTemplate {
        let template = try JSONDecoder().decode(KeyboardTemplate.self, from: Data(contentsOf: url))
        try TemplateValidator.validate(template)
        return template
    }
}
