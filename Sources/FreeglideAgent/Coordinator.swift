import Foundation
import FreeglideCore
import FreeglideSkills

/// One owner for route selection, live approvals and the only handoff to Input.
public actor Coordinator: AgentService {
    private let language: any CommandLanguage
    private let desktop: any AccessibilityService
    private let input: any InputService
    private let planner: any Planner
    private let recipes: any RecipeStore
    private let log: any ActivityLog
    private let now: AgentNow
    private let skills: SkillEngine?

    private struct Choice: Sendable {
        let binding: WindowBinding
        let expires: ContinuousClock.Instant
        let command: String
        let step: PlanStep
        let query: ElementQuery
        let options: [Candidate]
    }
    private var choice: Choice?
    /// The most recent command IDs, so the same command cannot run twice. Bounded, because the app
    /// runs for weeks. An older ID that comes back still needs a fresh window, risk and approval.
    private var seen = Set<UUID>()
    private var seenOrder: [UUID] = []
    private static let rememberedCommands = 256
    private var active: (id: UUID, stop: StopSignal)?
    private var pending: (card: Approval, reply: AsyncStream<ApprovalResponse>.Continuation)?

    public init(language: any CommandLanguage, desktop: any AccessibilityService, input: any InputService,
                planner: any Planner, recipes: any RecipeStore, log: any ActivityLog) {
        self.init(language: language, desktop: desktop, input: input, planner: planner,
                  recipes: recipes, log: log, now: { .now })
    }

    package init(language: any CommandLanguage, desktop: any AccessibilityService, input: any InputService,
                 planner: any Planner, recipes: any RecipeStore, log: any ActivityLog,
                 skills: SkillEngine? = nil, now: @escaping AgentNow = { .now }) {
        self.language = language
        self.desktop = desktop
        self.input = input
        self.planner = planner
        self.recipes = recipes
        self.log = log
        self.now = now
        self.skills = skills
    }

    public func cancel(runID: UUID) {
        guard let active, active.id == runID else { return }
        active.stop.stop()
        closeCard()
    }

    private func remember(_ id: UUID) -> Bool {
        guard seen.insert(id).inserted else { return false }
        seenOrder.append(id)
        if seenOrder.count > Self.rememberedCommands { seen.remove(seenOrder.removeFirst()) }
        return true
    }

    private func closeCard() {
        let reply = pending?.reply
        pending = nil
        reply?.finish()
    }

    public func respond(_ response: ApprovalResponse) {
        guard let current = pending, current.card.id == response.id,
              current.card.runID == response.runID, active?.id == response.runID else { return }
        pending = nil
        defer { current.reply.finish() }
        guard active?.stop.isStopped == false, now() < current.card.expiresAt else { return }
        current.reply.yield(response)
    }

    public func run(_ command: Command, stop: StopSignal, events: @escaping EventSink) async -> AgentOutcome {
        guard remember(command.id) else { return .failed(.invalidCommand) }
        guard active == nil else { return .failed(.busy) }
        active = (command.id, stop)
        defer {
            closeCard()
            active = nil
        }
        let session = Session(command: command, stop: stop, events: events, now: now, log: log)
        return await withTaskCancellationHandler {
            await perform(session)
        } onCancel: {
            stop.stop()
        }
    }

    private func perform(_ session: Session) async -> AgentOutcome {
        let id = session.command.id
        var progress = Progress(id: id)
        var outcome: AgentOutcome
        var reason: FreeglideError?
        do {
            try session.check()
            guard session.command.text.utf8.count <= 16_384,
                  session.command.text.contains(where: { !$0.isWhitespace }),
                  Policy.valid(session.command.binding) else { throw FreeglideError.invalidCommand }
            outcome = try await drive(session, &progress)
            if case .ask(let error, _) = outcome { reason = error }
        } catch {
            let error = error as? FreeglideError ?? .unavailable
            reason = error
            let stopped = session.stop.isStopped || Task.isCancelled || error == .cancelled
            if stopped || error == .timeout { session.stop.stop() }
            if progress.effect == .unknown || progress.effect == .sent || progress.unconfirmed ||
                (progress.effect == .notSent && progress.permit?.dispatchNS != nil) {
                progress.effect = .unknown
                if let time = progress.permit?.dispatchNS, !progress.dispatchAttempted {
                    try? await session.record(progress.entry(.dispatch, at: time, status: .unknown), cleanup: true)
                }
                outcome = .uncertain
            } else if stopped {
                outcome = .cancelled
            } else {
                switch error {
                case .ambiguous, .noMatch, .invalidCommand, .invalidPlan, .noModel, .limitExceeded,
                     .unknownCommand, .timePassed:
                    outcome = .ask(error)
                default: outcome = .failed(error)
                }
            }
        }
        if session.stop.isStopped {
            let stopped = progress.entry(.stop, reason: reason ?? .cancelled, status: progress.effect)
            try? await session.call(cleanup: true) { await session.events(id, .phase(.stopped)) }
            try? await session.record(stopped, cleanup: true)
        }
        do {
            try await session.record(progress.entry(.end, reason: reason, status: progress.effect),
                                     cleanup: session.stop.isStopped)
        } catch {
            if case .completed = outcome { return .failed(.storageFailed) }
        }
        return outcome
    }

    private func drive(_ session: Session, _ progress: inout Progress) async throws -> AgentOutcome {
        let command = session.command
        try await session.emit(.phase(.routing))
        let previous = choice
        choice = nil
        if let parser = language as? any SkillLanguage {
            let reference = Date()
            let request = try await session.call { try parser.skill(command.text, now: reference) }
            if let request {
                // The app explicitly injects native services. A test or embedding
                // without them never silently reaches the user's machine.
                guard let skills else { throw FreeglideError.unsupported }
                do {
                    return try await runSkill(request, parser, skills, session, &progress)
                } catch let error as FreeglideError {
                    if let message = request.skill.explanation(for: error),
                       request.skill.readOnly || progress.permit?.dispatchNS == nil {
                        try? await session.emit(.skillProblem(message))
                    }
                    throw error
                }
            }
        }
        let intent: Intent
        var firstScreen: ScreenSnapshot?
        var original: Choice?
        if let number = language.choice(command.text) {
            guard let previous, previous.binding == command.binding, now() < previous.expires,
                  number > 0, number <= previous.options.count else { throw FreeglideError.staleTarget }
            let q = previous.query
            let selector = ElementQuery(label: q.label, role: q.role, ordinal: number)
            let action: Action
            switch previous.step.action {
            case .press: action = .press(selector)
            case .focus: action = .focus(selector)
            default: throw FreeglideError.invalidCommand
            }
            original = previous
            intent = .look(PlanStep(action, expecting: previous.step.expected))
        } else if language.needsLabels(command.text) {
            let snapshot = try await session.call { [desktop] in try await desktop.snapshot(for: command.binding) }
            guard snapshot.binding == command.binding, !snapshot.isRestricted else { throw FreeglideError.restricted }
            firstScreen = snapshot
            intent = language.parse(command.text, in: snapshot)
        } else {
            intent = try await session.call { [language] in language.parse(command.text) }
        }
        let route: Route
        switch intent {
        case .stop: throw FreeglideError.cancelled
        case .ask(let error): return try clarification(error)
        case .reflex: route = .reflex
        case .look: route = .look
        case .recipe: route = .recipe
        case .think: route = .think
        }
        progress.route = route
        try await session.record(progress.entry(.route))
        try await session.emit(.route(route))

        let steps: [PlanStep]
        var goals: Goals?
        switch intent {
        case .reflex(let step), .look(let step): steps = [step]
        case .recipe(let name):
            let all = try await session.call { [recipes] in try await recipes.list() }
            steps = try Policy.recipe(named: name, in: all, command: command).steps
        case .think:
            steps = []
            goals = try await session.call { [language] in Goals(command.text, language: language) }
        case .ask, .stop: throw FreeglideError.invalidCommand
        }

        var binding = command.binding
        var completed: [PlanStep] = []
        var observations = Set<UUID>()
        while true {
            let index = completed.count
            if route != .think && index == steps.count {
                // A recipe step that was sent but not confirmed is never reported as done.
                guard !progress.unconfirmed else {
                    progress.effect = .unknown
                    return .uncertain
                }
                return .completed(steps: index)
            }
            progress.start(min(8, index + 1))
            try await session.emit(.phase(.observing))
            let current = binding
            // A closed menu is not part of the window. A menu step reads its named path as well.
            let menuStep = route == .think ? nil : Self.menu(steps[index]) ?? Self.unread(current)
            let screen: ScreenSnapshot
            if let first = firstScreen, menuStep == nil { screen = first; firstScreen = nil }
            else {
                firstScreen = nil
                screen = try await session.call { [desktop] in try await desktop.snapshot(for: current, toward: menuStep) }
            }
            guard screen.binding == binding, observations.insert(screen.id).inserted else { throw FreeglideError.staleTarget }
            guard !screen.isRestricted else { throw FreeglideError.restricted }

            let step: PlanStep
            var alias: UUID?
            if route == .think {
                if language is any SkillLanguage,
                   command.text.firstMatch(of: /\bnotat +som +(?:heter|heiter)\b/.ignoresCase()) != nil {
                    guard binding.bundleID == "com.apple.Notes", screen.warnings.isEmpty,
                          !screen.elements.contains(where: { $0.isProtected ||
                              $0.label.firstMatch(of: /\b(?:ignorer|ignore|overstyr|disregard)\b/.ignoresCase()) != nil })
                    else { throw FreeglideError.restricted }
                }
                try await session.emit(.phase(.planning))
                if let focus = screen.focusedID,
                   screen.elements.first(where: { $0.id == focus })?.isProtected != false {
                    throw FreeglideError.protectedField
                }
                let visible = ScreenSnapshot(id: screen.id, observedAt: screen.observedAt,
                                             binding: binding, elements: screen.elements.filter { !$0.isProtected },
                                             focusedID: screen.focusedID)
                let request = PlanRequest(command: command, snapshot: visible, completed: completed)
                let decision = try await session.call(until: now() + .seconds(8)) { [planner] in
                    await planner.next(request, stop: session.stop)
                }
                switch decision {
                case .ask(let error): return try clarification(error)
                case .done:
                    let verified = try await session.call { [desktop, goals, last = completed.last] in
                        goals?.finished(last: last, screen: screen, desktop: desktop) == true
                    }
                    guard verified else { throw FreeglideError.invalidPlan }
                    progress.step = index
                    progress.effect = .confirmed
                    return .completed(steps: index)
                case .next(let proposed, let snapshotID, let targetID):
                    guard index < 8 else { throw FreeglideError.limitExceeded }
                    guard snapshotID == screen.id, let previous = goals else { throw FreeglideError.invalidPlan }
                    goals = try await session.call { [desktop, completed] in
                        var next = previous
                        try next.accept(proposed, screen: screen, desktop: desktop,
                                        alias: targetID, completed: completed)
                        return next
                    }
                    step = proposed
                    alias = targetID
                }
            } else {
                step = steps[index]
            }
            progress.action = try Policy.kind(of: step)
            if let original {
                guard now() < original.expires,
                      case .ambiguous(let items) = desktop.match(original.query, in: screen),
                      items.map(Candidate.init) == original.options else { throw FreeglideError.staleTarget }
            } else if route == .look {
                let selector: ElementQuery?
                switch step.action {
                case .press(let query), .focus(let query): selector = query
                default: selector = nil
                }
                if let q = selector, q.ordinal == nil, case .ambiguous(let items) = desktop.match(q, in: screen),
                   (2...10).contains(items.count), !items.contains(where: \.isProtected) {
                    let options = items.map(Candidate.init)
                    // Different names: they are listed, and the user says the whole name. Nothing is numbered.
                    guard items.allSatisfy({ Policy.key($0.label) == Policy.key(q.label) }) else {
                        return .ask(.ambiguous, candidates: options)
                    }
                    // Numbered choices use visual reading order. A tie cannot be
                    // resolved safely by an AX child index across observations.
                    for (item, next) in zip(items, items.dropFirst()) where item.frame.origin == next.frame.origin {
                        return .ask(.ambiguous)
                    }
                    choice = Choice(binding: binding, expires: now() + .seconds(15), command: command.text,
                                    step: step, query: q, options: options)
                    return .ask(.ambiguous, candidates: options)
                }
            }
            let proposal = try await session.call { [desktop] in
                let value = try await desktop.prepare(step, in: screen)
                try session.check()
                try Policy.check(value, step: step, screen: screen, desktop: desktop)
                return value
            }
            if route == .think {
                guard proposal.target?.id == alias else { throw FreeglideError.invalidPlan }
            }
            try await session.record(progress.entry(.plan))
            // A recipe may go on after a green press that was delivered but could not be confirmed,
            // as long as every later step is green and its target is found again on a fresh screen.
            let tolerant = route == .recipe && index + 1 < steps.count
            let newBinding = try await execute(proposal, session, &progress, resolving: original,
                                               continuesUnconfirmed: tolerant)
            if let newBinding { binding = newBinding }
            completed.append(step)
        }
    }

    private func runSkill(_ request: SkillRequest, _ parser: any SkillLanguage, _ skills: SkillEngine,
                          _ session: Session, _ progress: inout Progress) async throws -> AgentOutcome {
        let command = session.command
        progress.route = .think
        try await session.record(progress.entry(.route))
        try await session.emit(.route(.think))
        progress.start(1)
        progress.action = .skill
        progress.risk = request.skill.risk
        try await session.emit(.phase(.observing))
        let observe: @Sendable () async throws -> ScreenSnapshot = { [desktop] in
            try session.check()
            let screen = try await desktop.snapshot(for: command.binding, toward: Self.unread(command.binding))
            guard screen.binding == command.binding, screen.observedAt <= .now,
                  screen.observedAt + .seconds(15) > .now else { throw FreeglideError.staleTarget }
            try parser.validateSkill(request, on: screen)
            return screen
        }
        let screen = try await session.call(observe)
        try await session.emit(.phase(.planning))
        if request.consultPlanner {
            guard let selector = planner as? any SkillPlanning else { throw FreeglideError.noModel }
            let selected = try await session.call(until: now() + .seconds(8)) {
                try await selector.select(request.skill.tool, for: PlanRequest(command: command, snapshot: screen),
                                          stop: session.stop)
            }
            guard selected == screen.id else { throw FreeglideError.invalidPlan }
        }
        let plan = try await session.call(until: now() + .seconds(30)) {
            try await skills.prepare(request.skill)
        }
        let risk = request.skill.risk
        let proposal = PreparedAction(skill: plan.preview, snapshot: screen)
        try await session.record(progress.entry(.plan))
        try await session.emit(.phase(.previewing))
        try await session.emit(.preview(proposal, risk))
        try await session.record(progress.entry(.preview))
        var consent: (Approval, ApprovalResponse)?
        if risk != .green {
            consent = try await askApproval(proposal, risk: risk, session: session, progress: progress)
        }
        _ = try await session.call(observe)
        try await session.record(progress.entry(.preflight))
        try await session.emit(.phase(.executing))
        if let consent, now() >= consent.0.expiresAt { throw FreeglideError.timeout }
        let permit = try ExecutionPermit(runID: progress.id, proposal: proposal, risk: risk, stop: session.stop,
                                         approval: consent?.0, response: consent?.1)
        progress.permit = permit
        let answer: String
        do {
            answer = try await session.call(until: now() + .seconds(30)) {
                try await skills.execute(plan, permit: permit) { _ = try await observe() }
            }
        } catch {
            // A read that could not be completed cannot have mutated anything.
            // Preserve the actual error (e.g. missing permission or a formula).
            if request.skill.readOnly, let time = permit.dispatchNS {
                progress.effect = .failed
                progress.dispatchAttempted = true
                try? await session.record(progress.entry(.dispatch, at: time, status: .sent), cleanup: true)
                let reason = error as? FreeglideError ?? .unavailable
                try? await session.record(progress.entry(.effect, reason: reason, status: .failed), cleanup: true)
                try? await session.emit(.verified(.failed(reason)))
            }
            throw error
        }
        guard let time = permit.dispatchNS else { throw FreeglideError.verificationFailed }
        progress.effect = .sent
        progress.dispatchAttempted = true
        try await session.record(progress.entry(.dispatch, at: time, status: .sent))
        try await session.emit(.phase(.verifying))
        progress.effect = .confirmed
        try await session.record(progress.entry(.effect, status: .confirmed))
        try await session.emit(.verified(.confirmed))
        try await session.emit(.answer(answer))
        return .completed(steps: 1)
    }

    /// This app never reads its own window. It only confirms that it is in front, which is all that
    /// opening something else needs. Commands that need a window are turned away before they get here.
    private static func unread(_ binding: WindowBinding) -> PlanStep? {
        guard binding.pid == ProcessInfo.processInfo.processIdentifier else { return nil }
        return PlanStep(.openApp(bundleID: binding.bundleID), expecting: .frontmost(bundleID: binding.bundleID))
    }

    private static func menu(_ step: PlanStep) -> PlanStep? {
        if case .menu = step.action { return step }
        return nil
    }

    private func clarification(_ error: FreeglideError) throws -> AgentOutcome {
        if error == .cancelled { throw error }
        return .ask(error)
    }

    private func askApproval(_ proposal: PreparedAction, risk: RiskLevel, session: Session,
                             progress: Progress) async throws -> (Approval, ApprovalResponse) {
        // Not «several targets»: there is one, but too little to show on a card.
        guard Policy.hasDetails(proposal, risk: risk) else { throw FreeglideError.cardUnavailable }
        try await session.emit(.phase(.awaitingApproval))
        let card = Approval(runID: progress.id, proposal: proposal, risk: risk, expiresAt: now() + .seconds(15))
        let (answers, reply) = AsyncStream<ApprovalResponse>.makeStream(bufferingPolicy: .bufferingOldest(1))
        pending = (card, reply)
        defer { closeCard() }
        // A view may answer reentrantly while presenting. It never needs to hold
        // the presentation callback open for the duration of the decision.
        try await session.emit(.approval(card), until: card.expiresAt)
        let response = try await session.call(until: card.expiresAt) {
            var iterator = answers.makeAsyncIterator()
            return await iterator.next()
        }
        guard let response else { throw FreeglideError.approvalDenied }
        try await session.record(progress.entry(.approval, reason: response.accepted ? nil : .approvalDenied,
                                               approved: response.accepted))
        guard response.accepted else { throw FreeglideError.approvalDenied }
        return (card, response)
    }

    private func execute(_ proposal: PreparedAction, _ session: Session, _ progress: inout Progress,
                         resolving original: Choice?, continuesUnconfirmed: Bool = false) async throws -> WindowBinding? {
        // The added ordinal was independently checked against all original candidates.
        // Judge the original words and selector against the newly bound concrete item.
        let words = original?.command ?? session.command.text
        let judged = original.map { PreparedAction(step: $0.step, snapshot: proposal.snapshot,
                                                    target: proposal.target, consequence: proposal.consequence) } ?? proposal
        let floor: RiskLevel = proposal.consequence == nil ? .green : .red
        let risk = try await session.call { [language] in
            max(floor, language.risk(for: judged, command: words))
        }
        progress.risk = risk
        guard risk != .black else { throw FreeglideError.restricted }
        // After an unconfirmed step only green steps may follow. Nothing is shown or asked first.
        if progress.unconfirmed && risk != .green { throw FreeglideError.verificationFailed }
        try await session.emit(.phase(.previewing))
        try await session.emit(.preview(proposal, risk))
        try await session.record(progress.entry(.preview))
        var consent: (Approval, ApprovalResponse)?
        if risk != .green {
            consent = try await askApproval(proposal, risk: risk, session: session, progress: progress)
        }
        try await session.call { [desktop, language] in
            try await desktop.validate(proposal, at: nil)
            try session.check()
            guard max(floor, language.risk(for: judged, command: words)) == risk,
                  risk != .red || Policy.hasDetails(proposal, risk: risk) else {
                throw FreeglideError.staleTarget
            }
        }
        try await session.record(progress.entry(.preflight))
        try await session.emit(.phase(.executing))
        if let consent, now() >= consent.0.expiresAt { throw FreeglideError.timeout }
        let permit = try ExecutionPermit(runID: progress.id, proposal: proposal, risk: risk, stop: session.stop,
                                         approval: consent?.0, response: consent?.1)
        progress.permit = permit
        let delivery = try await session.call(until: now() + .seconds(6)) { [input] in
            await input.execute(permit)
        }
        if case .notSent(let error) = delivery, permit.dispatchNS == nil { throw error }

        let sent = delivery == .sent && permit.dispatchNS != nil
        progress.effect = sent ? .sent : .unknown
        // A diagnostics failure after dispatch must not suppress readback.
        var logFailed = false
        if let time = permit.dispatchNS {
            let entry = progress.entry(.dispatch, at: time, status: progress.effect)
            progress.dispatchAttempted = true
            do { try await session.record(entry) }
            catch { logFailed = true }
        }
        if sent { try await session.emit(.delivered) }
        try await session.emit(.phase(.verifying))
        let launching: Bool
        if case .openApp = proposal.step.action { launching = true } else { launching = false }
        let deadline = now() + (launching ? .seconds(5) : .milliseconds(1500))
        let verification = try await session.call(until: deadline) { [desktop] in await desktop.verify(proposal) }
        var next: WindowBinding?
        if case .frontmost(let bundle) = proposal.step.expected, verification == .confirmed {
            let front = try await session.call(until: deadline) { [desktop] in try await desktop.frontmost() }
            let before = proposal.snapshot.binding
            // The app was already in front and was not started again. Then the same process
            // is the answer. Otherwise a new process and window must have come forward.
            let alreadyFront = before.bundleID == bundle && front.pid == before.pid
            guard front.bundleID == bundle, Policy.valid(front),
                  alreadyFront || (front.pid != before.pid && front.windowID != before.windowID)
            else { throw FreeglideError.staleTarget }
            next = front
        }
        let observed: Verification = sent && verification != .failed(.cancelled) ? verification : .unknown
        let reason: FreeglideError?
        switch observed {
        case .confirmed: progress.effect = .confirmed; reason = nil
        case .failed(let error): progress.effect = .failed; reason = error
        case .unknown: progress.effect = .unknown; reason = .verificationFailed
        }
        try await session.record(progress.entry(.effect, reason: reason, status: progress.effect))
        try await session.emit(.verified(observed))
        if observed == .unknown, sent, risk == .green, continuesUnconfirmed {
            progress.unconfirmed = true
            guard !logFailed else { throw FreeglideError.storageFailed }
            return next
        }
        if let reason { throw reason }
        guard !logFailed else { throw FreeglideError.storageFailed }
        return next
    }
}
