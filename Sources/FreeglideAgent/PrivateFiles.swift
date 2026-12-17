import Darwin
import Foundation
import FreeglideCore

/// All names below the private directory are constants or freshly generated.
/// Hold a directory descriptor across validation and atomic replacement. Never
/// follow a link or open an existing destination for writing.
struct PrivateFiles: Sendable {
    enum File: String {
        case activity = "activity-v1.jsonl"
        case recipes = "recipes.json"
    }

    let directory: URL
    let beforeCommit: @Sendable () throws -> Void

    /// Identity and change time of a validated file. Any write, rename or permission change gives a new stamp,
    /// so content that was checked once does not have to be read again.
    struct Stamp: Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modified: timespec
        let changed: timespec

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
            changed = info.st_ctimespec
        }

        static func == (lhs: Stamp, rhs: Stamp) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
                && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
        }
    }

    func transaction<T>(_ body: (Int32) throws -> T) throws -> T {
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              !directory.pathComponents.contains(".."), !directory.path.utf8.contains(0),
              directory.pathComponents.count > 1 else { throw FreeglideError.storageFailed }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let parent = open(directory.deletingLastPathComponent().path, flags)
        guard parent >= 0 else { throw FreeglideError.storageFailed }
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == geteuid(),
              parentInfo.st_mode & 0o022 == 0 else { throw FreeglideError.storageFailed }
        let name = directory.lastPathComponent
        guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { throw FreeglideError.storageFailed }
        let root = openat(parent, name, flags)
        guard root >= 0 else { throw FreeglideError.storageFailed }
        defer { close(root) }
        var info = stat()
        guard fstat(root, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700,
              flock(root, LOCK_EX | LOCK_NB) == 0 else { throw FreeglideError.storageFailed }
        do { return try body(root) }
        catch let error as FreeglideError { throw error }
        catch { throw FreeglideError.storageFailed }
    }

    private func safe(_ info: stat) -> Bool {
        info.st_uid == geteuid() && info.st_nlink == 1 && info.st_mode & S_IFMT == S_IFREG &&
            info.st_mode & 0o7777 == 0o600
    }

    private func existing(_ file: File, in root: Int32) throws -> stat? {
        var info = stat()
        if fstatat(root, file.rawValue, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw FreeglideError.storageFailed
        }
        guard safe(info) else { throw FreeglideError.storageFailed }
        return info
    }

    /// The stamp of an existing private file without reading it. Nil when the file does not exist.
    func stamp(_ file: File, in root: Int32) throws -> Stamp? {
        try existing(file, in: root).map(Stamp.init)
    }

    /// The last `limit` bytes of a private file and whether bytes before them were skipped.
    func tail(_ file: File, in root: Int32, limit: Int) throws -> (data: Data, skipped: Bool, stamp: Stamp)? {
        guard let expected = try existing(file, in: root) else { return nil }
        let fd = openat(root, file.rawValue, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw FreeglideError.storageFailed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, safe(info), Stamp(info) == Stamp(expected), limit > 0 else {
            throw FreeglideError.storageFailed
        }
        let start = max(0, info.st_size - Int64(limit))
        var data = Data(count: Int(info.st_size - start))
        try data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = pread(fd, base.advanced(by: offset), buffer.count - offset, start + Int64(offset))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw FreeglideError.storageFailed }
                offset += n
            }
        }
        guard fstat(fd, &info) == 0, Stamp(info) == Stamp(expected) else { throw FreeglideError.storageFailed }
        return (data, start > 0, Stamp(info))
    }

    /// Adds bytes at the end of the file that was validated with `expected`, or creates the file when
    /// `expected` is nil. A failed or partial write is cut back, so the file keeps its old content.
    func append(_ data: Data, to file: File, in root: Int32, expected: Stamp?) throws -> Stamp {
        try beforeCommit()
        let creating = expected == nil
        let flags = O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (creating ? O_CREAT | O_EXCL : 0)
        let fd = openat(root, file.rawValue, flags, 0o600)
        guard fd >= 0 else { throw FreeglideError.storageFailed }
        defer { close(fd) }
        var info = stat()
        if creating {
            guard fchmod(fd, 0o600) == 0, fstat(fd, &info) == 0, safe(info), info.st_size == 0 else {
                unlinkat(root, file.rawValue, 0)
                throw FreeglideError.storageFailed
            }
        } else {
            guard fstat(fd, &info) == 0, safe(info), let expected, Stamp(info) == expected else {
                throw FreeglideError.storageFailed
            }
        }
        let start = info.st_size
        do {
            try data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var offset = 0
                while offset < buffer.count {
                    let n = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw FreeglideError.storageFailed }
                    offset += n
                }
            }
            guard fsync(fd) == 0, fstat(fd, &info) == 0, safe(info),
                  info.st_size == start + Int64(data.count) else { throw FreeglideError.storageFailed }
        } catch {
            if creating { unlinkat(root, file.rawValue, 0) } else { _ = ftruncate(fd, start) }
            throw FreeglideError.storageFailed
        }
        return Stamp(info)
    }

    func load(_ file: File, in root: Int32, limit: Int) throws -> Data? {
        guard let expected = try existing(file, in: root) else { return nil }
        let fd = openat(root, file.rawValue, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw FreeglideError.storageFailed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, safe(info), info.st_ino == expected.st_ino,
              info.st_dev == expected.st_dev, info.st_size > 0, info.st_size <= limit else {
            throw FreeglideError.storageFailed
        }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { buffer in
            guard let start = buffer.baseAddress else { throw FreeglideError.storageFailed }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.read(fd, start.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw FreeglideError.storageFailed }
                offset += n
            }
        }
        guard fstat(fd, &info) == 0, info.st_size == data.count, safe(info) else { throw FreeglideError.storageFailed }
        return data
    }

    func replace(_ file: File, in root: Int32, with data: Data) throws {
        let name = ".\(UUID().uuidString).tmp"
        let fd = openat(root, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FreeglideError.storageFailed }
        var committed = false
        defer {
            if !committed { unlinkat(root, name, 0) }
            close(fd)
        }
        try data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { throw FreeglideError.storageFailed }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, start.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw FreeglideError.storageFailed }
                offset += n
            }
        }
        try beforeCommit()
        var info = stat()
        var path = stat()
        guard fsync(fd) == 0, fstat(fd, &info) == 0, safe(info),
              fstatat(root, name, &path, AT_SYMLINK_NOFOLLOW) == 0, info.st_ino == path.st_ino,
              info.st_dev == path.st_dev else { throw FreeglideError.storageFailed }
        _ = try existing(file, in: root)
        guard renameat(root, name, root, file.rawValue) == 0 else { throw FreeglideError.storageFailed }
        committed = true
    }

    func deleteActivity(in root: Int32) throws {
        guard try existing(.activity, in: root) != nil else { return }
        guard unlinkat(root, File.activity.rawValue, 0) == 0 else { throw FreeglideError.storageFailed }
    }
}
