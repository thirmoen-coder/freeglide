import Foundation
import Synchronization

/// Deliberately closed vocabulary. Resolve these using the active keyboard layout.
public enum Shortcut: String, Sendable, Codable, CaseIterable {
    case nextTab, previousTab, back, forward, zoomIn, zoomOut, undo, closeWindow
    case enter, commandEnter, space, tab, quit
}

/// Positive step count is stored separately from direction.
public enum Direction: String, Sendable, Codable { case up, down, left, right }

/// Intent, not permission. No shell, URLs, arbitrary key codes or unbound coordinates.
public enum Action: Sendable, Equatable, Codable {
    case scroll(Direction, count: Int)
    case shortcut(Shortcut)
    case openApp(bundleID: String)
    case menu(path: [String])
    case press(ElementQuery)
    case focus(ElementQuery)
    case write(text: String, field: ElementQuery?)
}

/// Independent condition required after delivery. Unknown changes never imply success.
public enum ExpectedEffect: Sendable, Equatable, Codable {
    case frontmost(bundleID: String)
    case focused, textInserted, scrolled, tabChanged, windowClosed, zoomChanged
    case selected(Bool)
    case appeared(ElementQuery)
    case disappeared(ElementQuery)
    case navigationChanged, documentChanged, activationObserved
}

/// Serializable for user-created recipes. Live handles and approvals are never persisted.
public struct PlanStep: Sendable, Equatable, Codable {
    public let action: Action
    public let expected: ExpectedEffect

    public init(_ action: Action, expecting expected: ExpectedEffect) {
        self.action = action
        self.expected = expected
    }
}

/// A concrete proposal pinned to a current observation. A nil target is app/window scoped.
public struct PreparedAction: Sendable, Equatable {
    public let step: PlanStep
    public let snapshot: ScreenSnapshot
    public let target: ScreenElement?
    public let consequence: Consequence?
    package let skill: SkillPreview?

    package init(skill: SkillPreview, snapshot: ScreenSnapshot) {
        self.skill = skill
        self.snapshot = snapshot
        target = nil
        consequence = nil
        // Deliberately invalid as AX input or a recipe. Only the skill executor
        // accepts this envelope. No fake element, bundle or action to actuate.
        step = PlanStep(.menu(path: []), expecting: .activationObserved)
    }

    public init(step: PlanStep, snapshot: ScreenSnapshot, target: ScreenElement?,
                consequence: Consequence? = nil) {
        skill = nil
        self.consequence = consequence
        self.step = step
        self.snapshot = snapshot
        self.target = target
    }
}

/// Stable reason codes for UI translation and redacted logging.
public enum FreeglideError: String, Error, Sendable, Codable {
    case unavailable, notImplemented, permissionDenied, cancelled, busy, timeout
    case invalidCommand, ambiguous, noMatch, staleTarget, protectedField, disabled
    case restricted, approvalDenied, unsupported, invalidPlan, noModel, invalidChecksum
    case downloadFailed, noSpeech, limitExceeded, verificationFailed, storageFailed
    /// The command does not exist here, as in «kopier» or «ny fane». The app is not to blame.
    case unknownCommand
    /// The time given for a reminder or an appointment has already passed.
    case timePassed
    /// The step needs a card, but too little is known about what happens to explain it on one.
    case cardUnavailable
}

/// Transport outcome, independent of observed effect. A possible delivery is never retried.
public enum ActionResult: Sendable, Equatable {
    case notSent(FreeglideError)
    case sent
    case uncertain(axCode: Int32?)
}

/// Native press result. Only known lack of support permits a revalidated alternative.
public enum PressResult: Sendable, Equatable {
    case unsupportedBeforeDispatch
    case result(ActionResult)
}

/// Report success only for an independently observed expected effect.
public enum Verification: Sendable, Equatable {
    case confirmed
    case failed(FreeglideError)
    case unknown
}

/// A missing or conflicting signal can only raise risk.
public enum RiskLevel: Int, Sendable, Comparable, Codable, CaseIterable {
    case green, yellow, red, black

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The only permitted source of approval is a deliberate card interaction.
public final class Approval: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let runID: UUID
    public let proposal: PreparedAction
    public let risk: RiskLevel
    public let expiresAt: ContinuousClock.Instant

    public var consequence: Consequence? { proposal.consequence }

    private let redeemed = Mutex(false)

    public static func == (lhs: Approval, rhs: Approval) -> Bool { lhs === rhs }

    /// The live card, including any copies held by a view, can issue at most one permit.
    func redeem() throws {
        try redeemed.withLock { used in
            guard !used, expiresAt > .now else { throw FreeglideError.approvalDenied }
            used = true
        }
    }

    public init(runID: UUID, proposal: PreparedAction,
                risk: RiskLevel, expiresAt: ContinuousClock.Instant) {
        self.id = UUID()
        self.runID = runID
        self.proposal = proposal
        self.risk = risk
        self.expiresAt = expiresAt
    }
}

/// One reply to one live card. The agent consumes it once, even if validation fails.
public struct ApprovalResponse: Sendable, Equatable {
    public let id: UUID
    public let runID: UUID
    public let accepted: Bool

    public init(id: UUID, runID: UUID, accepted: Bool) {
        self.id = id
        self.runID = runID
        self.accepted = accepted
    }
}
