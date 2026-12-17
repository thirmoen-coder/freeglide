import CoreGraphics
import Foundation
import FreeglideCore

/// One visible line per step. A tick requires an observed effect.
package struct StepRow: Sendable, Equatable, Identifiable {
    package enum Status: Sendable, Equatable { case active, confirmed, failed, uncertain }
    package let id: Int
    package let title: String
    package var status: Status

    package init(id: Int, title: String, status: Status) {
        self.id = id
        self.title = title
        self.status = status
    }
}

/// The terminal message for one session.
package struct ResultNote: Sendable, Equatable {
    package enum Kind: Sendable, Equatable { case done, question, failed, uncertain, blocked, stopped }
    package enum Remedy: Sendable, Equatable { case rewrite, permissions, speechModel, clearActivity }
    package let kind: Kind
    package let title: String
    package var detail: String?
    package var remedy: Remedy?

    package init(_ kind: Kind, _ title: String, _ detail: String? = nil, remedy: Remedy? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.remedy = remedy
    }

    package init(_ error: FreeglideError) {
        let text = AppStrings.problem(error)
        let kind: Kind
        var remedy: Remedy?
        switch error {
        case .restricted, .protectedField: kind = .blocked
        case .cancelled: kind = .stopped
        case .approvalDenied: kind = .stopped
        case .permissionDenied: (kind, remedy) = (.failed, .permissions)
        // Clearing the log is what repairs a damaged one. The button asks before it deletes anything.
        case .storageFailed: (kind, remedy) = (.failed, .clearActivity)
        case .cardUnavailable: kind = .blocked
        case .ambiguous, .noMatch, .invalidCommand, .noModel, .invalidPlan, .limitExceeded, .noSpeech,
             .unknownCommand, .timePassed:
            (kind, remedy) = (.question, .rewrite)
        default: (kind, remedy) = (.failed, .rewrite)
        }
        self.init(kind, text.title, text.detail, remedy: remedy)
    }
}

/// The live card as shown. The capability itself stays with the agent.
package struct ApprovalCard: Sendable, Equatable, Identifiable {
    package let id: UUID
    package let runID: UUID
    package let expiresAt: ContinuousClock.Instant
    package let content: ApprovalContent
    /// Set after a short delay. Only then may the card take the keyboard, so a key already on its way
    /// to the other app cannot land in the card.
    package var keyboard = false
    /// How long Space must be held on a physical keyboard to say yes.
    package var hold: Duration = .seconds(1)

    package init(_ approval: Approval, content: ApprovalContent, hold: Duration = .seconds(1)) {
        id = approval.id
        runID = approval.runID
        expiresAt = approval.expiresAt
        self.content = content
        self.hold = hold
    }
}

/// Everything the floating panel shows, as one value. Invalid combinations cannot be expressed.
public struct OverlayState: Sendable, Equatable {
    package enum Phase: Sendable, Equatable {
        case hidden
        /// Not ready until the target window is captured. Only then may the panel take the keyboard.
        case composing(ready: Bool)
        case listening, transcribing
        case working(AgentPhase)
        case approval(ApprovalCard)
        case result(ResultNote)
    }

    package var phase: Phase = .hidden
    package var command = ""
    package var steps: [StepRow] = []
    package var hint: String?
    /// Global Quartz frame of the marked target. The panel moves out of its way.
    package var avoiding: CGRect?

    package init(_ phase: Phase = .hidden, command: String = "", steps: [StepRow] = [], hint: String? = nil) {
        self.phase = phase
        self.command = command
        self.steps = steps
        self.hint = hint
    }

    /// Stop is offered whenever something can still happen.
    package var canStop: Bool {
        switch phase {
        case .listening, .transcribing, .working, .approval: true
        case .hidden, .composing, .result: false
        }
    }

    package var takesKeyboard: Bool {
        switch phase {
        case .composing(let ready): ready
        case .approval(let card): card.keyboard
        default: false
        }
    }
}
