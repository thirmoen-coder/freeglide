import Darwin
import Foundation
import FreeglideCore

/// Closed personal roots. A child folder is always one validated component.
struct FileBatch: Equatable, Sendable {
    struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: timespec

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
        }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size &&
                lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
        }
    }

    struct Item: Equatable, Sendable {
        let name: String
        let stamp: Stamp
        let destination: String?
    }

    let action: FileAction
    let parent: ino_t
    let folder: FileDestination?
    let existing: ino_t?
    let items: [Item]

    var lines: [String] {
        items.map { item in
            guard let name = item.destination, item.name != name else { return item.name }
            return item.name + " → " + name
        }
    }
}

package struct HomeFiles: Sendable {
    let home: URL
    var trash: @Sendable (URL) throws -> URL = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        guard let result else { throw FreeglideError.verificationFailed }
        return result as URL
    }
    var source: PersonalFolder = .desktop
    var root: URL { home.appendingPathComponent(source.rawValue, isDirectory: true) }

    func scoped(to folder: PersonalFolder) -> Self {
        var scoped = self
        scoped.source = folder
        return scoped
    }

    private func destination(_ folder: FileDestination) throws -> URL {
        switch folder {
        case .child(let name): return root.appendingPathComponent(try Self.component(name))
        case .personal(let folder):
            guard folder != source else { throw FreeglideError.ambiguous }
            return scoped(to: folder).root
        }
    }

    var searchRoots: [URL] {
        PersonalFolder.allCases.map {
            home.appendingPathComponent($0.rawValue, isDirectory: true)
        }.filter { $0.resolvingSymlinksInPath().path == $0.path }
    }

    func personalFile(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard searchRoots.contains(where: { path.hasPrefix($0.path + "/") }),
              url.standardizedFileURL.path == path, url.resolvingSymlinksInPath().path == path,
              !url.pathComponents.contains(where: { $0.hasPrefix(".") }),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey]),
              values.isRegularFile == true, values.isHidden == false else { return false }
        return true
    }

    /// Any visible name the Finder shows the same way: «R&D.pdf», «Møte #3.pdf», «C++.pdf»,
    /// «Faktura [2026].pdf» and «Kaffe – te.pdf». The calls are file descriptors, never a
    /// shell. A slash, a colon (shown as a slash by the Finder), control, invisible and
    /// direction characters, a leading dot and runnable types are still refused.
    package static func component(_ name: String) throws -> String {
        guard safeLine(name, limit: 240), !name.hasPrefix("."), !name.hasSuffix("."),
              !name.contains("…"), !name.contains("/"), !name.contains(":"),
              name.unicodeScalars.allSatisfy({ !CharacterSet.illegalCharacters.contains($0) &&
                  $0.properties.generalCategory != .privateUse && $0.properties.generalCategory != .surrogate }),
              !["app", "command", "scpt", "sh", "workflow", "pkg", "tool", "webloc", "lnk", "url"]
                .contains((name as NSString).pathExtension.lowercased()) else { throw FreeglideError.restricted }
        return name
    }

    private func directory(_ url: URL) throws -> (Int32, ino_t) {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid() else {
            if fd >= 0 { close(fd) }
            throw FreeglideError.restricted
        }
        return (fd, info.st_ino)
    }

    private func absent(_ name: String, at fd: Int32) throws {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == -1, errno == ENOENT else {
            throw FreeglideError.staleTarget
        }
    }

    private func stamp(_ name: String, at fd: Int32) throws -> FileBatch.Stamp {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_uid == geteuid(), info.st_flags & UInt32(UF_HIDDEN) == 0 else {
            throw FreeglideError.restricted
        }
        return FileBatch.Stamp(info)
    }

    func prepare(_ action: FileAction) throws -> FileBatch {
        let (fd, parent) = try directory(root)
        defer { close(fd) }
        let filter: FileFilter
        var create = false
        var folder: FileDestination?
        var rename: String?
        switch action {
        case .find: throw FreeglideError.invalidPlan
        case .create(let name):
            try absent(Self.component(name), at: fd)
            return FileBatch(action: action, parent: parent, folder: .child(name), existing: nil, items: [])
        case let .move(source, name, make):
            filter = source
            folder = name
            create = make
        case let .copy(source, name):
            filter = source
            folder = name
        case let .rename(source, name):
            filter = source
            rename = try Self.component(name)
        case .trash(let source): filter = source
        }
        let names: [String]
        switch filter {
        case .exact(let name): names = [try Self.component(name)]
        case .type(let ext):
            names = try FileManager.default.contentsOfDirectory(atPath: root.path).filter {
                !$0.hasPrefix(".") && ($0 as NSString).pathExtension.lowercased() == ext
            }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        default: throw FreeglideError.invalidPlan
        }
        guard !names.isEmpty else { throw FreeglideError.noMatch }
        guard names.count <= 50 else { throw FreeglideError.limitExceeded }
        var dest = fd
        var existing: ino_t?
        defer { if dest != fd { close(dest) } }
        if let folder {
            if create {
                guard case .child(let name) = folder else { throw FreeglideError.invalidPlan }
                try absent(Self.component(name), at: fd)
            }
            else { (dest, existing) = try directory(destination(folder)) }
        }
        var items: [FileBatch.Item] = []
        for (index, name) in names.enumerated() {
            let source = try stamp(Self.component(name), at: fd)
            var target = folder == nil ? nil : name
            if let rename {
                let ext = (name as NSString).pathExtension
                if case .type = filter { target = "\(rename) \(index + 1).\(ext)" }
                else {
                    guard (rename as NSString).pathExtension.lowercased() == ext.lowercased() else {
                        throw FreeglideError.restricted
                    }
                    target = rename
                }
            }
            if let target, !create { try absent(Self.component(target), at: dest) }
            items.append(.init(name: name, stamp: source, destination: target))
        }
        return FileBatch(action: action, parent: parent, folder: folder, existing: existing, items: items)
    }

    func apply(_ batch: FileBatch, permit: ExecutionPermit) throws {
        guard try prepare(batch.action) == batch else { throw FreeglideError.staleTarget }
        let (fd, id) = try directory(root)
        defer { close(fd) }
        guard id == batch.parent else { throw FreeglideError.staleTarget }
        var dest = fd
        defer { if dest != fd { close(dest) } }
        var folderID = batch.existing
        if let folder = batch.folder {
            if batch.existing == nil {
                guard case .child(let name) = folder else { throw FreeglideError.invalidPlan }
                try permit.beginDispatch()
                guard mkdirat(fd, name, 0o700) == 0 else { throw FreeglideError.storageFailed }
            }
            let opened = try directory(destination(folder))
            dest = opened.0
            guard batch.existing == nil || batch.existing == opened.1 else { throw FreeglideError.staleTarget }
            folderID = opened.1
        }
        for item in batch.items {
            try permit.checkLive()
            guard try stamp(item.name, at: fd) == item.stamp else { throw FreeglideError.staleTarget }
            if let name = item.destination {
                try absent(name, at: dest)
                if case .copy = batch.action {
                    try copy(item, to: name, from: fd, into: dest, permit: permit)
                } else {
                    try begin(permit)
                    guard renameatx_np(fd, item.name, dest, name, UInt32(RENAME_EXCL)) == 0,
                          try stamp(name, at: dest) == item.stamp else { throw FreeglideError.verificationFailed }
                    try absent(item.name, at: fd)
                }
            } else {
                guard case .trash = batch.action else { throw FreeglideError.invalidPlan }
                let url = root.appendingPathComponent(item.name)
                guard let resolved = realpath(url.path, nil) else { throw FreeglideError.staleTarget }
                defer { free(resolved) }
                guard String(cString: resolved) == url.path else { throw FreeglideError.staleTarget }
                try begin(permit)
                let path = try trash(url).path
                var info = stat()
                guard lstat(path, &info) == 0, FileBatch.Stamp(info) == item.stamp else {
                    throw FreeglideError.verificationFailed
                }
                try absent(item.name, at: fd)
            }
        }
        if let folder = batch.folder {
            let (live, inode) = try directory(destination(folder))
            close(live)
            guard inode == folderID else { throw FreeglideError.verificationFailed }
        }
    }

    private func begin(_ permit: ExecutionPermit) throws {
        try permit.checkLive()
        if permit.dispatchNS == nil { try permit.beginDispatch() }
    }

    private func copy(_ item: FileBatch.Item, to name: String, from fd: Int32, into dest: Int32,
                      permit: ExecutionPermit) throws {
        let input = openat(fd, item.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw FreeglideError.staleTarget }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, FileBatch.Stamp(info) == item.stamp else { throw FreeglideError.staleTarget }
        try begin(permit)
        let output = openat(dest, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw FreeglideError.storageFailed }
        defer { close(output) }
        try permit.checkLive()
        guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0,
              fstat(output, &info) == 0, info.st_size == item.stamp.size,
              try stamp(name, at: dest) == FileBatch.Stamp(info),
              try stamp(item.name, at: fd) == item.stamp else { throw FreeglideError.verificationFailed }
    }
}
