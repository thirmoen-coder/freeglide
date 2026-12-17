import CoreGraphics
import Foundation
import FreeglideCore
import FreeglideSpeech
import FreeglideUI

/// An agent that does nothing on its own. The check sends the events and decides the outcome.
actor ScriptedAgent: AgentService {
    private(set) var commands: [Command] = []
    private(set) var responses: [ApprovalResponse] = []
    private(set) var cancelled: [UUID] = []
    private(set) var signal: StopSignal?
    private(set) var overlapped = false
    private var sink: EventSink?
    private var ending: CheckedContinuation<AgentOutcome, Never>?

    func run(_ command: Command, stop: StopSignal, events: @escaping EventSink) async -> AgentOutcome {
        commands.append(command)
        signal = stop
        sink = events
        overlapped = overlapped || ending != nil
        return await withCheckedContinuation { ending = $0 }
    }

    func respond(_ response: ApprovalResponse) { responses.append(response) }
    func cancel(runID: UUID) { cancelled.append(runID) }

    /// Returns when the interface has taken the event in, as in a real run.
    func send(_ event: AgentEvent, as id: UUID? = nil) async {
        guard let sink, let last = commands.last else { return }
        await sink(id ?? last.id, event)
    }

    func end(_ outcome: AgentOutcome) {
        ending?.resume(returning: outcome)
        ending = nil
    }
}

/// A microphone and model without sound. Unlike FakeSpeech it does not hide a duplicate final.
actor ScriptedSpeech: SpeechService {
    private(set) var starts = 0
    private(set) var finishes = 0
    private(set) var cancels = 0
    private(set) var downloads = 0
    private(set) var prepared = 0
    private(set) var overlapped = false
    private(set) var current: SpeechStatus
    private var audio: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation?
    private var progress: (@Sendable (SpeechStatus) -> Void)?
    private var downloading: CheckedContinuation<Void, any Error>?

    init(_ status: SpeechStatus = .ready) { current = status }

    func status() -> SpeechStatus { current }
    func set(_ status: SpeechStatus) { current = status }
    func prepare() { prepared += 1 }

    func start() throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        starts += 1
        overlapped = overlapped || audio != nil
        let pair = AsyncThrowingStream<TranscriptUpdate, Error>.makeStream()
        audio = pair.continuation
        return pair.stream
    }

    func yield(_ updates: TranscriptUpdate...) { for update in updates { audio?.yield(update) } }
    func fail(_ error: FreeglideError) { audio?.finish(throwing: error) }

    func finish() { finishes += 1 }
    func cancel() {
        cancels += 1
        audio?.yield(.stopped)
        audio?.finish()
        audio = nil
    }

    func download(progress: @escaping @Sendable (SpeechStatus) -> Void) async throws {
        downloads += 1
        self.progress = progress
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { downloading = $0 }
        } onCancel: {
            Task { await self.endDownload(.cancelled) }
        }
    }

    func report(_ status: SpeechStatus) { progress?(status) }

    func endDownload(_ error: FreeglideError?) {
        if let error { downloading?.resume(throwing: error) } else { downloading?.resume() }
        downloading = nil
    }
}

/// The front window can change between key down and the final word.
actor MovingDesktop: AccessibilityService {
    private let base: FakeAccessibility
    private var front: Result<WindowBinding, FreeglideError>
    private(set) var reads = 0

    init(_ screen: ScreenSnapshot) {
        base = FakeAccessibility(screen: screen)
        front = .success(screen.binding)
    }

    func bring(_ value: Result<WindowBinding, FreeglideError>) { front = value }

    func frontmost() throws -> WindowBinding {
        reads += 1
        return try front.get()
    }

    func snapshot(for binding: WindowBinding) async throws -> ScreenSnapshot { try await base.snapshot(for: binding) }
    nonisolated func match(_ query: ElementQuery, in snapshot: ScreenSnapshot) -> Match { base.match(query, in: snapshot) }
    func prepare(_ step: PlanStep, in snapshot: ScreenSnapshot) async throws -> PreparedAction {
        try await base.prepare(step, in: snapshot)
    }
    func validate(_ proposal: PreparedAction, at point: CGPoint?) async throws { try await base.validate(proposal, at: point) }
    func performNative(_ permit: ExecutionPermit) async -> PressResult { await base.performNative(permit) }
    func verifyInsertion(_ proposal: PreparedAction, prefix: String) async -> Verification {
        await base.verifyInsertion(proposal, prefix: prefix)
    }
    func verify(_ proposal: PreparedAction) async -> Verification { await base.verify(proposal) }
}

/// Counts what would have been a system dialog.
actor CountingPermissions: PermissionService {
    private var states: [Permission: PermissionState]
    private(set) var requested: [Permission] = []

    init(_ states: [Permission: PermissionState] = [:]) { self.states = states }
    func set(_ permission: Permission, _ state: PermissionState) { states[permission] = state }
    func status(_ permission: Permission) -> PermissionState { states[permission] ?? .undecided }
    func request(_ permission: Permission) -> PermissionState {
        requested.append(permission)
        return states[permission] ?? .undecided
    }

    static let all: [Permission: PermissionState] = [.accessibility: .granted, .microphone: .granted,
                                                     .inputMonitoring: .granted]
}

actor StatusPlanner: Planner {
    private var value: ModelStatus
    private(set) var warmed = 0
    init(_ value: ModelStatus) { self.value = value }
    func set(_ value: ModelStatus) { self.value = value }
    func status() -> ModelStatus { value }
    func prewarm() { warmed += 1 }
    func next(_ request: PlanRequest, stop: StopSignal) -> PlanDecision { .ask(.noModel) }
}

/// Storage that fails the way a full or damaged disk does.
struct BrokenStore: RecipeStore, ActivityLog {
    func list() throws -> [Recipe] { throw FreeglideError.storageFailed }
    func save(_ recipe: Recipe) throws { throw FreeglideError.storageFailed }
    func remove(id: UUID) throws { throw FreeglideError.storageFailed }
    func append(_ entry: LogEntry) throws { throw FreeglideError.storageFailed }
    func entries() throws -> [LogEntry] { throw FreeglideError.storageFailed }
    func clear() throws { throw FreeglideError.storageFailed }
}

@MainActor
final class RecordingSurface: OverlaySurface, Announcer {
    private(set) var states: [OverlayState] = []
    private(set) var spoken: [String] = []
    func render(_ state: OverlayState) { states.append(state) }
    func say(_ text: String, urgent: Bool) { spoken.append(text) }
}

@MainActor
final class RecordingMarker: MarkerSurface {
    private(set) var shown: [CGRect] = []
    private(set) var visible: CGRect?
    var presents = true
    var isHeld = false
    private var held: CheckedContinuation<Void, Never>?

    func show(_ target: CGRect) async -> Bool {
        shown.append(target)
        visible = target
        if isHeld { await withCheckedContinuation { held = $0 } }
        return presents && visible == target
    }

    func release() {
        isHeld = false
        held?.resume()
        held = nil
    }

    func hide() { visible = nil }
}

@MainActor
final class RecordingShortcuts: ShortcutRegistry {
    var onWrite: () -> Void = {}
    var onEscape: () -> Void = {}
    var isTaken = false
    private(set) var write = false
    private(set) var escape = false
    func setWrite(_ active: Bool) -> Bool {
        write = active && !isTaken
        return !(active && isTaken)
    }
    func setEscape(_ active: Bool) { escape = active }
}

/// The session model with everything around it replaced. Messages stay up, so a check never races a timer.
@MainActor
final class Bench {
    let sample: Sample
    let agent = ScriptedAgent()
    let speech = ScriptedSpeech()
    let desktop: MovingDesktop
    let permissions: CountingPermissions
    let store = MemoryStore()
    let surface = RecordingSurface()
    let marker = RecordingMarker()
    let model: SessionModel

    static var steady: SessionTiming {
        var timing = SessionTiming()
        timing.tap = .zero
        timing.arming = .zero
        // The card keeps the keyboard out of the way unless a check asks for it.
        timing.keyboard = .seconds(60)
        timing.done = .seconds(60)
        timing.stopped = .seconds(60)
        timing.note = .seconds(60)
        timing.handoff = .seconds(10)
        return timing
    }

    init(_ sample: Sample = Sample(), timing: SessionTiming = Bench.steady, agent other: (any AgentService)? = nil,
         access: [Permission: PermissionState] = CountingPermissions.all, ownPID: Int32 = 1,
         anywhere: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.sample = sample
        desktop = MovingDesktop(sample.screen)
        permissions = CountingPermissions(access)
        var services = AppServices(agent: other ?? agent, desktop: desktop, speech: speech, hotkey: FakeSpeech(),
                                   planner: FakePlanner([]), permissions: permissions, log: store, recipes: store)
        services.worksAnywhere = anywhere
        model = SessionModel(services: services, surface: surface, marker: marker, announcer: surface,
                             names: AppNames(running: { _ in "Testappen" }, installed: { _ in "Kalkulator" }),
                             timing: timing, ownPID: ownPID)
    }

    /// Poll a condition. The limit only matters when something is broken.
    func until(_ what: String, file: StaticString = #fileID, line: UInt = #line,
               _ condition: () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(10)
        while await !condition() {
            try expect(.now < limit, "Ventet forgjeves på at \(what)", file: file, line: line)
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Let everything already queued on the main actor run, before claiming that nothing happened.
    func settle() async throws { for _ in 0..<20 { try await Task.sleep(for: .milliseconds(1)) } }

    var phase: OverlayState.Phase { model.overlay.phase }
    var note: ResultNote? { if case .result(let note) = phase { note } else { nil } }
    var card: ApprovalCard? { if case .approval(let card) = phase { card } else { nil } }
    func runs() async -> Int { await agent.commands.count }

    func write(_ text: String) async throws {
        model.compose()
        try await until("the field is ready") { phase == .composing(ready: true) }
        model.submit(text)
    }

    /// Submit a command and wait until the agent has it.
    @discardableResult
    func start(_ text: String = "trykk Søk") async throws -> Command {
        let before = await runs()
        try await write(text)
        try await until("the agent has received the command") { await runs() == before + 1 }
        guard let command = await agent.commands.last else { throw FreeglideError.unavailable }
        return command
    }

    func speak() async throws {
        model.talkPressed()
        let before = await speech.starts
        try await until("the microphone is open") { await speech.starts > max(0, before - 1) }
    }

    func approval(_ proposal: PreparedAction? = nil, run: UUID, risk: RiskLevel = .yellow,
                  expiresIn: Duration = .seconds(30)) -> Approval {
        Approval(runID: run, proposal: proposal ?? sample.proposal, risk: risk, expiresAt: .now + expiresIn)
    }

    static var click: PhysicalClick? { PhysicalClick(sourcePIDs: [0, 0], markers: [0, 0]) }

    func approve(_ id: UUID) throws {
        guard let click = Self.click else { throw FreeglideError.unavailable }
        model.approve(id, with: click)
    }

    /// A hold of Space that a person made on a physical keyboard, as the card would measure it.
    static func hold(startedAt start: ContinuousClock.Instant, for duration: Duration) -> PhysicalHold? {
        var tracker = KeyHold()
        tracker.press(key: PhysicalHold.key, sourcePID: 0, marker: 0, repeated: false, modified: false, at: start)
        return tracker.proof(now: start + duration, stillDown: true)
    }
}
