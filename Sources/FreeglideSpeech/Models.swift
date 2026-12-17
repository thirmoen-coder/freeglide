import CryptoKit
import Darwin
import Foundation
import FreeglideCore
import Synchronization

/// Only explicitly selected models are downloaded. The settings owner persists the choice.
public enum SpeechModel: String, CaseIterable, Sendable {
    case small, large

    public var byteCount: Int64 { spec.bytes }

    package var spec: ModelSpec {
        switch self {
        case .small:
            ModelSpec(repository: "nb-whisper-small", revision: "e9bb5cb83cb74c96239fd506163aa97cff2fce4c",
                      bytes: 175_209_680, digest: "2a9025afb6e825fc4ae6a46671e0cb2f43e62f1dec87270deea6fe61b5285a20")
        case .large:
            ModelSpec(repository: "nb-whisper-large", revision: "8c6249fdeeb4dcd05e5735a4c39640607eb6e4ac",
                      bytes: 1_081_140_203, digest: "feb5951ae694a62cfeb81fb501f6cfa8cc50d96bcddb1e4e8215f7006bac23a2")
        }
    }
}

package struct ModelSpec: Sendable {
    package let repository: String
    package let revision: String
    package let bytes: Int64
    package let digest: String

    package init(repository: String, revision: String, bytes: Int64, digest: String) {
        self.repository = repository
        self.revision = revision
        self.bytes = bytes
        self.digest = digest
    }

    package func request(offset: Int64) throws -> URLRequest {
        let path = "https://huggingface.co/NbAiLab/\(repository)/resolve/\(revision)/ggml-model-q5_0.bin"
        guard let url = URL(string: path), offset >= 0, offset < bytes else { throw FreeglideError.downloadFailed }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("ModelDownloader", forHTTPHeaderField: "User-Agent")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        return request
    }
}

package typealias SpeechProgress = @Sendable (SpeechStatus) -> Void

package protocol ModelStorage: Sendable {
    func verified(_ spec: ModelSpec) async throws -> URL
    func install(_ spec: ModelSpec, via transport: any ModelTransport, progress: @escaping SpeechProgress) async throws
}

package struct DiskModels: ModelStorage {
    let directory: URL
    private let write: @Sendable (FileHandle, Data) throws -> Void

    init() {
        directory = URL.applicationSupportDirectory.appending(path: Brand.bundleID + "/Speech")
        write = { try $0.write(contentsOf: $1) }
    }

    package init(directory: URL, write: @escaping @Sendable (FileHandle, Data) throws -> Void = {
        try $0.write(contentsOf: $1)
    }) {
        self.directory = directory
        self.write = write
    }

    package func file(_ spec: ModelSpec) -> URL {
        directory.appending(path: "\(spec.repository)-q5_0.bin")
    }

    package func part(_ spec: ModelSpec) -> URL {
        directory.appending(path: ".\(spec.repository)-\(spec.revision)-\(spec.digest).part")
    }

    /// Read bounded chunks even for Large. Never follow a substituted final symlink.
    package static func verify(_ url: URL, spec: ModelSpec) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw FreeglideError.noModel }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == spec.bytes else { throw FreeglideError.invalidChecksum }
        var hash = SHA256()
        var count: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            guard !Task.isCancelled else { throw FreeglideError.cancelled }
            count += Int64(chunk.count)
            guard count <= spec.bytes else { throw FreeglideError.invalidChecksum }
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard count == spec.bytes && digest == spec.digest else { throw FreeglideError.invalidChecksum }
    }

    package func verified(_ spec: ModelSpec) async throws -> URL {
        let url = file(spec)
        do { try Self.verify(url, spec: spec) }
        catch let error as FreeglideError { throw error }
        catch { throw FreeglideError.storageFailed }
        return url
    }

    package func install(_ spec: ModelSpec, via transport: any ModelTransport,
                         progress: @escaping SpeechProgress) async throws {
        do {
            if (try? await verified(spec)) != nil { return }
            guard !Task.isCancelled else { throw FreeglideError.cancelled }
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            var info = stat()
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == geteuid(), chmod(directory.path, 0o700) == 0 else { throw FreeglideError.storageFailed }
            let temporary = part(spec)
            let fd = open(temporary.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw FreeglideError.storageFailed }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw FreeglideError.busy }
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_uid == geteuid(), fchmod(fd, 0o600) == 0 else { throw FreeglideError.storageFailed }
            var offset = try handle.seekToEnd()
            if offset > spec.bytes {
                try handle.truncate(atOffset: 0)
                offset = 0
            }
            if offset < spec.bytes {
                let transfer = ModelTransfer(spec: spec, offset: Int64(offset), file: handle,
                                             write: write, progress: progress)
                try await transport.fetch(try spec.request(offset: Int64(offset)), into: transfer)
                if try transfer.needsRestart() {
                    // One retry from zero only on a consistent range rejection.
                    guard !Task.isCancelled else { throw FreeglideError.cancelled }
                    try handle.truncate(atOffset: 0)
                    let retry = ModelTransfer(spec: spec, offset: 0, file: handle, write: write, progress: progress)
                    try await transport.fetch(try spec.request(offset: 0), into: retry)
                    guard try !retry.needsRestart() else { throw FreeglideError.downloadFailed }
                }
            }
            try handle.synchronize()
            do { try Self.verify(temporary, spec: spec) }
            catch FreeglideError.invalidChecksum {
                try handle.truncate(atOffset: 0)
                throw FreeglideError.invalidChecksum
            }
            guard !Task.isCancelled else { throw FreeglideError.cancelled }
            var current = stat()
            guard lstat(temporary.path, &current) == 0, current.st_ino == info.st_ino,
                  current.st_dev == info.st_dev, current.st_nlink == 1,
                  rename(temporary.path, file(spec).path) == 0 else { throw FreeglideError.storageFailed }
        } catch let error as FreeglideError { throw error }
        catch is CancellationError { throw FreeglideError.cancelled }
        catch { throw FreeglideError.storageFailed }
    }
}

/// The version is part of the partial file identity, even across process restarts.
package final class ModelTransfer: Sendable {
    private struct State: Sendable {
        var received: Int64
        var accepted = false
        var retry = false
        var rejectedBodySize = 0
        var notified: Int64 = -1
    }
    private let state: Mutex<State>
    let spec: ModelSpec
    private let file: FileHandle
    private let write: @Sendable (FileHandle, Data) throws -> Void
    private let progress: SpeechProgress

    init(spec: ModelSpec, offset: Int64, file: FileHandle,
         write: @escaping @Sendable (FileHandle, Data) throws -> Void, progress: @escaping SpeechProgress) {
        self.spec = spec
        state = Mutex(State(received: offset))
        self.file = file
        self.write = write
        self.progress = progress
    }

    package func accept(_ response: HTTPURLResponse) throws {
        let header = response.value(forHTTPHeaderField:)
        let offset = try state.withLock { value -> Int64 in
            guard !value.accepted, !value.retry, ModelHTTPS.allowed(response.url),
                  header("X-Repo-Commit").map({ $0 == spec.revision }) ?? true,
                  (header("Content-Encoding") ?? "identity").lowercased() == "identity"
            else { throw FreeglideError.downloadFailed }
            let range = header("Content-Range")
            switch response.statusCode {
            case 200:
                guard range == nil else { throw FreeglideError.downloadFailed }
                value.received = 0
            case 206:
                guard range == "bytes \(value.received)-\(spec.bytes - 1)/\(spec.bytes)"
                else { throw FreeglideError.downloadFailed }
            case 416:
                guard value.received > 0, range == "bytes */\(spec.bytes)",
                      (0...16_384).contains(Int(header("Content-Length") ?? "0") ?? -1)
                else { throw FreeglideError.downloadFailed }
                value.retry = true
                return 0
            default: throw FreeglideError.downloadFailed
            }
            if let length = header("Content-Length"), Int64(length) != spec.bytes - value.received {
                throw FreeglideError.downloadFailed
            }
            if value.received == 0 {
                do { try file.truncate(atOffset: 0) } catch { throw FreeglideError.storageFailed }
            }
            value.accepted = true
            return value.received
        }
        progress(.downloading(received: offset, total: spec.bytes))
    }

    package func append(_ data: Data) throws {
        let update = try state.withLock { value -> Int64? in
            if value.retry {
                guard data.count <= 16_384 - value.rejectedBodySize else { throw FreeglideError.downloadFailed }
                value.rejectedBodySize += data.count
                return nil
            }
            guard value.accepted, data.count <= spec.bytes - value.received else { throw FreeglideError.downloadFailed }
            do { try write(file, data) } catch { throw FreeglideError.storageFailed }
            value.received += Int64(data.count)
            guard value.received == spec.bytes || value.received - value.notified >= 262_144 else { return nil }
            value.notified = value.received
            return value.received
        }
        if let update { progress(.downloading(received: update, total: spec.bytes)) }
    }

    func needsRestart() throws -> Bool {
        try state.withLock {
            guard $0.retry || ($0.accepted && $0.received == spec.bytes) else { throw FreeglideError.downloadFailed }
            return $0.retry
        }
    }
}
