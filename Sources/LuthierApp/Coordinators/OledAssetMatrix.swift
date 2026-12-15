import Foundation

enum OledMatrixScope: String, CaseIterable, Identifiable {
    case pair, a, b
    var id: Self { self }
    var title: String {
        switch self {
        case .pair: "整组 A+B"
        case .a: "仅槽 A"
        case .b: "仅槽 B"
        }
    }

    func includes(_ row: OledAssetPair, in eligibleAssets: Set<String>) -> Bool {
        switch self {
        case .pair: eligibleAssets.contains(row.a) && eligibleAssets.contains(row.b)
        case .a: eligibleAssets.contains(row.a)
        case .b: eligibleAssets.contains(row.b)
        }
    }
}

struct OledMatrixRotationSettings {
    let scope: OledMatrixScope
    let random: Bool
    let minutes: Int
}

struct OledAssetPair: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var a: String
    var b: String

    func remapping(_ replacements: [String: String]) -> Self {
        var row = self
        row.a = replacements[a] ?? a
        row.b = replacements[b] ?? b
        return row
    }
}

enum OledMatrixSelection {
    /// Match exactly one -A and one -B in the same import directory.
    /// Ambiguous or unfinished sets stay individual assets.
    static func suggestions(_ entries: [(name: String, id: String, directory: String)]) -> [OledAssetPair] {
        struct Key: Hashable {
            let directory: String
            let stem: String
        }
        var sets: [Key: (name: String, a: Set<String>, b: Set<String>)] = [:]
        for entry in entries {
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = name.suffix(2).uppercased()
            guard suffix == "-A" || suffix == "-B", name.count > 2 else { continue }
            let stem = String(name.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stem.isEmpty else { continue }
            let key = Key(directory: entry.directory, stem: stem.lowercased())
            var row = sets[key] ?? (stem, [], [])
            if suffix == "-A" { row.a.insert(entry.id) } else { row.b.insert(entry.id) }
            sets[key] = row
        }
        return sets.sorted {
            if $0.key.directory != $1.key.directory { return $0.key.directory < $1.key.directory }
            return $0.key.stem.localizedStandardCompare($1.key.stem) == .orderedAscending
        }.compactMap { _, row in
            guard row.a.count == 1, row.b.count == 1, let a = row.a.first, let b = row.b.first else { return nil }
            return OledAssetPair(name: row.name, a: a, b: b)
        }
    }

    static func candidates(_ rows: [OledAssetPair], for scope: OledMatrixScope) -> [OledAssetPair] {
        guard scope != .pair else { return rows }
        var seen = Set<String>()
        return rows.filter { seen.insert(scope == .a ? $0.a : $0.b).inserted }
    }

    static func next(_ ids: [UUID], after previous: UUID?) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let previous, let index = ids.firstIndex(of: previous) else { return ids.first }
        return ids[(index + 1) % ids.count]
    }

    static func random<R: RandomNumberGenerator>(_ ids: [UUID], using generator: inout R) -> UUID? {
        ids.randomElement(using: &generator)
    }
}
