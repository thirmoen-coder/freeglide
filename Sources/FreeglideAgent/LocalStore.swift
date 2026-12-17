import Darwin
import Foundation
import FreeglideCore

/// Separate, bounded, owner-only files. Nothing is opened at initialization.
public actor LocalStore: ActivityLog, RecipeStore {
    private let files: PrivateFiles
    private let wallTime: @Sendable () -> Date
    private let capacity: Int
    /// The last validated log and the stamp it was read at.
    private var cache: Journal?

    public init() {
        let root = URL.applicationSupportDirectory.appending(path: Brand.bundleID, directoryHint: .isDirectory)
        self.init(directory: root)
    }

    package init(directory: URL, capacity: Int = 5_000_000,
                 wallTime: @escaping @Sendable () -> Date = { Date() },
                 beforeCommit: @escaping @Sendable () throws -> Void = {}) {
        files = PrivateFiles(directory: directory, beforeCommit: beforeCommit)
        self.capacity = min(capacity, 5_000_000)
        self.wallTime = wallTime
    }

    private struct Book: Codable {
        let version: Int
        var recipes: [Recipe]
    }

    private func readBook(_ root: Int32) throws -> Book {
        guard let data = try files.load(.recipes, in: root, limit: 1_000_000) else {
            return Book(version: 1, recipes: [])
        }
        let book = try decode(Book.self, from: data)
        var ids = Set<UUID>()
        var names = Set<String>()
        guard book.version == 1 else { throw FreeglideError.storageFailed }
        for value in book.recipes {
            guard ids.insert(value.id).inserted, names.insert(Policy.key(value.name)).inserted,
                  (try? Policy.validated(value)) == value else { throw FreeglideError.storageFailed }
        }
        return book
    }

    private func writeBook(_ book: Book, in root: Int32) throws {
        let data = try encode(book)
        guard data.count <= 1_000_000 else { throw FreeglideError.limitExceeded }
        try files.replace(.recipes, in: root, with: data)
    }

    public func list() throws -> [Recipe] {
        try files.transaction { try readBook($0).recipes }
    }

    public func save(_ recipe: Recipe) throws {
        let value = try Policy.validated(recipe)
        try files.transaction { root in
            var book = try readBook(root)
            book.recipes.removeAll { $0.id == value.id }
            guard !book.recipes.contains(where: { Policy.key($0.name) == Policy.key(value.name) })
            else { throw FreeglideError.ambiguous }
            book.recipes.append(value)
            try writeBook(book, in: root)
        }
    }

    public func remove(id: UUID) throws {
        try files.transaction { root in
            var book = try readBook(root)
            guard let index = book.recipes.firstIndex(where: { $0.id == id }) else { throw FreeglideError.noMatch }
            book.recipes.remove(at: index)
            try writeBook(book, in: root)
        }
    }

    public func append(_ entry: LogEntry) throws {
        guard (0...8).contains(entry.step) else { throw FreeglideError.storageFailed }
        try update(entry)
    }

    public func entries() throws -> [LogEntry] {
        try update(nil)
        return cache?.rows.map(\.entry) ?? []
    }

    public func clear() throws {
        // A damaged log can still be deleted, without decoding or opening the recipe file.
        try files.transaction { try files.deleteActivity(in: $0) }
        cache = nil
    }

    // Uptime is not comparable across boots. Wall time is retention metadata
    // only. The sole application payload is the closed LogEntry schema.
    private struct Row: Decodable {
        let time: Int64
        let entry: LogEntry

        init(time: Int64, entry: LogEntry) {
            self.time = time
            self.entry = entry
        }

        private enum Metadata: CodingKey { case time }

        init(from decoder: any Decoder) throws {
            time = try decoder.container(keyedBy: Metadata.self).decode(Int64.self, forKey: .time)
            entry = try LogEntry(from: decoder)
        }

        // Flat JSONL for the fixture reader. The canonical line doubles as a
        // strict field allowlist on load. Only numeric values, a generated UUID
        // and closed ASCII enum identifiers are representable here.
        var encoded: Data {
            var line = #"{"time":\#(time),"runID":"\#(entry.runID.uuidString)","step":\#(entry.step)"#
            line += #","milestone":"\#(entry.milestone.rawValue)","uptimeNS":\#(entry.uptimeNS)"#
            if let time = entry.wallTimeMS { line += #","wallTimeMS":\#(time)"# }
            if let yes = entry.approved { line += #","approved":\#(yes)"# }
            if let route = entry.route { line += #","route":"\#(route.rawValue)""# }
            if let risk = entry.risk { line += #","risk":\#(risk.rawValue)"# }
            if let reason = entry.reason { line += #","reason":"\#(reason.rawValue)""# }
            if let action = entry.action { line += #","action":"\#(action.rawValue)""# }
            if let effect = entry.effect { line += #","effect":"\#(effect.rawValue)""# }
            line.append("}")
            return Data(line.utf8)
        }
    }

    /// Rows in file order. File order is the order of events, because appends are serialized under the
    /// directory lock. Wall time is only used to delete rows after seven days, so a clock that jumps
    /// backwards or forwards never blocks the log.
    private struct Journal {
        var rows: [Row] = []
        var lengths: [Int] = []
        var size = 0
        /// Nil when the file does not exist.
        var stamp: PrivateFiles.Stamp?
        /// Lines that were cut off, not canonical or not readable. They are dropped by the next rewrite.
        var damaged = false

        mutating func add(_ row: Row, length: Int) {
            rows.append(row)
            lengths.append(length)
            size += length
        }

        var bytes: Data {
            var data = Data(capacity: size)
            for row in rows {
                data.append(row.encoded)
                data.append(10)
            }
            return data
        }
    }

    static let retention: Int64 = 7 * 24 * 60 * 60
    /// A rewrite removes rows up to an hour before they turn seven days old, so the log is rewritten
    /// at most about once an hour by age. Deleting early is always allowed.
    static let margin: Int64 = 60 * 60
    /// Rows stamped more than this ahead of the clock come from a clock that was wrong. They would
    /// otherwise outlive the seven days, so they are removed.
    static let futureTolerance: Int64 = 60 * 60

    private static func isExpired(_ time: Int64, now: Int64) -> Bool {
        time <= now - retention || time > now + futureTolerance
    }

    private func readJournal(_ root: Int32) throws -> Journal {
        guard let stamp = try files.stamp(.activity, in: root) else { return Journal() }
        if let cache, cache.stamp == stamp { return cache }
        var journal = Journal(stamp: stamp)
        guard stamp.size > 0 else { return journal }
        guard let loaded = try files.tail(.activity, in: root, limit: capacity) else { return Journal() }
        let bytes = loaded.data
        let skipped = loaded.skipped
        journal.stamp = loaded.stamp
        journal.damaged = skipped
        let decoder = JSONDecoder()
        // Scan the contiguous buffer directly. Traversing megabytes with Data.split and recreating
        // the codecs per row can exhaust the cold start budget before the first action.
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            if skipped {
                // The first line was cut by the size limit.
                guard let end = memchr(base, 10, raw.count) else {
                    offset = raw.count
                    return
                }
                offset = base.distance(to: UnsafeRawPointer(end)) + 1
            }
            while offset < raw.count {
                let cursor = base.advanced(by: offset)
                let remaining = raw.count - offset
                let length: Int
                if let end = memchr(cursor, 10, remaining) {
                    length = cursor.distance(to: UnsafeRawPointer(end))
                } else {
                    // A write that was cut off. Keep it only if it is a whole row.
                    length = remaining
                    journal.damaged = true
                }
                defer { offset += length + 1 }
                guard length > 0, length <= 512 else {
                    journal.damaged = true
                    continue
                }
                let data = bytes[bytes.startIndex + offset..<bytes.startIndex + offset + length]
                guard let row = try? decoder.decode(Row.self, from: data), (0...8).contains(row.entry.step),
                      row.encoded == data else {
                    journal.damaged = true
                    continue
                }
                journal.add(row, length: length + 1)
            }
        }
        return journal
    }

    private func update(_ entry: LogEntry?) throws {
        try files.transaction { root in
            let stamp = wallTime().timeIntervalSince1970
            // A clock before 1970 is wrong, but it must not stop the app. Every row then counts as
            // from the future and is removed, which never keeps anything too long.
            let now = stamp.isFinite ? Int64(max(0, min(stamp, Double(Int64.max / 2)))) : 0
            var journal = try readJournal(root)
            var line: (row: Row, data: Data)?
            if let entry {
                let row = Row(time: now, entry: entry)
                let data = row.encoded
                guard data.count <= 512, data.count < capacity else { throw FreeglideError.storageFailed }
                line = (row, data)
            }
            let added = line.map { $0.data.count + 1 } ?? 0
            let expired = journal.rows.contains { Self.isExpired($0.time, now: now) }
            let full = journal.size + added > capacity
            if journal.damaged || expired || full {
                try compact(&journal, adding: line?.row, now: now, full: full, in: root)
            } else if let line {
                var data = line.data
                data.append(10)
                journal.stamp = try files.append(data, to: .activity, in: root, expected: journal.stamp)
                journal.add(line.row, length: added)
            }
            cache = journal
        }
    }

    /// Rewrites the log atomically without expired, damaged or, when full, the oldest rows.
    private func compact(_ journal: inout Journal, adding row: Row?, now: Int64, full: Bool, in root: Int32) throws {
        var kept = Journal()
        for (index, old) in journal.rows.enumerated()
        where old.time > now - Self.retention + Self.margin && old.time <= now + Self.futureTolerance {
            kept.add(old, length: journal.lengths[index])
        }
        if let row { kept.add(row, length: row.encoded.count + 1) }
        // A full log keeps three quarters, so the next rewrite for size is far away.
        let limit = full ? capacity / 4 * 3 : capacity
        var drop = 0
        var size = kept.size
        while size > limit, drop < kept.rows.count - (row == nil ? 0 : 1) {
            size -= kept.lengths[drop]
            drop += 1
        }
        if drop > 0 {
            kept.rows.removeFirst(drop)
            kept.lengths.removeFirst(drop)
            kept.size = size
        }
        if kept.rows.isEmpty {
            try files.deleteActivity(in: root)
            journal = Journal()
            return
        }
        try files.replace(.activity, in: root, with: kept.bytes)
        kept.stamp = try files.stamp(.activity, in: root)
        journal = kept
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    // Codable normally ignores unknown fields. Require the exact format we
    // write, rejecting duplicate keys and hidden payloads in a recipe book.
    private func decode<T: Codable>(_ type: T.Type, from data: Data) throws -> T {
        let value = try JSONDecoder().decode(type, from: data)
        guard try encode(value) == data else { throw FreeglideError.storageFailed }
        return value
    }
}
