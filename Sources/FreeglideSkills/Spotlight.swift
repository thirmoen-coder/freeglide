import Foundation
import FreeglideCore

/// Keep query and result objects on one run loop. No shell, body field, raw
/// predicate interpolation or scan of the Mail store. Missing metadata is not a match.
@MainActor package enum Spotlight {
    private static func collect<T: Sendable>(_ predicate: NSPredicate, scopes: [String],
                                             _ read: (NSMetadataItem) throws -> T?) async throws -> [T] {
        let query = NSMetadataQuery()
        guard !scopes.isEmpty else { throw FreeglideError.noMatch }
        query.searchScopes = scopes
        query.predicate = predicate
        guard query.start() else { throw FreeglideError.unavailable }
        defer { query.stop() }
        let deadline = ContinuousClock.now + .seconds(4)
        while query.isGathering {
            guard ContinuousClock.now < deadline else { throw FreeglideError.timeout }
            try await Task.sleep(for: .milliseconds(30))
        }
        try Task.checkCancellation()
        query.disableUpdates()
        guard query.resultCount <= 2000 else { throw FreeglideError.limitExceeded }
        var result: [T] = []
        for index in 0..<query.resultCount {
            try Task.checkCancellation()
            guard let item = query.result(at: index) as? NSMetadataItem else { throw FreeglideError.unavailable }
            if let value = try read(item) { result.append(value) }
        }
        return result
    }

    static func files(_ filter: FileFilter, in files: HomeFiles) async throws -> [String] {
        let predicate: NSPredicate
        switch filter {
        case .named(let name):
            predicate = NSPredicate(format: "kMDItemFSName CONTAINS[c] %@", name)
        case .type(let ext):
            predicate = NSPredicate(format: "kMDItemFSName ENDSWITH[c] %@", "." + ext)
        case .modified(let range):
            predicate = NSPredicate(format: "kMDItemFSContentChangeDate >= %@ AND kMDItemFSContentChangeDate < %@",
                                    range.start as NSDate, range.end as NSDate)
        default: throw FreeglideError.invalidPlan
        }
        let paths: [String] = try await collect(predicate, scopes: files.searchRoots.map(\.path)) { item in
            guard let path = item.value(forAttribute: "kMDItemPath") as? String, files.personalFile(path) else { return nil }
            return "~" + path.dropFirst(files.home.path.count)
        }
        return paths.sorted()
    }

    /// Spotlight hides Mail messages from an app without Full Disk Access and answers
    /// with an empty list. Only a readable Mail folder makes «Ingen treff» true.
    package nonisolated static func mailReadable(_ folder: URL) throws {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd >= 0 { close(fd); return }
        switch errno {
        case ENOENT: throw FreeglideError.noMatch
        case EPERM, EACCES: throw FreeglideError.permissionDenied
        default: throw FreeglideError.unavailable
        }
    }

    static func messages(_ sender: String, mail: URL) async throws -> [MailHeader] {
        guard safeLine(sender, limit: 80) else { throw FreeglideError.invalidCommand }
        try mailReadable(mail)
        let predicate = NSPredicate(format: "kMDItemContentType == %@ AND kMDItemAuthors CONTAINS[c] %@",
                                    "com.apple.mail.emlx", sender)
        let headers: [MailHeader] = try await collect(predicate, scopes: [NSMetadataQueryUserHomeScope]) { item in
            guard let authors = item.value(forAttribute: "kMDItemAuthors") as? [String], authors.count == 1,
                  let author = authors.first,
                  (author.lowercased() == sender.lowercased() ||
                   author.lowercased().split(separator: " ").first.map(String.init) == sender.lowercased()) else { return nil }
            guard let addresses = item.value(forAttribute: "kMDItemAuthorEmailAddresses") as? [String],
                  addresses.count == 1, let address = addresses.first, safeLine(address),
                  let subject = (item.value(forAttribute: "kMDItemSubject") ?? item.value(forAttribute: "kMDItemTitle")) as? String,
                  safeLine(subject),
                  let id = item.value(forAttribute: "kMDItemPath") as? String else {
                throw FreeglideError.ambiguous
            }
            return MailHeader(id, address, subject)
        }
        return headers
    }
}
