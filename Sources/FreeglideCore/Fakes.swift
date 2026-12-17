import CoreGraphics
import Foundation

/// A deterministic desktop for tests. Set failures explicitly. Never enters an OS API.
public struct FakeAccessibility: AccessibilityService {
    public let screen: ScreenSnapshot
    public let failure: FreeglideError?
    public let pressResult: PressResult
    public let verification: Verification

    public init(screen: ScreenSnapshot, failure: FreeglideError? = nil,
                pressResult: PressResult = .result(.sent), verification: Verification = .confirmed) {
        self.screen = screen
        self.failure = failure
        self.pressResult = pressResult
        self.verification = verification
    }

    public func frontmost() async throws -> WindowBinding {
        if let failure { throw failure }
        return screen.binding
    }

    public func snapshot(for binding: WindowBinding) async throws -> ScreenSnapshot {
        if let failure { throw failure }
        guard binding == screen.binding else { throw FreeglideError.staleTarget }
        return screen
    }

    public func match(_ query: ElementQuery, in snapshot: ScreenSnapshot) -> Match {
        guard !query.label.isEmpty else { return .missing }
        let hits = snapshot.elements.filter {
            !$0.isProtected && $0.label == query.label && (query.role == nil || query.role == $0.role)
        }
        if let n = query.ordinal {
            return n > 0 && n <= hits.count ? .unique(hits[n - 1]) : .missing
        }
        guard let first = hits.first else { return .missing }
        return hits.count == 1 ? .unique(first) : .ambiguous(hits)
    }

    public func prepare(_ step: PlanStep, in snapshot: ScreenSnapshot) async throws -> PreparedAction {
        if let failure { throw failure }
        guard screen == snapshot else { throw FreeglideError.staleTarget }
        let target: ScreenElement?
        switch step.action {
        case .press(let query), .focus(let query), .write(_, .some(let query)):
            switch match(query, in: snapshot) {
            case .unique(let item): target = item
            case .ambiguous: throw FreeglideError.ambiguous
            case .missing: throw FreeglideError.noMatch
            }
        case .menu(let path):
            guard let last = path.last,
                  case .unique(let item) = match(.init(label: last, role: .menuItem), in: screen)
            else { throw FreeglideError.noMatch }
            target = item
        case .write, .shortcut, .scroll:
            target = snapshot.elements.first { $0.id == snapshot.focusedID }
            guard target != nil else { throw FreeglideError.noMatch }
        case .openApp: target = nil
        }
        let proposal = PreparedAction(step: step, snapshot: snapshot, target: target)
        try await validate(proposal, at: nil)
        return proposal
    }

    public func validate(_ proposal: PreparedAction, at point: CGPoint?) async throws {
        if let failure { throw failure }
        guard screen == proposal.snapshot else { throw FreeglideError.staleTarget }
        guard !screen.isRestricted else { throw FreeglideError.restricted }
        if let target = proposal.target {
            guard screen.elements.contains(target) else { throw FreeglideError.staleTarget }
            guard !target.isProtected else { throw FreeglideError.protectedField }
            guard target.isEnabled else { throw FreeglideError.disabled }
        }
        if proposal.target == nil {
            guard case .openApp = proposal.step.action else { throw FreeglideError.noMatch }
        }
        if let point, proposal.target?.frame.contains(point) != true { throw FreeglideError.staleTarget }
    }

    public func performNative(_ permit: ExecutionPermit) async -> PressResult {
        guard !permit.stop.isStopped else { return .result(.notSent(.cancelled)) }
        do {
            try await validate(permit.proposal, at: nil)
            switch pressResult {
            case .result(.sent), .result(.uncertain): try permit.beginDispatch()
            default: break
            }
        } catch { return .result(.notSent(error as? FreeglideError ?? .unavailable)) }
        return pressResult
    }

    public func verifyInsertion(_ proposal: PreparedAction, prefix: String) async -> Verification {
        guard case .write(let text, _) = proposal.step.action,
              !prefix.isEmpty, text.hasPrefix(prefix),
              let target = proposal.target, !target.isProtected, target.id == screen.focusedID,
              target.role == .textField || target.role == .textArea
        else { return .failed(.verificationFailed) }
        return await verify(proposal)
    }

    public func verify(_ proposal: PreparedAction) async -> Verification {
        do { try await validate(proposal, at: nil) }
        catch { return .unknown }
        return verification
    }
}

/// Records only claimed attempts. Outcome can simulate a possibly delivered AX call.
public actor FakeInput: InputService {
    public private(set) var attempts: [PreparedAction] = []
    private let result: ActionResult

    public init(result: ActionResult = .sent) { self.result = result }

    public func execute(_ permit: ExecutionPermit) -> ActionResult {
        do {
            try permit.claim()
            if case .notSent = result { return result }
            try permit.beginDispatch()
        } catch { return .notSent(error as? FreeglideError ?? .unavailable) }
        attempts.append(permit.proposal)
        return result
    }
}

/// In-memory microphone and hotkey streams, driven by the test via yield().
public actor FakeSpeech: SpeechService, HotkeySource {
    private var audio: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation?
    private var keys: AsyncStream<HotkeyEvent>.Continuation?
    private var interrupt: (@Sendable () -> Void)?
    private let failure: FreeglideError?

    public init(failure: FreeglideError? = nil) { self.failure = failure }
    public func status() -> SpeechStatus { failure == nil ? .ready : .modelMissing }
    public func download(progress: @escaping @Sendable (SpeechStatus) -> Void) throws {
        try prepare()
        progress(.ready)
    }
    public func prepare() throws {
        if let failure { throw failure }
    }
    public func start() throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        try prepare()
        guard audio == nil else { throw FreeglideError.busy }
        let pair = AsyncThrowingStream<TranscriptUpdate, Error>.makeStream()
        audio = pair.continuation
        return pair.stream
    }
    public func yield(_ update: TranscriptUpdate) {
        audio?.yield(update)
        if case .partial = update { return }
        finish()
    }
    public func finish() {
        audio?.finish()
        audio = nil
    }
    public func cancel() { yield(.stopped) }
    public func listen(interrupt: @escaping @Sendable () -> Void) throws -> AsyncStream<HotkeyEvent> {
        try prepare()
        guard keys == nil else { throw FreeglideError.busy }
        self.interrupt = interrupt
        let pair = AsyncStream<HotkeyEvent>.makeStream()
        keys = pair.continuation
        return pair.stream
    }
    public func yield(_ event: HotkeyEvent) {
        if event.kind == .escape || event.kind == .takeover { interrupt?() }
        keys?.yield(event)
    }
    public func stopListening() {
        keys?.finish()
        keys = nil
        interrupt = nil
    }
}

/// Permission responses are configured, never requested from macOS.
public struct FakePermissions: PermissionService {
    private let state: PermissionState
    public init(_ state: PermissionState = .denied) { self.state = state }
    public func status(_ permission: Permission) async -> PermissionState { state }
    public func request(_ permission: Permission) async -> PermissionState { state }
}

/// A fixed parser and risk rule for routing tests.
public struct FakeLanguage: CommandLanguage {
    private let intent: Intent
    private let level: RiskLevel
    public init(_ intent: Intent, risk: RiskLevel) {
        self.intent = intent
        self.level = risk
    }
    public func parse(_ text: String) -> Intent { intent }
    public func risk(for proposal: PreparedAction, command: String) -> RiskLevel { level }
}

/// Scripted model turns. Exhaustion always stops the loop.
public actor FakePlanner: Planner {
    private var decisions: [PlanDecision]
    public init(_ decisions: [PlanDecision]) { self.decisions = decisions }
    public func status() -> ModelStatus { .available }
    public func prewarm() {}
    public func next(_ request: PlanRequest, stop: StopSignal) -> PlanDecision {
        guard !stop.isStopped else { return .ask(.cancelled) }
        return decisions.isEmpty ? .ask(.invalidPlan) : decisions.removeFirst()
    }
}

/// Empty at initialization. Tests can inspect writes without touching disk.
public actor MemoryStore: RecipeStore, ActivityLog {
    private var recipes: [Recipe] = []
    private var log: [LogEntry] = []
    public init() {}
    public func list() -> [Recipe] { recipes }
    public func save(_ recipe: Recipe) {
        remove(id: recipe.id)
        recipes.append(recipe)
    }
    public func remove(id: UUID) { recipes.removeAll { $0.id == id } }
    public func append(_ entry: LogEntry) { log.append(entry) }
    public func entries() -> [LogEntry] { log }
    public func clear() { log.removeAll() }
}
