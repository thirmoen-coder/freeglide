import Foundation

/// Source of a final, user-initiated command.
public enum CommandSource: String, Sendable, Codable { case keyboard, speech }

/// Capture the front window before the overlay can change focus.
public struct Command: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let source: CommandSource
    public let binding: WindowBinding

    public init(id: UUID = UUID(), text: String, source: CommandSource, binding: WindowBinding) {
        self.id = id
        self.text = text
        self.source = source
        self.binding = binding
    }
}

/// Only .think is eligible for model planning. .ask is terminal for this run.
public enum Intent: Sendable, Equatable {
    case stop
    case reflex(PlanStep)
    case look(PlanStep)
    case think
    case recipe(name: String)
    case ask(FreeglideError)
}

/// Stable route names for metrics.
public enum Route: String, Sendable, Codable, CaseIterable { case reflex, look, think, recipe }

/// A recipe stores explicit user intent and a bundle boundary, never a capability.
public struct Recipe: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let bundleID: String
    public let steps: [PlanStep]

    public init(id: UUID = UUID(), name: String, bundleID: String, steps: [PlanStep]) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.steps = steps
    }
}

/// A fresh observation for each model turn. History contains verified steps only.
public struct PlanRequest: Sendable, Equatable {
    public let command: Command
    public let snapshot: ScreenSnapshot
    public let completed: [PlanStep]

    public init(command: Command, snapshot: ScreenSnapshot, completed: [PlanStep] = []) {
        self.command = command
        self.snapshot = snapshot
        self.completed = completed
    }
}

/// Never return a queue of executable actions. Alias and observation expire together.
public enum PlanDecision: Sendable, Equatable {
    case next(PlanStep, snapshotID: UUID, targetID: UUID?)
    case ask(FreeglideError)
    case done
}

/// UI can distinguish a missing local model from a disabled OS feature.
public enum ModelStatus: String, Sendable { case available, disabled, notReady, unsupported }

/// Revisions replace the current utterance. Only one final may start a run.
public enum TranscriptUpdate: Sendable, Equatable {
    case partial(String)
    case final(String)
    case stopped
}

/// Physical input boundaries. Interrupts bypass ordinary command routing.
public enum TalkKey: String, Sendable, CaseIterable { case rightOption, rightCommand, function }

public struct HotkeyEvent: Sendable, Equatable {
    public enum Kind: Sendable { case down, up, escape, takeover }
    public let kind: Kind
    public let uptimeNS: UInt64

    public init(_ kind: Kind, uptimeNS: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        self.kind = kind
        self.uptimeNS = uptimeNS
    }
    public static var down: Self { .init(.down) }
    public static var up: Self { .init(.up) }
    public static var escape: Self { .init(.escape) }
    public static var takeover: Self { .init(.takeover) }
}

/// Model state has no paths or private transcript data.
public enum SpeechStatus: Sendable, Equatable {
    case backendMissing, modelMissing, ready
    case downloading(received: Int64, total: Int64)
}

/// User permissions. Checking the status must never raise a dialog.
public enum Permission: Sendable, CaseIterable { case accessibility, microphone, inputMonitoring }
public enum PermissionState: Sendable { case undecided, denied, granted }

/// State changes are ordered within a single run.
public enum AgentPhase: String, Sendable, Codable {
    case routing, observing, planning, previewing, awaitingApproval, executing, verifying, stopped
}

/// A display choice, not a live AX alias. Re-resolve the whole list before use.
public struct Candidate: Sendable, Equatable {
    public let label: String
    public let role: ElementRole
    public let frame: CGRect
    public let enabled: Bool
    public let selected: Bool?

    public init(_ element: ScreenElement) {
        label = element.label
        role = element.role
        frame = element.frame
        enabled = element.isEnabled
        selected = element.isSelected
    }

    /// The form two labels are compared in: same letters, case and width aside, with single spaces.
    public static func key(_ label: String) -> String {
        label.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "nb_NO"))
    }

    /// True when every candidate has the same label, so only a number can tell them apart.
    public static func shareLabel(_ options: [Candidate]) -> Bool {
        Set(options.map { key($0.label) }).count == 1
    }
}

/// The return value is terminal. Unknown means that something may have happened.
public enum AgentOutcome: Sendable, Equatable {
    case completed(steps: Int)
    case ask(FreeglideError, candidates: [Candidate] = [])
    case failed(FreeglideError)
    case cancelled
    case uncertain
}

/// Delivered in order. Await the preview callback before posting input.
public enum AgentEvent: Sendable, Equatable {
    case phase(AgentPhase)
    case route(Route)
    case preview(PreparedAction, RiskLevel)
    case approval(Approval)
    /// The input reached the target app. Whether it had the intended effect comes with `verified`.
    case delivered
    case verified(Verification)
    case answer(String)
    case skillProblem(String)
}

/// Each callback carries its run ID to reject late events.
public typealias EventSink = @Sendable (UUID, AgentEvent) async -> Void

/// Redacted metric names. Never serialize Command, Action, AgentEvent or a target to log.
public enum Milestone: String, Sendable, Codable {
    case release, transcript, route, plan, preview, approval, preflight, dispatch, effect, stop, end
}

/// Coarse log categories deliberately exclude payloads, labels and error descriptions.
public enum ActionKind: String, Sendable, Codable { case scroll, shortcut, openApp, menu, press, focus, write, skill }
public enum EffectStatus: String, Sendable, Codable { case notSent, sent, confirmed, failed, unknown }

/// Safe fields only. Uptime is monotonic. Wall time is milliseconds since the Unix epoch.
/// A missing wall time is valid in older logs. Only an explicit true can record consent.
public struct LogEntry: Sendable, Codable, Equatable {
    public let runID: UUID
    public let step: Int
    public let milestone: Milestone
    public let uptimeNS: UInt64
    public let wallTimeMS: Int64?
    public let approved: Bool?
    public let route: Route?
    public let risk: RiskLevel?
    public let reason: FreeglideError?
    public let action: ActionKind?
    public let effect: EffectStatus?

    public init(runID: UUID, step: Int, milestone: Milestone, uptimeNS: UInt64,
                route: Route? = nil, risk: RiskLevel? = nil, reason: FreeglideError? = nil,
                action: ActionKind? = nil, effect: EffectStatus? = nil,
                wallTimeMS: Int64 = Int64(Date().timeIntervalSince1970 * 1000), approved: Bool? = nil) {
        self.wallTimeMS = wallTimeMS
        self.approved = milestone == .approval ? approved : nil
        self.runID = runID
        self.step = step
        self.milestone = milestone
        self.uptimeNS = uptimeNS
        self.route = route
        self.risk = risk
        self.reason = reason
        self.action = action
        self.effect = effect
    }
}
