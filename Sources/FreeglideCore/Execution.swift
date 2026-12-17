import Dispatch
import Foundation
import Synchronization

/// One signal per run. The hotkey handler can stop work without waiting on an actor.
public final class StopSignal: Sendable {
    private let stopped = Mutex(false)
    public init() {}

    public var isStopped: Bool { stopped.withLock { $0 } }

    /// Idempotent and irreversible, including before the run starts.
    public func stop() { stopped.withLock { $0 = true } }
}

/// Single-use handoff from policy to the delivery service. Never serialize or replay.
/// The agent owns the live card registry. Input owns the call to claim().
public final class ExecutionPermit: Sendable {
    public let runID: UUID
    public let proposal: PreparedAction
    public let risk: RiskLevel
    public let stop: StopSignal
    private let expiresAt: ContinuousClock.Instant?
    private struct State: Sendable {
        var claimed = false
        var dispatchNS: UInt64?
    }
    private let state = Mutex(State())

    /// First attempt at the system boundary, independent of the eventual result.
    public var dispatchNS: UInt64? { state.withLock { $0.dispatchNS } }

    /// Yellow and red both require an exact, affirmative and still live card.
    public init(runID: UUID, proposal: PreparedAction, risk: RiskLevel, stop: StopSignal,
                approval: Approval? = nil, response: ApprovalResponse? = nil) throws {
        guard !stop.isStopped else { throw FreeglideError.cancelled }
        guard risk != .black, !proposal.snapshot.isRestricted else { throw FreeglideError.restricted }
        if let skill = proposal.skill {
            guard skill.isValid(for: risk), proposal.target == nil, proposal.consequence == nil else {
                throw FreeglideError.approvalDenied
            }
        } else if let target = proposal.target {
            guard !target.isProtected else { throw FreeglideError.protectedField }
            guard target.isEnabled else { throw FreeglideError.disabled }
            guard proposal.snapshot.elements.contains(target),
                  proposal.snapshot.elements.lazy.filter({ $0.id == target.id }).count == 1
            else { throw FreeglideError.staleTarget }
            if case .write(let text, _) = proposal.step.action {
                guard !text.isEmpty else { throw FreeglideError.invalidCommand }
                guard target.id == proposal.snapshot.focusedID,
                      target.role == .textField || target.role == .textArea
                else { throw FreeglideError.staleTarget }
            }
        } else if case .openApp = proposal.step.action {
            // App launch is the only action without an element.
        } else {
            throw FreeglideError.noMatch
        }
        if proposal.skill == nil && (risk == .red || proposal.consequence != nil) {
            guard risk == .red, proposal.consequence?.matches(proposal) == true else {
                throw FreeglideError.approvalDenied
            }
        }
        if risk != .green {
            guard let approval, let response, response.accepted,
                  response.id == approval.id, response.runID == runID, approval.runID == runID,
                  approval.proposal == proposal, approval.risk == risk,
                  approval.expiresAt > .now else { throw FreeglideError.approvalDenied }
            try approval.redeem()
            expiresAt = approval.expiresAt
        } else {
            guard approval == nil, response == nil else { throw FreeglideError.approvalDenied }
            expiresAt = nil
        }
        self.runID = runID
        self.proposal = proposal
        self.risk = risk
        self.stop = stop
    }

    /// Claim once before dispatch. Still check stop and live AX state before every effect.
    public func claim() throws {
        try state.withLock { value in
            guard !value.claimed else { throw FreeglideError.approvalDenied }
            value.claimed = true
            guard !stop.isStopped else { throw FreeglideError.cancelled }
            if let expiresAt, expiresAt <= .now { throw FreeglideError.approvalDenied }
        }
    }

    /// Re-check each member of an approved batch, including after a suspension.
    package func checkLive() throws {
        guard !Task.isCancelled, !stop.isStopped else { throw FreeglideError.cancelled }
        if let expiresAt, expiresAt <= .now { throw FreeglideError.approvalDenied }
    }

    /// Called once at the first actual native or synthetic dispatch, after a fresh validation.
    public func beginDispatch() throws {
        try state.withLock { value in
            guard !stop.isStopped else { throw FreeglideError.cancelled }
            guard value.claimed, value.dispatchNS == nil else { throw FreeglideError.approvalDenied }
            if let expiresAt, expiresAt <= .now { throw FreeglideError.approvalDenied }
            value.dispatchNS = DispatchTime.now().uptimeNanoseconds
        }
    }
}

/// Shared CGEvent eventSourceUserData marker. This is a loop filter, never authentication.
public enum InputMarker {
    public static let synthetic: Int64 = 0x52564E5F494E5054
}
