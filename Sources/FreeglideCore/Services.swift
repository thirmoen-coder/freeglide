import Foundation

/// Pure and deterministic. Classify again on the full resolved context.
public protocol CommandLanguage: Sendable {
    func parse(_ text: String) -> Intent
    func needsLabels(_ text: String) -> Bool
    func parse(_ text: String, in screen: ScreenSnapshot) -> Intent
    func choice(_ text: String) -> Int?
    func risk(for proposal: PreparedAction, command: String) -> RiskLevel
}

public extension CommandLanguage {
    func needsLabels(_ text: String) -> Bool { false }
    func parse(_ text: String, in screen: ScreenSnapshot) -> Intent { parse(text) }
    func choice(_ text: String) -> Int? { nil }
}

/// Own all AX handles and bound blocking calls. Read no secure values.
public protocol AccessibilityService: Sendable {
    func frontmost() async throws -> WindowBinding
    func snapshot(for binding: WindowBinding) async throws -> ScreenSnapshot
    /// Read what the known next step needs. A menu command also reads the named path in the
    /// menu bar, without opening any menu. Nil reads the window as `snapshot(for:)` does.
    func snapshot(for binding: WindowBinding, toward step: PlanStep?) async throws -> ScreenSnapshot
    func match(_ query: ElementQuery, in snapshot: ScreenSnapshot) -> Match
    func prepare(_ step: PlanStep, in snapshot: ScreenSnapshot) async throws -> PreparedAction
    /// Compare against current AX state. A point additionally requires a matching hit test.
    func validate(_ proposal: PreparedAction, at point: CGPoint?) async throws
    /// Perform AXPress or set AXFocused inside the handle owner after a final validation.
    func performNative(_ permit: ExecutionPermit) async -> PressResult
    /// Compare the cumulative inserted prefix against a private, nonsecure baseline.
    func verifyInsertion(_ proposal: PreparedAction, prefix: String) async -> Verification
    func verify(_ proposal: PreparedAction) async -> Verification
}

public extension AccessibilityService {
    func snapshot(for binding: WindowBinding, toward step: PlanStep?) async throws -> ScreenSnapshot {
        try await snapshot(for: binding)
    }
}

/// Claim the permit once and revalidate per event, including per text chunk.
public protocol InputService: Sendable {
    func execute(_ permit: ExecutionPermit) async -> ActionResult
}

/// Explicit download only. A session's stream ends on final, error or cancellation.
public protocol SpeechService: Sendable {
    func status() async -> SpeechStatus
    func download(progress: @escaping @Sendable (SpeechStatus) -> Void) async throws
    func prepare() async throws
    func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error>
    func finish() async
    func cancel() async
}

/// The synchronous interrupt closure must run even when an actor is busy.
public protocol HotkeySource: Sendable {
    func listen(interrupt: @escaping @Sendable () -> Void) async throws -> AsyncStream<HotkeyEvent>
    func stopListening() async
    func selectKey(_ key: TalkKey) async
}

public extension HotkeySource {
    func selectKey(_ key: TalkKey) async {}
}

/// No execution tools. Refusal, an invalid target or unavailability returns .ask.
public protocol Planner: Sendable {
    func status() async -> ModelStatus
    func prewarm() async
    func next(_ request: PlanRequest, stop: StopSignal) async -> PlanDecision
}

/// Exactly one active run. A caller stops it directly via the shared signal.
public protocol AgentService: Sendable {
    func run(_ command: Command, stop: StopSignal, events: @escaping EventSink) async -> AgentOutcome
    func respond(_ response: ApprovalResponse) async
    func cancel(runID: UUID) async
}

/// Persist user-created recipes separately from redacted diagnostics.
public protocol RecipeStore: Sendable {
    func list() async throws -> [Recipe]
    func save(_ recipe: Recipe) async throws
    func remove(id: UUID) async throws
}

/// Local-only activity history, with explicit user deletion.
public protocol ActivityLog: Sendable {
    func append(_ entry: LogEntry) async throws
    func entries() async throws -> [LogEntry]
    func clear() async throws
}

/// Requests require a separate, explicit user gesture.
public protocol PermissionService: Sendable {
    func status(_ permission: Permission) async -> PermissionState
    func request(_ permission: Permission) async -> PermissionState
}
