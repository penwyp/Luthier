import Foundation

/// Store click order as well as membership: it is the fallback A/B order for unnamed media.
struct OledLibrarySelection<ID: Hashable> {
    private(set) var ids: [ID] = []
    private var anchor: ID?

    mutating func click(_ id: ID, visible: [ID], toggle: Bool, range: Bool) {
        guard let end = visible.firstIndex(of: id) else { return }
        retain(Set(visible))
        if range, let anchor, let start = visible.firstIndex(of: anchor) {
            let selected = toggle ? Set(ids) : []
            let span = visible[min(start, end)...max(start, end)]
            ids = (toggle ? ids : []) + span.filter { !selected.contains($0) }
            return
        }
        if toggle, let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            anchor = ids.last
        } else {
            ids = toggle ? ids + [id] : [id]
            anchor = id
        }
    }

    mutating func selectAll(_ visible: [ID]) {
        ids = visible
        anchor = visible.first
    }

    mutating func retain(_ visible: Set<ID>) {
        ids.removeAll { !visible.contains($0) }
        if let anchor, !visible.contains(anchor) { self.anchor = ids.last }
    }

    func restricted(to visible: Set<ID>) -> Self {
        var copy = self
        copy.retain(visible)
        return copy
    }

    /// Do not extend an old selection merely because a different card was right-clicked.
    func targets(for id: ID) -> [ID] {
        ids.contains(id) ? ids : [id]
    }
}

extension OledMatrixSelection {
    private struct Members: Hashable {
        var a: String
        var b: String
    }

    /// Check uniqueness in the entire library BEFORE narrowing to a search or selection.
    /// A hidden second "-A" must not make an ambiguous pair look safe.
    static func librarySuggestions(_ media: [(name: String, id: String)], existing: [OledAssetPair],
                                   scope: Set<String>? = nil) -> [OledAssetPair] {
        let taken = Set(existing.map { Members(a: $0.a, b: $0.b) })
        return suggestions(media.map { ($0.name, $0.id, "") }).filter { row in
            if let scope, !scope.contains(row.a) || !scope.contains(row.b) { return false }
            return row.a != row.b && !taken.contains(Members(a: row.a, b: row.b))
                && !taken.contains(Members(a: row.b, b: row.a))
        }
    }

    /// A manual choice is explicit. Respect a clear side suffix, otherwise use click order.
    static func manualPair(_ first: (name: String, id: String), _ second: (name: String, id: String)) -> OledAssetPair {
        if let match = suggestions([(first.name, first.id, ""), (second.name, second.id, "")]).first {
            return match
        }
        let firstSide = first.name.trimmingCharacters(in: .whitespacesAndNewlines).suffix(2).uppercased()
        let secondSide = second.name.trimmingCharacters(in: .whitespacesAndNewlines).suffix(2).uppercased()
        let reverse = firstSide != secondSide && (firstSide == "-B" || secondSide == "-A")
        let (a, b) = reverse ? (second, first) : (first, second)
        return OledAssetPair(name: "\(a.name) + \(b.name)", a: a.id, b: b.id)
    }
}
