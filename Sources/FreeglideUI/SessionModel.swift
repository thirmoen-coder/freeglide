import Combine
import Dispatch
import Foundation
import FreeglideCore

/// Presentation delays. Nothing on the path to an action or a stop waits for these.
package struct SessionTiming: Sendable {
    /// Below this, a press is a tap. Too short to hold a command.
    package var tap: Duration = .milliseconds(220)
    /// A click that began before the card was readable is not an answer to it.
    package var arming: Duration = .milliseconds(400)
    /// The card takes the keyboard only after this, so typing meant for the other app never lands in it.
    package var keyboard: Duration = .milliseconds(800)
    /// Space must be held this long on a physical keyboard. A tap or a bounce is not a yes.
    package var hold: Duration = .seconds(1)
    /// How long a new session waits for the previous one to let go of the microphone and agent.
    package var handoff: Duration = .seconds(1)
    package var done: Duration = .seconds(2)
    package var stopped: Duration = .milliseconds(1_500)
    package var note: Duration = .seconds(8)
    package init() {}
}

/// Text in the command field. Kept apart so typing never redraws the rest of the app.
@MainActor
package final class CommandDraft: ObservableObject {
    @Published package var text = ""
    package init() {}
}

/// One session at a time, from key press to observed result. Presentation only.
/// Routing, risk and execution belong to the agent.
@MainActor
public final class SessionModel: ObservableObject {
    private enum Stage { case composing, listening, transcribing, running, finished }

    /// Mutable state for one session. A late callback can only reach the session it was created for.
    @MainActor private final class Session {
        let id = UUID()
        let stop = StopSignal()
        let source: CommandSource
        var pressedAtNS: UInt64?
        var stage: Stage
        var binding: WindowBinding?
        var microphoneOpen = false
        var halted = false
        var work: Task<Void, Never>?
        var teardown: Task<Void, Never>?
        var card: (id: UUID, shownAt: ContinuousClock.Instant)?
        /// When the card took the keyboard. A hold must start after this.
        var keyboardAt: ContinuousClock.Instant?
        var expiry: Task<Void, Never>?
        var keyboardTask: Task<Void, Never>?
        var marked: PreparedAction?
        var confirmed = 0
        var lastEffect: String?
        var route: Route?
        /// The agent has looked at the window, so a recipe's steps were read before any later failure.
        var observed = false
        /// The input for the marked step reached the app.
        var delivered = false
        /// Steps that reached the app without a change to confirm them, as shown to the user.
        var unconfirmed: [String] = []
        var skillAnswer = false
        /// A more precise explanation than the agent's error code.
        var explanation: ResultNote?

        init(_ source: CommandSource, _ stage: Stage) {
            self.source = source
            self.stage = stage
        }
    }

    @Published public private(set) var overlay = OverlayState() {
        didSet {
            guard overlay != oldValue else { return }
            if case .approval = overlay.phase { services.approvalWait.set(true) } else { services.approvalWait.set(false) }
            surface.render(overlay)
        }
    }
    /// Fallback for old activity rows without wall time.
    @Published package private(set) var startTimes: [UUID: Date] = [:]
    /// Increases when a run has ended, so an open activity list can reload.
    @Published package private(set) var completedRuns = 0

    /// Deleting the log also deletes the times that were only kept here.
    package func forgetTimes() { startTimes = [:] }

    package let draft = CommandDraft()
    package let gate = InterruptGate()

    private let services: AppServices
    private let surface: any OverlaySurface
    private let marker: any MarkerSurface
    private let announcer: any Announcer
    private let names: AppNames
    private let timing: SessionTiming
    private let ownPID: Int32
    private var session: Session?
    /// Sessions that may still hold the microphone or the agent.
    private var busy: [Session] = []
    private var hiding: Task<Void, Never>?
    private var logTail: Task<Void, Never>?
    /// An earlier run may have had an effect nobody has seen confirmed. Say so until the next result is closed.
    private var unresolved = false

    /// True while a command listens, runs or still holds the microphone or the agent.
    package var isWorking: Bool { !busy.isEmpty }

    package enum SpeechEntry: Sendable { case ready, off, problem(ResultNote) }
    /// Set by the app controller from the person's choices and passive status checks.
    package var speechEntry: @MainActor () -> SpeechEntry = { .ready }
    /// Non-nil while the planning model is missing. Simple commands still work.
    package var planningNote: @MainActor () -> String? = { nil }
    package var openSetup: @MainActor (ResultNote.Remedy) -> Void = { _ in }
    package var openHelp: @MainActor () -> Void = {}

    package init(services: AppServices, surface: any OverlaySurface, marker: any MarkerSurface,
                 announcer: any Announcer, names: AppNames = .system, timing: SessionTiming = .init(),
                 ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.services = services
        self.surface = surface
        self.marker = marker
        self.announcer = announcer
        self.names = names
        self.timing = timing
        self.ownPID = ownPID
    }

    // MARK: Keyboard boundary

    /// Run synchronously on the keyboard thread. The visible cleanup follows on the main actor.
    package var interruptHandler: @Sendable () -> Void {
        let gate = gate
        return { [weak self] in
            gate.interrupt()
            Task { @MainActor [weak self] in self?.followInterrupt() }
        }
    }

    package func handle(_ event: HotkeyEvent) {
        switch event.kind {
        case .down:
            talkPressed()
            if session?.stage == .listening { session?.pressedAtNS = event.uptimeNS }
        case .up: talkReleased(at: event.uptimeNS)
        case .escape: escape()
        case .takeover:
            // A queued press and another key can both precede main-actor delivery.
            if let session, session.stage == .listening, let down = session.pressedAtNS,
               event.uptimeNS >= down { session.stop.stop() }
            followInterrupt()
        }
    }

    /// The signal decides. Input from before this session, like the Return that submitted it, changes nothing.
    private func followInterrupt() {
        guard let session, session.stop.isStopped else { return }
        // The talk key is also an ordinary modifier. Typing a character with it should leave no trace.
        let wasTyping = session.stage == .listening && overlay.command.isEmpty
        halt(session, showing: wasTyping ? nil : ResultNote(.cancelled))
    }

    /// Esc always closes whatever is visible and stops whatever is running.
    package func escape() {
        guard let session, session.stage != .finished, !session.halted else { return dismiss() }
        halt(session)
    }

    /// The visible button, a spoken stop and quitting all end here.
    package func stop() {
        if let session { halt(session) }
    }

    // MARK: Starting

    private func open(_ source: CommandSource, _ stage: Stage) -> Session {
        if let session { halt(session) }
        hiding?.cancel()
        marker.hide()
        let next = Session(source, stage)
        session = next
        return next
    }

    private func isLive(_ session: Session) -> Bool {
        self.session === session && !session.halted && !session.stop.isStopped && session.stage != .finished
    }

    package func talkPressed() {
        if let session, session.stage == .listening, isLive(session) { return }
        switch speechEntry() {
        case .ready: break
        case .off: return
        case .problem(let note): return explainMissingSpeech(note)
        }
        let session = open(.speech, .listening)
        gate.arm(session.stop)
        present(OverlayState(.listening))
        begin(session) { await $0.listen(session) }
    }

    /// Wait until this is clearly a held key. Typing a character with Option must not raise a message.
    private func explainMissingSpeech(_ note: ResultNote) {
        let session = open(.speech, .listening)
        gate.arm(session.stop)
        present(OverlayState())
        session.work = Task {
            try? await Task.sleep(for: timing.tap)
            guard isLive(session) else { return }
            conclude(session, note)
        }
    }

    package func talkReleased(at uptime: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        guard let session, session.stage == .listening, isLive(session) else { return }
        let down = session.pressedAtNS ?? uptime
        guard uptime >= down else { return halt(session, showing: nil) }
        if overlay.command.isEmpty, Duration.nanoseconds(uptime - down) < timing.tap {
            let wasListening = overlay.phase == .listening
            return halt(session, showing: wasListening
                ? ResultNote(.question, AppStrings.shortTap, remedy: .rewrite) : nil)
        }
        record(.release, at: uptime, for: session)
        session.stage = .transcribing
        overlay.phase = .transcribing
        // Before the microphone has opened, listen() finishes it as soon as it does.
        if session.microphoneOpen { finishSpeech() }
    }

    /// Decoding the rest may take a while. Keep reading the stream meanwhile.
    private func finishSpeech() { Task { [speech = services.speech] in await speech.finish() } }

    /// Show the field at once, but leave the keyboard with the target app until its window is captured.
    package func compose(prefill: String = "") {
        if let session, session.stage == .composing, !session.halted, prefill.isEmpty { return dismiss() }
        let session = open(.keyboard, .composing)
        if !prefill.isEmpty { draft.text = prefill }
        present(OverlayState(.composing(ready: false), hint: AppStrings.composerWaiting))
        session.work = Task {
            do {
                let binding = try await capture()
                guard isLive(session) else { return }
                session.binding = binding
                present(OverlayState(.composing(ready: true), hint: planningNote() ?? AppStrings.composerHint))
            } catch {
                conclude(session, note(error))
            }
        }
    }

    package func submit(_ text: String) {
        let uptime = DispatchTime.now().uptimeNanoseconds
        guard let session, session.stage == .composing, session.binding != nil, isLive(session) else { return }
        guard text.contains(where: { !$0.isWhitespace }) else {
            overlay.hint = AppStrings.emptyCommand
            return
        }
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if lacksTarget(session, command) { return conclude(session, note(OwnWindow())) }
        session.stage = .running
        draft.text = ""
        gate.arm(session.stop)
        // Rendering this state returns the keyboard to the target window before the agent starts.
        present(OverlayState(.working(.routing), command: SafeText.label(command)))
        record(.release, at: uptime, for: session)
        record(.transcript, at: uptime, for: session)
        begin(session) { await $0.run(session, text: command) }
    }

    private func begin(_ session: Session, _ body: @escaping @MainActor (SessionModel) async -> Void) {
        busy.append(session)
        session.work = Task {
            await body(self)
            await session.teardown?.value
            busy.removeAll { $0 === session }
        }
    }

    /// Two sessions must never share the microphone or the agent.
    private func previousHasEnded(for session: Session) async -> Bool {
        let limit = ContinuousClock.now + timing.handoff
        while busy.contains(where: { $0 !== session }) {
            guard isLive(session) else { return false }
            guard .now < limit else {
                conclude(session, ResultNote(.busy))
                return false
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        return isLive(session)
    }

    private func capture() async throws -> WindowBinding {
        try await services.desktop.frontmost()
    }

    /// With our own window in front, only commands that need no window can run.
    private func lacksTarget(_ session: Session, _ text: String) -> Bool {
        session.binding?.pid == ownPID && !AppStrings.isHelpRequest(text) && !services.worksAnywhere(text)
    }

    private struct OwnWindow: Error {}

    private func note(_ error: any Error) -> ResultNote {
        if error is OwnWindow { return ResultNote(.question, AppStrings.ownWindow, AppStrings.ownWindowDetail) }
        return explain(error as? FreeglideError ?? .unavailable)
    }

    /// The same codes mean something more specific while the microphone is open.
    private func speechNote(_ error: any Error) -> ResultNote {
        switch error as? FreeglideError {
        case .limitExceeded?: ResultNote(.question, AppStrings.speechTooLong, AppStrings.speechTooLongDetail, remedy: .rewrite)
        case .unsupported?: ResultNote(.failed, AppStrings.noMicrophone, AppStrings.noMicrophoneDetail, remedy: .rewrite)
        default: note(error)
        }
    }

    private func explain(_ error: FreeglideError) -> ResultNote {
        var note = ResultNote(error)
        if error == .noModel, let reason = planningNote() { note.detail = reason }
        return note
    }

    // MARK: Listening

    private func listen(_ session: Session) async {
        // Capture the window at key down, in parallel with opening the microphone.
        let window = Task { try await capture() }
        guard await previousHasEnded(for: session) else { return }
        // Opening an input without permission would raise the system dialog as a side effect.
        guard await services.permissions.status(.microphone) == .granted else {
            return conclude(session, ResultNote(.failed, AppStrings.microphoneMissing,
                                                AppStrings.microphoneMissingDetail, remedy: .permissions))
        }
        guard isLive(session) else { return }
        let words: String
        do {
            let stream = try await services.speech.start()
            guard isLive(session) else { return await services.speech.cancel() }
            session.microphoneOpen = true
            if session.stage == .transcribing { finishSpeech() }
            guard let final = try await transcript(of: stream, in: session) else { return }
            words = final
        } catch {
            return conclude(session, speechNote(error))
        }
        guard words.contains(where: { !$0.isWhitespace }) else {
            return conclude(session, ResultNote(.noSpeech))
        }
        do { session.binding = try await window.value }
        catch { return conclude(session, note(error)) }
        guard isLive(session) else { return }
        if lacksTarget(session, words) { return conclude(session, note(OwnWindow())) }
        session.stage = .running
        present(OverlayState(.working(.routing), command: SafeText.label(words)))
        await run(session, text: words)
    }

    /// Return the one final text, or nil when the session has already been closed.
    private func transcript(of stream: AsyncThrowingStream<TranscriptUpdate, Error>,
                            in session: Session) async throws -> String? {
        for try await update in stream {
            guard isLive(session) else { return nil }
            switch update {
            case .partial(let text):
                overlay.command = SafeText.label(text)
            case .final(let text):
                record(.transcript, for: session)
                return text
            case .stopped:
                halt(session)
                return nil
            }
        }
        return isLive(session) ? "" : nil
    }

    // MARK: Running

    private func run(_ session: Session, text: String) async {
        // «Hjelp» is a question about this app, not a command for the window in front.
        if AppStrings.isHelpRequest(text) {
            openHelp()
            return conclude(session, ResultNote(.done, AppStrings.helpOpened))
        }
        guard await previousHasEnded(for: session), let binding = session.binding else { return }
        startTimes[session.id] = .now
        let command = Command(id: session.id, text: text, source: session.source, binding: binding)
        let outcome = await services.agent.run(command, stop: session.stop) { [weak self] id, event in
            await self?.receive(id, event)
        }
        finish(session, outcome)
        completedRuns += 1
    }

    /// The agent waits for this call. Return as soon as the event is visible, never for an answer.
    private func receive(_ id: UUID, _ event: AgentEvent) async {
        guard let session, session.id == id, session.stage == .running, isLive(session) else { return }
        switch event {
        case .phase(let phase):
            if phase == .observing { session.observed = true }
            if session.card == nil { overlay.phase = .working(phase) }
        case .route(let route): session.route = route
        case .delivered: session.delivered = true
        case .preview(let proposal, let risk): await preview(proposal, risk, in: session)
        case .approval(let approval): await present(approval, in: session)
        case .verified(let result): verified(result, in: session)
        case .skillProblem(let problem): session.explanation = ResultNote(.failed, problem)
        case .answer(let text):
            guard session.confirmed > 0 else { return }
            session.lastEffect = text
            session.skillAnswer = true
        }
    }

    private func preview(_ proposal: PreparedAction, _ risk: RiskLevel, in session: Session) async {
        guard risk != .black else {
            session.explanation = ResultNote(.restricted)
            return
        }
        if risk == .red, proposal.skill?.isValid(for: risk) != true, proposal.consequence?.matches(proposal) != true {
            session.explanation = ResultNote(.blocked, AppStrings.missingBasis, AppStrings.missingBasisDetail)
        }
        let target = SafeText.label(proposal.target?.label ?? "")
        let title = proposal.skill.map { $0.title + " · " + $0.target }
            ?? AppStrings.step(proposal.step.action, target: target, app: names.name(for: proposal))
        session.marked = proposal
        session.delivered = false
        var next = overlay
        next.steps.append(StepRow(id: next.steps.count + 1, title: title, status: .active))
        // Move the panel first, so it cannot cover what the marker points at.
        next.avoiding = proposal.target?.frame
        overlay = next
        announcer.say(title, urgent: false)
        guard let frame = proposal.target?.frame else { return marker.hide() }
        let shown = await marker.show(frame)
        guard isLive(session) else { return marker.hide() }
        if !shown, Self.needsMarker(proposal.step.action) {
            // Seeing the target first is a promise. Without it, nothing happens.
            session.explanation = ResultNote(.failed, AppStrings.targetHidden, AppStrings.targetHiddenDetail)
            session.stop.stop()
            await services.agent.cancel(runID: session.id)
        }
    }

    /// Closed menus and keyboard scopes may have no frame of their own. The panel names those instead.
    private static func needsMarker(_ action: Action) -> Bool {
        switch action {
        case .press, .focus, .write: true
        case .scroll, .shortcut, .openApp, .menu: false
        }
    }

    private func verified(_ result: Verification, in session: Session) {
        marker.hide()
        var next = overlay
        defer { overlay = next }
        next.avoiding = nil
        guard let last = next.steps.indices.last, next.steps[last].status == .active,
              let proposal = session.marked else { return }
        session.marked = nil
        let delivered = session.delivered
        session.delivered = false
        switch result {
        case .confirmed:
            next.steps[last].status = .confirmed
            session.confirmed += 1
            session.lastEffect = AppStrings.confirmed(proposal.step.expected,
                                                      target: SafeText.label(proposal.target?.label ?? ""),
                                                      app: names.name(for: proposal))
        case .failed: next.steps[last].status = .failed
        case .unknown:
            next.steps[last].status = .uncertain
            if delivered {
                session.unconfirmed.append(AppStrings.unconfirmed(proposal.step.action,
                                                                  target: SafeText.label(proposal.target?.label ?? "")))
            }
        }
    }

    /// Never claim more than what was observed. A delivered step is named, and a recipe says how far it got.
    private func uncertainNote(_ session: Session) -> ResultNote {
        if session.route == .recipe {
            return ResultNote(.uncertain, session.unconfirmed.first ?? AppStrings.recipeUncertain,
                              AppStrings.recipeUncertainDetail(confirmed: session.confirmed))
        }
        if let first = session.unconfirmed.first {
            return ResultNote(.uncertain, first, AppStrings.unconfirmedDetail)
        }
        return ResultNote(.uncertain, AppStrings.uncertain, AppStrings.uncertainDetail)
    }

    private func finish(_ session: Session, _ outcome: AgentOutcome) {
        session.expiry?.cancel()
        session.keyboardTask?.cancel()
        session.card = nil
        session.keyboardAt = nil
        guard self.session === session else {
            // A newer session has taken over. Only a possible side effect is worth mentioning there.
            guard outcome == .uncertain else { return }
            if overlay.phase == .hidden, let current = self.session {
                show(ResultNote(.uncertain, AppStrings.uncertain, AppStrings.uncertainDetail), for: current)
            } else {
                unresolved = true
                present(overlay)
            }
            return
        }
        if session.halted {
            switch outcome {
            case .uncertain:
                show(ResultNote(.uncertain, AppStrings.uncertain, AppStrings.uncertainDetail), for: session)
            case .completed:
                show(ResultNote(.stopped, AppStrings.finishedBeforeStop, session.lastEffect), for: session)
            case .ask, .failed, .cancelled: break
            }
            return
        }
        let note: ResultNote
        switch outcome {
        // Never claim more than what was observed here.
        case .completed(let steps) where steps > 0 && session.confirmed >= steps:
            note = ResultNote(.done, session.lastEffect ?? AppStrings.done(steps: steps),
                              steps > 1 ? AppStrings.done(steps: steps) : nil)
        case .completed, .uncertain:
            note = uncertainNote(session)
        case .cancelled:
            note = session.explanation ?? ResultNote(.cancelled)
        case .ask(.ambiguous, let candidates) where !candidates.isEmpty:
            let list = Candidate.shareLabel(candidates) ? AppStrings.choices(candidates) : AppStrings.alternatives(candidates)
            note = ResultNote(.question, AppStrings.whichTarget, list, remedy: .rewrite)
        // The recipes are read between the route and the first look at the window. Their file is not the
        // activity log, so deleting the log would not help there.
        case .failed(.storageFailed) where session.route == .recipe && !session.observed:
            note = session.explanation ?? ResultNote(.failed, AppStrings.recipesStorageFailed)
        case .ask(let error, _), .failed(let error):
            note = session.explanation ?? explain(error)
        }
        conclude(session, note)
    }

    // MARK: Approval

    private func present(_ approval: Approval, in session: Session) async {
        guard approval.runID == session.id, session.card == nil else { return refuse(approval, in: session) }
        if session.marked != approval.proposal { await preview(approval.proposal, approval.risk, in: session) }
        guard isLive(session), approval.expiresAt > .now else { return refuse(approval, in: session) }
        guard let content = ApprovalContent(approval, app: names.name(for: approval.proposal)) else {
            session.explanation = ResultNote(.blocked, AppStrings.missingBasis, AppStrings.missingBasisDetail)
            return refuse(approval, in: session)
        }
        session.card = (approval.id, .now)
        session.keyboardAt = nil
        overlay.phase = .approval(ApprovalCard(approval, content: content, hold: timing.hold))
        announcer.say(AppStrings.approvalAnnouncement(content.title, risk: content.risk), urgent: true)
        session.expiry = Task { [weak self] in
            try? await Task.sleep(until: approval.expiresAt, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.answer(approval.id, accepted: false, because: AppStrings.expired)
        }
        session.keyboardTask = Task { [weak self, delay = timing.keyboard] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.offerKeyboard(approval.id, in: session)
        }
    }

    /// Hand the card the keyboard for people who cannot click. Return still does nothing. Only a held Space can answer.
    private func offerKeyboard(_ id: UUID, in session: Session) {
        guard isLive(session), session.card?.id == id, case .approval(var card) = overlay.phase, card.id == id,
              !card.keyboard else { return }
        session.keyboardAt = .now
        card.keyboard = true
        overlay.phase = .approval(card)
        announcer.say(AppStrings.holdToApprove, urgent: false)
    }

    private func refuse(_ approval: Approval, in session: Session) {
        let answer = ApprovalResponse(id: approval.id, runID: approval.runID, accepted: false)
        Task { [agent = services.agent] in await agent.respond(answer) }
    }

    package func approve(_ card: UUID, answer: HumanAnswer) {
        switch answer {
        case .click(let click): approve(card, with: click)
        case .hold(let hold): approve(card, with: hold)
        }
    }

    /// One way to say yes. It takes a click that no program could have sent.
    package func approve(_ card: UUID, with click: PhysicalClick) {
        guard let open = session?.card, open.id == card, .now - open.shownAt >= timing.arming else { return }
        answer(card, accepted: true, because: nil)
    }

    /// The other way. Space held on a physical keyboard, started after the card took the keyboard.
    package func approve(_ card: UUID, with hold: PhysicalHold) {
        guard let session, let open = session.card, open.id == card, let since = session.keyboardAt,
              hold.started >= since, hold.held >= timing.hold, .now - open.shownAt >= timing.arming else { return }
        answer(card, accepted: true, because: nil)
    }

    package func decline(_ card: UUID) { answer(card, accepted: false, because: AppStrings.declined) }

    private func answer(_ id: UUID, accepted: Bool, because title: String?) {
        guard let session, isLive(session), session.card?.id == id,
              case .approval(let card) = overlay.phase, card.id == id else { return }
        // Take the card away before anything can suspend. A second click finds nothing to answer.
        session.card = nil
        session.keyboardAt = nil
        session.expiry?.cancel()
        session.keyboardTask?.cancel()
        let inTime = card.expiresAt > .now
        if !accepted || !inTime {
            marker.hide()
            session.explanation = ResultNote(.stopped, inTime ? title ?? AppStrings.declined : AppStrings.expired,
                                             AppStrings.declinedDetail)
        }
        overlay.phase = .working(accepted && inTime ? .observing : .stopped)
        let answer = ApprovalResponse(id: id, runID: card.runID, accepted: accepted && inTime)
        Task { [agent = services.agent] in await agent.respond(answer) }
    }

    // MARK: Ending

    /// Signal first, then clean up. Nothing here waits for an animation, the agent or the microphone.
    private func halt(_ session: Session, showing note: ResultNote? = ResultNote(.cancelled)) {
        guard !session.halted, session.stage != .finished else { return }
        session.stop.stop()
        session.halted = true
        gate.disarm(session.stop)
        marker.hide()
        session.expiry?.cancel()
        session.keyboardTask?.cancel()
        let card = session.card
        session.card = nil
        session.keyboardAt = nil
        let stage = session.stage
        let id = session.id
        switch stage {
        case .composing:
            session.work?.cancel()
            overlay = OverlayState()
        case .listening, .transcribing:
            session.teardown = Task { [speech = services.speech] in await speech.cancel() }
            session.work?.cancel()
            show(note, for: session)
        case .running:
            session.teardown = Task { [agent = services.agent] in
                if let card { await agent.respond(ApprovalResponse(id: card.id, runID: id, accepted: false)) }
                await agent.cancel(runID: id)
            }
            show(note, for: session)
        case .finished: break
        }
    }

    private func conclude(_ session: Session, _ note: ResultNote) {
        guard self.session === session, !session.halted else { return }
        session.stage = .finished
        gate.disarm(session.stop)
        show(note, for: session)
    }

    /// The warning about an earlier run follows the panel until it has been on screen with a result.
    private func present(_ state: OverlayState) {
        var next = state
        if unresolved, next.phase != .hidden { next.hint = AppStrings.earlierUncertain }
        overlay = next
    }

    private func show(_ note: ResultNote?, for session: Session) {
        marker.hide()
        guard let note else {
            overlay = OverlayState()
            return
        }
        var next = overlay
        next.phase = .result(note)
        next.avoiding = nil
        next.hint = nil
        present(next)
        unresolved = false
        announcer.say([note.title, note.detail].compactMap(\.self).joined(separator: ". "), urgent: note.kind != .done)
        switch note.kind {
        case .done: hide(session, after: session.skillAnswer ? timing.note : timing.done)
        case .stopped: hide(session, after: timing.stopped)
        case .question, .failed, .blocked: hide(session, after: timing.note)
        // Something may have happened. That stays until the person has closed it.
        case .uncertain: hiding?.cancel()
        }
    }

    private func hide(_ session: Session, after delay: Duration) {
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.session === session else { return }
            overlay = OverlayState()
        }
    }

    /// Close the field or a finished message. Keeps unsent text for the next time.
    package func dismiss() {
        if let session, session.stage != .finished, !session.halted { return halt(session) }
        hiding?.cancel()
        overlay = OverlayState()
    }

    package func follow(_ remedy: ResultNote.Remedy) {
        let previous = overlay.command
        dismiss()
        if remedy == .rewrite { compose(prefill: previous) } else { openSetup(remedy) }
    }

    // MARK: Measurements

    /// Times only. Serialized so a slow disk never delays the run or reorders entries.
    private func record(_ milestone: Milestone, at uptime: UInt64 = DispatchTime.now().uptimeNanoseconds,
                        for session: Session) {
        let entry = LogEntry(runID: session.id, step: 0, milestone: milestone, uptimeNS: uptime)
        logTail = Task { [previous = logTail, log = services.log] in
            await previous?.value
            try? await log.append(entry)
        }
    }
}
