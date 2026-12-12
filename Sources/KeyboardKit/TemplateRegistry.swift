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
        guard (1...2).contains(template.schema), !template.id.isEmpty, !template.driver.isEmpty,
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
        var leds = Set<UInt16>()
        var rectangles: [(String, LayoutFootprint)] = []
        for key in layout.keys {
            guard !key.id.isEmpty, ids.insert(key.id).inserted else {
                throw TemplateError.invalid("Empty or duplicate key ID \(key.id)")
            }
            for led in key.resolvedLedIds where !leds.insert(led).inserted {
                throw TemplateError.invalid("Duplicate LED ID \(led)")
            }
            try validateRect(key.rect, name: key.id)
            guard (key.rotation ?? 0).isFinite, (key.rx ?? 0).isFinite, (key.ry ?? 0).isFinite else {
                throw TemplateError.invalid("Invalid rotation for \(key.id)")
            }
            rectangles.append((key.id, key.footprint))
        }
        if let rect = layout.oledRect {
            try validateRect(rect, name: "OLED")
            rectangles.append(("OLED", LayoutFootprint(rect)))
        }
        let knobs = layout.resolvedKnobs
        var knobIDs = Set<String>()
        for knob in knobs {
            guard !knob.id.isEmpty, knobIDs.insert(knob.id).inserted else {
                throw TemplateError.invalid("Empty or duplicate knob ID \(knob.id)")
            }
            if let rect = knob.rect {
                try validateRect(rect, name: knob.id)
                rectangles.append((knob.id, LayoutFootprint(rect)))
            }
        }
        for (index, item) in rectangles.enumerated() {
            let (name, rect) = item
            if let overlap = rectangles[..<index].first(where: { rect.overlaps($0.1) }) {
                throw TemplateError.invalid("Overlapping rectangles for \(name) and \(overlap.0)")
            }
        }

        if capabilities.perKeyDirect && leds.isEmpty {
            throw TemplateError.invalid("Direct lighting requires LED IDs")
        }
        if capabilities.knob && knobs.isEmpty {
            throw TemplateError.invalid("Knob capability requires a knob descriptor")
        }
        if let layers = template.firmwareLayers {
            guard layers.allSatisfy({ !$0.id.isEmpty && $0.index < 8 }),
                  Set(layers.map(\.id)).count == layers.count,
                  Set(layers.map(\.index)).count == layers.count else {
                throw TemplateError.invalid("Invalid or duplicate firmware layer")
            }
        }
        guard (0...255).contains(capabilities.profileCount) else {
            throw TemplateError.invalid("Invalid profile count")
        }
        if capabilities.oledSlots || capabilities.oledSpectrum || capabilities.oledOverlays {
            guard template.oled != nil else { throw TemplateError.invalid("Missing OLED specification") }
        }
        if let oled = template.oled {
            guard oled.width > 0, oled.height > 0, (1...600).contains(oled.maxFrames),
                  (10...65_535).contains(oled.minFrameMs), (0...255).contains(oled.nativePresets),
                  !capabilities.oledSlots || !oled.slots.isEmpty,
                  oled.slots.allSatisfy({ !$0.id.isEmpty }),
                  Set(oled.slots.map(\.id)).count == oled.slots.count else {
                throw TemplateError.invalid("Invalid OLED specification")
            }
            if let spectrum = oled.spectrum {
                guard spectrum.barCount > 0, spectrum.styles.contains(spectrum.defaultStyle),
                      !spectrum.layouts.isEmpty else {
                    throw TemplateError.invalid("Invalid display spectrum")
                }
            }
        }

        struct MatchIdentity: Hashable {
            let link: DeviceLink
            let vid: UInt16
            let pid: UInt16
            let pairedPid: UInt16?
            let variantId: String?
            let productNameContains: [String]?
        }
        struct EndpointIdentity: Hashable {
            let page: UInt16
            let usage: UInt16
            let reportID: UInt8?
            let type: HIDReportType
            let interfaceNumber: Int?
        }
        var matches = Set<MatchIdentity>()
        for match in template.matches {
            let roles = Set(match.endpoints.map(\.role))
            let identity = MatchIdentity(link: match.link, vid: match.vid, pid: match.pid, pairedPid: match.pairedPid,
                                         variantId: match.variantId, productNameContains: match.productNameContains?.sorted())
            let endpoints = Set(match.endpoints.map {
                EndpointIdentity(page: $0.usagePage, usage: $0.usage, reportID: $0.reportId,
                                 type: $0.reportType, interfaceNumber: $0.interfaceNumber ?? match.interfaceNumber)
            })
            let validReceiver: Bool = switch match.resolvedReceiverTopology {
            case .sharedMultiDevice: match.pairedPid != nil && roles.contains(.receiver)
            case .dedicatedSingleDevice: true
            case nil: match.pairedPid == nil && !roles.contains(.receiver) && match.receiverTopology == nil
            }
            guard match.vid != 0, match.pid != 0, match.pairedPid != 0,
                  matches.insert(identity).inserted, validReceiver, (0...255).contains(match.interfaceNumber ?? 0),
                  roles.count == match.endpoints.count, roles.contains(.command), endpoints.count == match.endpoints.count,
                  match.endpoints.allSatisfy({
                      $0.usagePage != 0 && $0.usage != 0 && $0.reportId != 0 &&
                          (2...4096).contains($0.reportSize) && $0.payloadSize >= 2 &&
                          (1...4096).contains($0.inputReportSize ?? 1) &&
                          (1...4096).contains($0.featureReportSize ?? 1) && (0...255).contains($0.interfaceNumber ?? 0)
                  }) else {
                throw TemplateError.invalid("Invalid or duplicate HID match for \(template.id)")
            }
        }
    }
}

public struct TemplateSnapshot: Sendable, Equatable {
    public let templates: [KeyboardTemplate]
    public let issues: [String]
    public let byVendor: [String: [KeyboardTemplate]]
    public let byFormFactor: [String: [KeyboardTemplate]]
    public let byDriver: [String: [KeyboardTemplate]]

    public init(templates: [KeyboardTemplate], issues: [String]) {
        self.templates = templates
        self.issues = issues
        byVendor = Dictionary(grouping: templates, by: \.vendor)
        byFormFactor = Dictionary(grouping: templates, by: \.formFactor)
        byDriver = Dictionary(grouping: templates, by: \.driver)
    }

    public func templates(vendor: String? = nil, formFactor: String? = nil, driver: String? = nil) -> [KeyboardTemplate] {
        let candidates = [
            vendor.map { byVendor[$0] ?? [] },
            formFactor.map { byFormFactor[$0] ?? [] },
            driver.map { byDriver[$0] ?? [] },
        ].compactMap { $0 }
        guard let smallest = candidates.min(by: { $0.count < $1.count }) else { return templates }
        guard candidates.count > 1 else { return smallest }
        return smallest.filter {
            (vendor == nil || $0.vendor == vendor) && (formFactor == nil || $0.formFactor == formFactor) &&
                (driver == nil || $0.driver == driver)
        }
    }

    // Indexes are derived, so polling only needs to compare the source arrays.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.templates == rhs.templates && lhs.issues == rhs.issues
    }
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
        for (_, url) in try jsonFiles(in: directory) {
            let template = try decode(url)
            guard templates.updateValue(template, forKey: template.id) == nil else {
                throw TemplateError.invalid("Duplicate bundled template ID \(template.id)")
            }
        }

        var issues: [String] = []
        var overridden = Set<String>()
        do {
            for (path, url) in try jsonFiles(in: overrideDirectory) {
                do {
                    let template = try decode(url)
                    guard overridden.insert(template.id).inserted else {
                        throw TemplateError.invalid("Duplicate override ID \(template.id)")
                    }
                    templates[template.id] = template
                } catch {
                    issues.append("\(path): \(error)")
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

    private func jsonFiles(in directory: URL) throws -> [(path: String, url: URL)] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var files = [(path: String, url: URL)]()
        func visit(_ folder: URL, prefix: String) throws {
            let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                    options: .skipsHiddenFiles)
            for url in items {
                let info = try url.resourceValues(forKeys: keys)
                guard info.isSymbolicLink != true else { continue }
                let path = prefix + url.lastPathComponent
                if info.isDirectory == true {
                    try visit(url, prefix: path + "/")
                } else if info.isRegularFile == true && url.pathExtension.lowercased() == "json" {
                    files.append((path, url))
                }
            }
        }
        try visit(directory, prefix: "")
        return files.sorted { $0.path < $1.path }
    }

    private func decode(_ url: URL) throws -> KeyboardTemplate {
        let template = try JSONDecoder().decode(KeyboardTemplate.self, from: Data(contentsOf: url))
        try TemplateValidator.validate(template)
        return template
    }
}
