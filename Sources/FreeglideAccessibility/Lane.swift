import Dispatch
import Foundation
import FreeglideCore
import Synchronization

/// The timer, task cancellation and the very last dispatch check use one gate.
/// No blocking system call runs under its lock.
final class AXDeadline: Sendable {
    private struct State: Sendable {
        var failure: FreeglideError?
        var interrupt: (@Sendable (FreeglideError) -> Void)?
    }
    private let state = Mutex(State())
    private let end: ContinuousClock.Instant

    init(_ duration: Duration) { end = .now + duration }

    var left: Duration { ContinuousClock.now.duration(to: end) }

    func check() throws {
        if let failure = state.withLock({ $0.failure }) { throw failure }
        guard .now < end else { throw FreeglideError.timeout }
    }

    func begin(_ permit: ExecutionPermit, expires: ContinuousClock.Instant) throws {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            guard .now < end else { throw FreeglideError.timeout }
            guard .now < expires else { throw FreeglideError.staleTarget }
            try permit.beginDispatch()
        }
    }

    func install(_ interrupt: @escaping @Sendable (FreeglideError) -> Void) -> FreeglideError? {
        state.withLock {
            if let failure = $0.failure { return failure }
            $0.interrupt = interrupt
            return nil
        }
    }

    func interrupt(_ error: FreeglideError) {
        let callback = state.withLock { state -> (@Sendable (FreeglideError) -> Void)? in
            guard state.failure == nil else { return nil }
            state.failure = error
            defer { state.interrupt = nil }
            return state.interrupt
        }
        callback?(error)
    }

    func finish() -> Bool {
        state.withLock {
            $0.interrupt = nil
            return $0.failure == nil
        }
    }
}

/// Only this queue accesses Session (including its non-Sendable AX handles).
/// At most one outstanding operation, even when a client has already timed out.
final class AXLane: @unchecked Sendable {
    private let queue = DispatchQueue(label: "accessibility.serial", qos: .userInitiated)
    private let busy = Mutex(false)
    private let session: Session
    let budget: Int

    init(_ transport: any AXTransport, milliseconds: Int, lifetime: Duration) {
        self.budget = min(1_500, max(1, milliseconds))
        self.session = Session(transport, lifetime: min(.seconds(25), max(.milliseconds(1), lifetime)))
    }

    /// `limit` shortens one polled reading, or gives the press itself time after the reading before it.
    func run<T: Sendable>(within limit: Duration? = nil,
                          _ operation: @escaping @Sendable (Session, AXDeadline) throws -> T) async throws -> T {
        let budget = limit.map { min(3_000, max(1, Int($0 / .milliseconds(1)))) } ?? budget
        let gate = AXDeadline(.milliseconds(budget))
        guard busy.withLock({ if $0 { return false }; $0 = true; return true }) else { throw FreeglideError.busy }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<T, any Error>) in
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
                timer.schedule(deadline: .now() + .milliseconds(budget))
                timer.setEventHandler { gate.interrupt(.timeout) }
                timer.activate()
                if let error = gate.install({ error in
                    timer.cancel()
                    reply.resume(throwing: error)
                }) {
                    timer.cancel()
                    busy.withLock { $0 = false }
                    reply.resume(throwing: error)
                    return
                }
                queue.async { [self] in
                    let result = Result {
                        try gate.check()
                        session.expire()
                        let value = try operation(session, gate)
                        try gate.check()
                        return value
                    }
                    scheduleExpiry()
                    busy.withLock { $0 = false }
                    timer.cancel()
                    if gate.finish() { reply.resume(with: result) }
                }
            }
        } onCancel: {
            gate.interrupt(.cancelled)
        }
    }

    // Keep only one timer for the active reference, even during rapid polling.
    private var expiry: ContinuousClock.Instant?
    private func scheduleExpiry() {
        guard let next = session.nextExpiry, expiry == nil || next < (expiry ?? next) else { return }
        expiry = next
        let delay = max(Duration.zero, ContinuousClock.now.duration(to: next)).components
        queue.asyncAfter(deadline: .now() + .nanoseconds(Int(delay.seconds) * 1_000_000_000
                         + Int(delay.attoseconds / 1_000_000_000))) { [weak self] in
            guard let self, self.expiry == next else { return }
            self.expiry = nil
            self.session.expire()
            self.scheduleExpiry()
        }
    }
}
