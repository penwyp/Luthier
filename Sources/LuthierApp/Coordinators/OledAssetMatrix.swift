import Foundation

enum TrueRandomPicker {
    static func pick<Item, R: RandomNumberGenerator>(from items: [Item], currentIndex: Int?, random: Bool,
                                                      avoidCurrent: Bool, using rng: inout R) -> Item? {
        guard items.count > 1 else { return items.first }
        if !random { return items[currentIndex.map { ($0 + 1) % items.count } ?? 0] }
        if avoidCurrent, let index = currentIndex {
            let pick = Int.random(in: 0..<(items.count - 1), using: &rng)
            return items[pick < index ? pick : pick + 1]
        }
        return items.randomElement(using: &rng)
    }
}

enum OledMatrixScope: String, Codable, CaseIterable, Identifiable {
    case a, b, pair
    var id: Self { self }
    var title: String {
        switch self {
        case .pair: "两边一起"
        case .a: "仅待机"
        case .b: "仅触发"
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

struct OledMatrixRotationSettings: Codable, Equatable {
    static let intervals = [2, 5, 10, 15, 30, 60]
    var scope: OledMatrixScope = .pair
    var random = false
    var minutes = 5
    var slot: String? = nil

    var normalized: Self {
        var plan = self
        plan.minutes = max(2, min(60, minutes))
        return plan
    }

    static func visible(draft: Self, running: Self?) -> Self {
        (running ?? draft).normalized
    }

    static func timerBlocker(candidateCount: Int, canWrite: Bool) -> String? {
        if candidateCount == 0 { return "先加入至少两项可用内容，才能开启定时。" }
        if candidateCount == 1 { return "现在只有一项可用。再加一项才能开启定时。" }
        if !canWrite { return "键盘暂不可同步。请等当前操作结束，或检查连接。" }
        return nil
    }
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

/// The library defines each pair; each device chooses which definitions rotate and in which order.
enum OledPairQueue {
    static func validIDs(_ ids: [UUID], known: Set<UUID>) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { known.contains($0) && seen.insert($0).inserted }
    }

    static func resolve(_ ids: [UUID], in rows: [OledAssetPair]) -> [OledAssetPair] {
        let lookup = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return validIDs(ids, known: Set(lookup.keys)).compactMap { lookup[$0] }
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
}

/// A single clip has no partner and does not need a synthetic matrix row.
/// A pair never draws its two clips independently.
enum OledRotationChoice: Equatable {
    case single(slot: String, assetID: String)
    case standby(String)
    case trigger(String)
    case pair(OledAssetPair)

    init(_ row: OledAssetPair, scope: OledMatrixScope) {
        switch scope {
        case .a: self = .standby(row.a)
        case .b: self = .trigger(row.b)
        case .pair: self = .pair(row)
        }
    }

    func targets(_ slots: (a: String, b: String)) -> [(slot: String, id: String)] {
        targets(matrixSlots: slots)
    }

    func targets(matrixSlots slots: (a: String, b: String)?) -> [(slot: String, id: String)] {
        guard let slots else {
            if case let .single(slot, id) = self { return [(slot, id)] }
            return []
        }
        return switch self {
        case let .single(slot, id): [(slot, id)]
        case .standby(let id): [(slots.a, id)]
        case .trigger(let id): [(slots.b, id)]
        case .pair(let row): [(slots.a, row.a), (slots.b, row.b)]
        }
    }

    /// Keep the first occurrence for timed changes. A stitched playlist still plays its repeats.
    static func clips(_ ids: [String], scope: OledMatrixScope, eligible: Set<String>) -> [Self] {
        guard scope != .pair else { return [] }
        return distinct(ids, eligible: eligible).map { scope == .a ? .standby($0) : .trigger($0) }
    }

    static func slotClips(_ ids: [String], slot: String, eligible: Set<String>) -> [Self] {
        distinct(ids, eligible: eligible).map { .single(slot: slot, assetID: $0) }
    }

    private static func distinct(_ ids: [String], eligible: Set<String>) -> [String] {
        var seen = Set<String>()
        return ids.filter { eligible.contains($0) && seen.insert($0).inserted }
    }

    static func pairs(_ rows: [OledAssetPair], eligible: Set<String>) -> [Self] {
        // Duplicate cleanup can leave equivalent combinations under different row names.
        var seen = Set<[String]>()
        return rows.compactMap { row in
            guard OledMatrixScope.pair.includes(row, in: eligible),
                  seen.insert([row.a, row.b]).inserted else { return nil }
            return .pair(row)
        }
    }

    static func choose<R: RandomNumberGenerator>(_ choices: [Self], slots: (a: String, b: String)?,
                                                  current: [String: String], random: Bool, avoidCurrent: Bool = false,
                                                  using rng: inout R) -> Self? {
        let index = choices.firstIndex { choice in
            let targets = choice.targets(matrixSlots: slots)
            return !targets.isEmpty && targets.allSatisfy { current[$0.slot] == $0.id }
        }
        return TrueRandomPicker.pick(from: choices, currentIndex: index, random: random,
                                     avoidCurrent: avoidCurrent, using: &rng)
    }
}
