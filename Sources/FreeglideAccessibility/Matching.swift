import Foundation
import FreeglideCore

enum Matching {
    private static let locale = Locale(identifier: "nb_NO")

    static func key(_ text: String) -> String {
        let visible = String(text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint })
        return visible.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: locale)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func find(_ query: ElementQuery, in screen: ScreenSnapshot) -> Match {
        guard !screen.isRestricted, query.label.utf8.count <= 1024,
              query.role != .other, query.ordinal.map({ $0 > 0 }) ?? true else { return .missing }
        let name = key(query.label)
        // An empty name is meaningful only in an explicit "second tab" query.
        let byRole = query.label.isEmpty && query.role != nil && query.ordinal != nil
        guard !name.isEmpty || byRole else { return .missing }
        if byRole && screen.elements.contains(where: { $0.role == query.role && $0.isProtected }) {
            return .missing // Never silently renumber a protected control.
        }
        var exact: [(Int, ScreenElement)] = []
        var others: [(Int, ScreenElement, String)] = []
        for (index, element) in screen.elements.enumerated() {
            guard !element.isProtected, element.role != .other,
                  query.role == nil || element.role == query.role else { continue }
            let candidate = byRole ? "" : key(element.label)
            if candidate == name {
                exact.append((index, element))
            } else if !candidate.isEmpty {
                others.append((index, element, candidate))
            }
        }
        if !exact.isEmpty {
            let ordered = readingOrder(exact)
            if let ordinal = query.ordinal {
                guard ordinal <= ordered.count else { return .missing }
                return .unique(ordered[ordinal - 1])
            }
            return ordered.count == 1 ? .unique(ordered[0]) : .ambiguous(ordered)
        }
        let candidates = others.compactMap { index, element, candidate in
            near(name, candidate) ? (index, element) : nil
        }
        return candidates.isEmpty ? .missing : .ambiguous(readingOrder(candidates))
    }

    private static func readingOrder(_ items: [(Int, ScreenElement)]) -> [ScreenElement] {
        // Quartz origin is at the top left. The AX child order breaks exact ties.
        items.sorted {
            ($0.1.frame.minY, $0.1.frame.minX, $0.0) < ($1.1.frame.minY, $1.1.frame.minX, $1.0)
        }.map(\.1)
    }

    /// Bounded edit distance. Even a single close candidate needs clarification.
    private static func near(_ name: String, _ other: String) -> Bool {
        let n = name.count, m = other.count
        if min(n, m) >= 3, name.contains(other) || other.contains(name) { return true }
        let limit = min(n, m) >= 8 ? 2 : 1
        guard min(n, m) >= 2, abs(n - m) <= limit, max(n, m) <= 96 else { return false }
        let a = Array(name), b = Array(other)
        var last = Array(0...m), previous = last
        for i in 1...n {
            var row = Array(repeating: limit + 1, count: m + 1)
            row[0] = i
            var best = limit + 1
            for j in max(1, i - limit)...min(m, i + limit) {
                row[j] = min(row[j - 1] + 1, last[j] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    row[j] = min(row[j], previous[j - 2] + 1)
                }
                best = min(best, row[j])
            }
            if best > limit { return false }
            previous = last
            last = row
        }
        return last[m] <= limit
    }
}
