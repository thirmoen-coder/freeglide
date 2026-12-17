import Foundation
import FreeglideCore
import FreeglideSpeech
import Synchronization

private let tiny = ModelSpec(repository: "tiny", revision: "pinned", bytes: 3,
                             digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

private struct Packet: Sendable {
    let code: Int
    let headers: [String: String]
    let data: Data
    let cancel: Bool
    init(_ code: Int, _ body: String = "", _ headers: [String: String] = [:], cancel: Bool = false) {
        self.code = code
        self.headers = headers
        self.data = Data(body.utf8)
        self.cancel = cancel
    }
}

private actor ScriptedTransport: ModelTransport {
    private var packets: [Packet]
    private(set) var ranges: [String?] = []
    init(_ packets: Packet...) { self.packets = packets }
    func fetch(_ request: URLRequest, into destination: ModelTransfer) throws {
        guard let url = request.url, url.scheme == "https", url.host == "huggingface.co",
              url.path.contains("/resolve/pinned/"), !request.httpShouldHandleCookies,
              request.value(forHTTPHeaderField: "Accept-Encoding") == "identity",
              !packets.isEmpty else { throw FreeglideError.downloadFailed }
        ranges.append(request.value(forHTTPHeaderField: "Range"))
        let packet = packets.removeFirst()
        guard let response = HTTPURLResponse(url: url, statusCode: packet.code,
                                             httpVersion: nil, headerFields: packet.headers)
        else { throw FreeglideError.downloadFailed }
        try destination.accept(response)
        try destination.append(packet.data)
        if packet.cancel { throw CancellationError() }
    }
}

/// Only used on the private ephemeral session. No protocol is globally registered.
private final class LocalResponse: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "huggingface.co",
              request.value(forHTTPHeaderField: "Range") == "bytes=1-",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Range": "bytes 1-2/3", "Content-Length": "2"])
        else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("b".utf8))
        client?.urlProtocol(self, didLoad: Data("c".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor private func temporaryModels(_ body: (DiskModels) async throws -> Void) async throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(DiskModels(directory: directory))
}

@MainActor func checkModelFiles(_ suite: CheckSuite) async {
    await suite.check("Pinned revisions and only HTTPS to the model hosts") {
        for choice in SpeechModel.allCases {
            let spec = choice.spec
            let request = try spec.request(offset: 7)
            try expect(ModelHTTPS.allowed(request.url))
            try expect(request.url?.path.contains("/resolve/\(spec.revision)/") == true)
            try expect(spec.revision.count == 40 && spec.digest.count == 64)
            try expect(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Range") == "bytes=7-")
            try await expectError(.downloadFailed) { _ = try spec.request(offset: spec.bytes) }
        }
        for path in ["http://huggingface.co", "https://huggingface.co.evil.test", "https://x@huggingface.co",
                     "https://huggingface.co:444", "file:///tmp/file"] {
            try expect(!ModelHTTPS.allowed(URL(string: path)))
        }
        try expect(ModelHTTPS.allowed(URL(string: "https://cas-bridge.xethub.hf.co/file")))
        try expect(ModelHTTPS.allowed(URL(string: "https://us.aws.cdn.hf.co/file")))
        try expect(!ModelHTTPS.allowed(URL(string: "https://us.aws.cdn.hf.co.invalid/file")))
    }
    await suite.check("The production URLSession streams 206 through a local protocol without network") {
        try await temporaryModels { files in
            try Data("a".utf8).write(to: files.part(tiny))
            let transport = ModelHTTPS(localProtocol: LocalResponse.self)
            try await files.install(tiny, via: transport) { _ in }
            _ = try await files.verified(tiny)
        }
    }
    await suite.check("A redirect keeps the byte range and rejects a new version and unknown host") {
        let original = try tiny.request(offset: 1)
        guard let url = original.url, let target = URL(string: "https://us.aws.cdn.hf.co/file"),
              let good = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                         headerFields: ["X-Repo-Commit": "pinned"]),
              let bad = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                        headerFields: ["X-Repo-Commit": "other"])
        else { throw FreeglideError.invalidCommand }
        var request = URLRequest(url: target)
        for key in ["Authorization", "Cookie", "Referer"] { request.setValue("test", forHTTPHeaderField: key) }
        let next = ModelHTTPS.redirect(request, response: good, original: original, spec: tiny)
        try expect(next?.value(forHTTPHeaderField: "Range") == "bytes=1-")
        try expect(next?.httpShouldHandleCookies == false)
        for key in ["Authorization", "Cookie", "Referer"] { try expect(next?.value(forHTTPHeaderField: key) == nil) }
        try expect(ModelHTTPS.redirect(request, response: bad, original: original, spec: tiny) == nil)
        request.url = URL(string: "https://elsewhere.invalid")
        try expect(ModelHTTPS.redirect(request, response: good, original: original, spec: tiny) == nil)
    }
    await suite.check("An interrupted download resumes twice. Private file and full checksum") {
        try await temporaryModels { files in
            let script = ScriptedTransport(Packet(200, "a", ["Content-Length": "3"], cancel: true),
                Packet(206, "b", ["Content-Range": "bytes 1-2/3"], cancel: true),
                Packet(206, "c", ["Content-Range": "bytes 2-2/3", "Content-Length": "1", "X-Repo-Commit": "pinned"]))
            for prefix in ["a", "ab"] {
                try await expectError(.cancelled) { try await files.install(tiny, via: script) { _ in } }
                try expect(try Data(contentsOf: files.part(tiny)) == Data(prefix.utf8))
                try await expectError(.noModel) { _ = try await files.verified(tiny) }
            }
            let updates = Mutex<[SpeechStatus]>([])
            try await files.install(tiny, via: script) { value in updates.withLock { $0.append(value) } }
            try expect(updates.withLock { $0.last } == .downloading(received: 3, total: 3))
            let file = try await files.verified(tiny)
            try expect(try Data(contentsOf: file) == Data("abc".utf8))
            try expect(!FileManager.default.fileExists(atPath: files.part(tiny).path))
            for (url, mode) in [(file, 0o600), (file.deletingLastPathComponent(), 0o700)] {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                try expect(attrs[.posixPermissions] as? Int == mode)
            }
            try await files.install(tiny, via: script) { _ in }
            try expect(await script.ranges == [nil, "bytes=1-", "bytes=2-"])
        }
    }
    await suite.check("HTTP 200 after Range replaces the prefix. A checked 416 restarts once") {
        for retry in [false, true] {
            try await temporaryModels { files in
                try Data("x".utf8).write(to: files.part(tiny))
                let script = retry ? ScriptedTransport(Packet(416, "", ["Content-Range": "bytes */3"]),
                                                        Packet(200, "abc")) : ScriptedTransport(Packet(200, "abc"))
                try await files.install(tiny, via: script) { _ in }
                try expect(await script.ranges == (retry ? ["bytes=1-", nil] : ["bytes=1-"]))
                _ = try await files.verified(tiny)
            }
        }
    }
    await suite.check("Wrong version, range, length, encoding, truncation and HTTP errors are rejected") {
        let packets = [Packet(200, "abc", ["X-Repo-Commit": "new"]),
                       Packet(200, "abc", ["Content-Length": "4"]),
                       Packet(200, "abc", ["Content-Encoding": "gzip"]),
                       Packet(200, "abc", ["Content-Range": "bytes 0-2/3"]),
                       Packet(206, "bc", ["Content-Range": "bytes 0-1/3"]),
                       Packet(206, "bc", ["Content-Range": "bytes 1-2/4"]),
                       Packet(206, "bc"), Packet(416, "", ["Content-Range": "bytes */4"]),
                       Packet(416, String(repeating: "x", count: 16_385), ["Content-Range": "bytes */3"]),
                       Packet(200, "abcd"), Packet(200, "a"), Packet(404), Packet(503)]
        for packet in packets {
            try await temporaryModels { files in
                try Data("a".utf8).write(to: files.part(tiny))
                try await expectError(.downloadFailed) {
                    try await files.install(tiny, via: ScriptedTransport(packet)) { _ in }
                }
                try await expectError(.noModel) { _ = try await files.verified(tiny) }
            }
        }
    }
    await suite.check("Wrong SHA-256, full disk and a good model that must be kept") {
        try await temporaryModels { files in
            let url = files.file(tiny)
            try Data("old".utf8).write(to: url)
            try await expectError(.invalidChecksum) { _ = try await files.verified(tiny) }
            try await expectError(.invalidChecksum) {
                try await files.install(tiny, via: ScriptedTransport(Packet(200, "abd"))) { _ in }
            }
            try expect(try Data(contentsOf: url) == Data("old".utf8))
            try expect(try Data(contentsOf: files.part(tiny)).isEmpty)
            let full = DiskModels(directory: url.deletingLastPathComponent()) { _, _ in
                throw POSIXError(.ENOSPC)
            }
            try await expectError(.storageFailed) {
                try await full.install(tiny, via: ScriptedTransport(Packet(200, "abc"))) { _ in }
            }
            try expect(try Data(contentsOf: url) == Data("old".utf8))
            try Data("abc".utf8).write(to: url)
            let none = ScriptedTransport(Packet(200, "bad"))
            try await full.install(tiny, via: none) { _ in }
            try expect(await none.ranges.isEmpty)
            _ = try await files.verified(tiny)
        }
    }
    await suite.check("A complete partial file is verified without network. A symbolic link cannot overwrite a file") {
        try await temporaryModels { files in
            try Data("abc".utf8).write(to: files.part(tiny))
            let none = ScriptedTransport()
            try await files.install(tiny, via: none) { _ in }
            let destination = files.file(tiny)
            try Data("old".utf8).write(to: destination)
            try FileManager.default.createSymbolicLink(at: files.part(tiny), withDestinationURL: destination)
            try await expectError(.storageFailed) { try await files.install(tiny, via: none) { _ in } }
            try expect(try Data(contentsOf: destination) == Data("old".utf8))
        }
    }
}
