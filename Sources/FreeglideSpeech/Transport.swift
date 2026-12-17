import Foundation
import FreeglideCore
import Synchronization

package protocol ModelTransport: Sendable {
    func fetch(_ request: URLRequest, into destination: ModelTransfer) async throws
}

package struct ModelHTTPS: ModelTransport {
    private let localProtocol: URLProtocol.Type?
    package init(localProtocol: URLProtocol.Type? = nil) { self.localProtocol = localProtocol }

    package static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(),
              url.port == nil || url.port == 443, url.user == nil, url.password == nil else { return false }
        return ["huggingface.co", "cdn-lfs.huggingface.co", "cdn-lfs.hf.co", "cdn-lfs-us-1.hf.co",
                "cdn-lfs-eu-1.hf.co", "cas-bridge.xethub.hf.co", "us.aws.cdn.hf.co"].contains(host)
    }

    package static func redirect(_ request: URLRequest, response: HTTPURLResponse,
                                 original: URLRequest?, spec: ModelSpec) -> URLRequest? {
        guard allowed(request.url),
              response.value(forHTTPHeaderField: "X-Repo-Commit").map({ $0 == spec.revision }) ?? true
        else { return nil }
        var next = request
        next.httpShouldHandleCookies = false
        for key in ["Authorization", "Cookie", "Referer"] { next.setValue(nil, forHTTPHeaderField: key) }
        for key in ["Range", "Accept-Encoding", "User-Agent"] {
            next.setValue(original?.value(forHTTPHeaderField: key), forHTTPHeaderField: key)
        }
        return next
    }

    package func fetch(_ request: URLRequest, into destination: ModelTransfer) async throws {
        guard !Task.isCancelled else { throw FreeglideError.cancelled }
        guard Self.allowed(request.url) else { throw FreeglideError.downloadFailed }
        let settings = URLSessionConfiguration.ephemeral
        if let localProtocol { settings.protocolClasses = [localProtocol] }
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForResource = 3600
        let receiver = Receiver(destination)
        let session = URLSession(configuration: settings, delegate: receiver, delegateQueue: nil)
        let task = session.dataTask(with: request)
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                receiver.start(task, continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// URLSession serializes delegate calls. Every data callback writes directly to the locked
/// partial file. Never buffer a model in RAM or forward a signed URL in diagnostics.
private final class Receiver: NSObject, URLSessionDataDelegate {
    private let transfer: ModelTransfer
    private struct State {
        var continuation: CheckedContinuation<Void, Error>?
        var error: FreeglideError?
        var completed = false
    }
    private let state = Mutex(State())

    init(_ transfer: ModelTransfer) { self.transfer = transfer }

    func start(_ task: URLSessionTask, _ continuation: CheckedContinuation<Void, Error>) {
        let ready = state.withLock {
            guard !$0.completed else { return false }
            $0.continuation = continuation
            return true
        }
        if ready { task.resume() } else { continuation.resume(throwing: FreeglideError.cancelled) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(ModelHTTPS.redirect(request, response: response, original: task.originalRequest,
                                              spec: transfer.spec))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw FreeglideError.downloadFailed }
            try transfer.accept(http)
            completionHandler(.allow)
        } catch {
            state.withLock { $0.error = error as? FreeglideError ?? .downloadFailed }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard state.withLock({ $0.error == nil }) else { return }
        do { try transfer.append(data) }
        catch {
            state.withLock { $0.error = error as? FreeglideError ?? .downloadFailed }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, failure) = state.withLock { current in
            current.completed = true
            defer { current.continuation = nil }
            return (current.continuation, current.error)
        }
        if let failure { continuation?.resume(throwing: failure) }
        else if let error {
            let cancelled = (error as? URLError)?.code == .cancelled
            continuation?.resume(throwing: cancelled ? FreeglideError.cancelled : FreeglideError.downloadFailed)
        } else { continuation?.resume() }
    }
}
