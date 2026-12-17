import Dispatch
import Foundation
import FreeglideCore

/// The injected clock shares the epoch of Approval.expiresAt. Dispatch timestamps
/// always come from the same uptime clock as ExecutionPermit.beginDispatch().
package typealias AgentNow = @Sendable () -> ContinuousClock.Instant

struct Session: Sendable {
    let command: Command
    let stop: StopSignal
    let events: EventSink
    let now: AgentNow
    let log: any ActivityLog

    func check() throws {
        guard !stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
    }

    /// A structured race would still join a service which ignored cancellation.
    /// Only the first result wins. Workers receive values, never the run state.
    /// StopSignal is synchronous and has no notification API, so also sample it
    /// during a suspended call. The timer is cancelled on every exit.
    func call<T: Sendable>(until deadline: ContinuousClock.Instant? = nil,
                           cleanup: Bool = false,
                           _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        if cleanup && Task.isCancelled {
            // AsyncStream ends immediately in a cancelled parent. Give ordered
            // terminal notifications their own strictly bounded wait instead.
            return try await Task.detached {
                try await call(until: deadline, cleanup: true, operation)
            }.value
        }
        if !cleanup { try check() }
        let start = now()
        let limit = deadline ?? start + (cleanup ? .milliseconds(15) : .seconds(2))
        guard start < limit else { throw FreeglideError.timeout }
        let hardLimit = ContinuousClock.now + start.duration(to: limit)
        let (results, sink) = AsyncStream<Result<T, FreeglideError>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task.detached { [stop, now] in
            defer { sink.finish() }
            guard !Task.isCancelled, cleanup || !stop.isStopped else { return }
            guard now() < limit, .now < hardLimit else { sink.yield(.failure(.timeout)); return }
            do { sink.yield(.success(try await operation())) }
            catch is CancellationError { sink.yield(.failure(.cancelled)) }
            catch { sink.yield(.failure(error as? FreeglideError ?? .unavailable)) }
        }
        let watchdog = Task.detached { [stop, now] in
            while !Task.isCancelled {
                if !cleanup && stop.isStopped {
                    sink.yield(.failure(.cancelled))
                    return
                }
                let remaining = min(now().duration(to: limit), ContinuousClock.now.duration(to: hardLimit))
                if remaining <= .zero {
                    sink.yield(.failure(.timeout))
                    return
                }
                do { try await Task.sleep(for: min(.milliseconds(4), remaining)) }
                catch { return }
            }
        }
        defer {
            sink.finish()
            watchdog.cancel()
            worker.cancel()
        }
        var iterator = results.makeAsyncIterator()
        let result = await iterator.next()
        if !cleanup { try check() }
        guard now() < limit, .now < hardLimit else { throw FreeglideError.timeout }
        guard let result else { throw FreeglideError.cancelled }
        return try result.get()
    }

    func emit(_ event: AgentEvent, until deadline: ContinuousClock.Instant? = nil) async throws {
        try await call(until: deadline) { [command, events] in await events(command.id, event) }
    }

    func record(_ entry: LogEntry, cleanup: Bool = false) async throws {
        // On cold start a full journal must pass schema checks before the
        // first append. The interrupt path keeps the short cleanup deadline.
        let deadline = !cleanup && entry.milestone == .route ? now() + .seconds(6) : nil
        try await call(until: deadline, cleanup: cleanup) { [log] in
            do { try await log.append(entry) }
            catch { throw FreeglideError.storageFailed }
        }
    }
}

/// Local to one invocation of run, including across actor reentrancy.
struct Progress {
    let id: UUID
    var route: Route?
    var step = 0
    var action: ActionKind?
    var risk: RiskLevel?
    var permit: ExecutionPermit?
    var effect: EffectStatus = .notSent
    var dispatchAttempted = false
    /// An earlier recipe step was delivered but not confirmed. The run can then never end as done.
    var unconfirmed = false

    mutating func start(_ number: Int) {
        self = Progress(id: id, route: route, step: number, unconfirmed: unconfirmed)
    }

    func entry(_ milestone: Milestone, at timestamp: UInt64 = DispatchTime.now().uptimeNanoseconds,
               reason: FreeglideError? = nil, status: EffectStatus? = nil, approved: Bool? = nil) -> LogEntry {
        LogEntry(runID: id, step: step, milestone: milestone, uptimeNS: timestamp,
                 route: route, risk: risk, reason: reason, action: action, effect: status, approved: approved)
    }
}
