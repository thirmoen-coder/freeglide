import Foundation
import FoundationModels
import FreeglideCore
import FreeglideSkills
import Synchronization

/// A turn proposes one action. It has neither execution tools nor approval state.
public actor LocalPlanner: Planner {
    // Keep headroom inside the coordinator's eight-second planning deadline.
    private static let turnLimit: Duration = .seconds(7)
    private let model: any PlanningModel
    private let timeout: Duration
    private var planning = false

    public init() {
        model = DeviceModel()
        timeout = Self.turnLimit
    }

    package init(model: any PlanningModel, timeout: Duration? = nil) {
        self.model = model
        self.timeout = timeout ?? Self.turnLimit
    }

    public func status() async -> ModelStatus {
        await bounded(timeout: timeout) { [model] in await model.readiness() } ?? .notReady
    }

    public func prewarm() async {
        _ = await bounded(timeout: timeout) { [model] in
            guard await model.readiness() == .available, !Task.isCancelled else { return }
            await model.prewarm()
        }
    }

    public func next(_ request: PlanRequest, stop: StopSignal) async -> PlanDecision {
        guard !stop.isStopped, !Task.isCancelled else { return .ask(.cancelled) }
        guard !planning else { return .ask(.busy) }
        planning = true
        defer { planning = false }
        let result = await bounded(timeout: timeout, stop: stop) { [model] in
            await Self.propose(request, model: model, stop: stop)
        }
        guard !stop.isStopped, !Task.isCancelled else { return .ask(.cancelled) }
        return result ?? .ask(.timeout)
    }

    private static func propose(_ request: PlanRequest, model: any PlanningModel,
                                stop: StopSignal) async -> PlanDecision {
        // The note template is fully grounded by the parser and by the independent
        // Goals check in Agent. This path works even without Apple Intelligence.
        if request.command.binding.bundleID == "com.apple.Notes",
           request.command.text.firstMatch(of: /\bnotat +som +(?:heter|heiter)\b/.ignoresCase()) != nil {
            do {
                let goals = try PlannerText.goals(request.command.text)
                guard goals.count == 3, goals.first?.userLabel == PlannerText.newNote else {
                    return .ask(.invalidPlan)
                }
                return try GroundedTurn(request).proposal
            } catch let error as FreeglideError { return .ask(error) }
            catch { return .ask(.invalidPlan) }
        }
        guard await model.readiness() == .available else { return .ask(.noModel) }
        do {
            try checkStop(stop)
            let turn = try GroundedTurn(request)
            try checkStop(stop)
            let usage = try await model.usage(for: turn.input)
            try usage.validate()
            try checkStop(stop)
            let last = Mutex<GeneratedContent?>(nil)
            try await model.generate(turn.input) { snapshot in
                try checkStop(stop)
                last.withLock { $0 = snapshot }
            }
            try checkStop(stop)
            guard let content = last.withLock({ $0 }) else { return .ask(.invalidPlan) }
            return try turn.decision(for: content)
        } catch is CancellationError {
            return .ask(.cancelled)
        } catch let reason as FreeglideError {
            return .ask(reason)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            return .ask(.limitExceeded)
        } catch LanguageModelSession.GenerationError.assetsUnavailable,
                LanguageModelSession.GenerationError.unsupportedLanguageOrLocale {
            return .ask(.noModel)
        } catch {
            // Refusals, guardrails and malformed streams are terminal. No raw errors escape.
            return .ask(.invalidPlan)
        }
    }

    private static func checkStop(_ stop: StopSignal) throws {
        guard !stop.isStopped, !Task.isCancelled else { throw CancellationError() }
    }
}

/// A task group would wait for an uncooperative model even after its deadline.
/// Each invocation owns a single-use channel. Late yields have no listener.
private func bounded<Value: Sendable>(timeout: Duration, stop: StopSignal? = nil,
                                      operation: @escaping @Sendable () async -> Value) async -> Value? {
    let deadline = ContinuousClock.now + timeout
    guard !Task.isCancelled, stop?.isStopped != true, deadline > .now else { return nil }
    let (values, channel) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let work = Task {
        guard !Task.isCancelled else { return }
        channel.yield(await operation())
        channel.finish()
    }
    let watchdog = Task {
        while !Task.isCancelled, stop?.isStopped != true, ContinuousClock.now < deadline {
            let wake = stop == nil ? deadline : min(deadline, .now + .milliseconds(5))
            try await Task.sleep(until: wake, clock: .continuous)
        }
        channel.finish()
    }
    defer {
        channel.finish()
        work.cancel()
        watchdog.cancel()
    }
    var iterator = values.makeAsyncIterator()
    let value = await iterator.next()
    guard !Task.isCancelled, stop?.isStopped != true, ContinuousClock.now < deadline else { return nil }
    return value
}

extension LocalPlanner: SkillPlanning {
    /// At most one tool is eligible. Only its fixed name reaches the model,
    /// never the target, calendar, message, command text or AX labels.
    package func select(_ tool: String, for request: PlanRequest, stop: StopSignal) async throws -> UUID {
        guard !planning else { throw FreeglideError.busy }
        guard !stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
        let screen = request.snapshot
        let expires = screen.observedAt + .seconds(15)
        guard request.completed.isEmpty, request.command.binding == screen.binding,
              !screen.isRestricted, !screen.elements.contains(where: \.isProtected),
              screen.observedAt <= .now, expires > .now, screen.binding.pid > 0,
              screen.binding.launchedAt > 0, !screen.binding.bundleID.isEmpty,
              ["calendar", "reminder", "agenda", "files", "mailDraftOrLookup", "weather", "search",
               "calculate", "readColumn", "volume", "brightness", "appearance", "settings", "screenshot"].contains(tool)
        else { throw FreeglideError.invalidPlan }
        planning = true
        defer { planning = false }
        let result: Result<UUID, FreeglideError>? = await bounded(timeout: timeout, stop: stop) { [model] in
            guard await model.readiness() == .available else { return .failure(.noModel) }
            do {
                let input = try ModelInput(verb: .skill, label: tool, verified: [], rows: ["1|skill|" + tool])
                try await model.usage(for: input).validate()
                try Self.checkStop(stop)
                let last = Mutex<GeneratedContent?>(nil)
                try await model.generate(input) { frame in
                    try Self.checkStop(stop)
                    last.withLock { $0 = frame }
                }
                guard let value = last.withLock({ $0 }) else { return .failure(.invalidPlan) }
                let choice = try Choice(value)
                switch (choice.verb, choice.alias) {
                case (.skill, 1): return .success(screen.id)
                case (.ask, 0): return .failure(.ambiguous)
                case (.stop, 0): return .failure(.cancelled)
                default: return .failure(.invalidPlan)
                }
            } catch let error as FreeglideError { return .failure(error) }
            catch { return .failure(.invalidPlan) }
        }
        guard !stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
        guard let result, expires > .now else { throw FreeglideError.timeout }
        return try result.get()
    }
}
