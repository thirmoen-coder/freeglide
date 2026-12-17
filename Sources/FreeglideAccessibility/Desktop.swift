import Foundation
import FreeglideCore

/// One serial AX owner. The actor never runs a blocking AX call.
public actor Desktop: AccessibilityService {
    private let lane: AXLane
    private let observationTime: Duration

    /// One operation may take 1.4 s before it is given up. That is a ceiling for slow apps,
    /// and the caller allows 2 s. The references outlive the approval card, which is shown
    /// for 15 s after they are pinned.
    public init() {
        lane = AXLane(SystemAX(), milliseconds: 1_400, lifetime: .seconds(25))
        observationTime = .milliseconds(1_200)
    }

    package init(transport: any AXTransport, budgetMS: Int = 1_400,
                 lifetime: Duration = .seconds(25), observationTime: Duration = .milliseconds(100)) {
        lane = AXLane(transport, milliseconds: budgetMS, lifetime: lifetime)
        self.observationTime = observationTime
    }

    public func frontmost() async throws -> WindowBinding {
        try await lane.run { session, _ in try session.frontmost() }
    }

    public func snapshot(for binding: WindowBinding) async throws -> ScreenSnapshot {
        try await lane.run { try $0.snapshot(binding, $1) }
    }

    /// Read only what the step needs. Opening an app needs nothing from the window in front.
    /// A menu command also needs the named path in the menu bar, which is read without opening it.
    public func snapshot(for binding: WindowBinding, toward step: PlanStep?) async throws -> ScreenSnapshot {
        let purpose: ReadPlan.Purpose
        switch step?.action {
        case .openApp: purpose = .identity
        case .menu(let path): purpose = .menu(path)
        default: purpose = .window
        }
        return try await lane.run { try $0.snapshot(binding, $1, purpose: purpose) }
    }

    public nonisolated func match(_ query: ElementQuery, in snapshot: ScreenSnapshot) -> Match {
        Matching.find(query, in: snapshot)
    }

    public func prepare(_ step: PlanStep, in snapshot: ScreenSnapshot) async throws -> PreparedAction {
        try await lane.run { try $0.prepare(step, snapshot, $1) }
    }

    public func validate(_ proposal: PreparedAction, at point: CGPoint?) async throws {
        try await lane.run { try $0.validate(proposal, point, $1) }
    }

    public func performNative(_ permit: ExecutionPermit) async -> PressResult {
        guard !permit.stop.isStopped, !Task.isCancelled else { return .result(.notSent(.cancelled)) }
        guard permit.dispatchNS == nil else { return .result(.notSent(.approvalDenied)) }
        // The window is read again first. What is left must still be enough for a slow press.
        do { return try await lane.run(within: .milliseconds(lane.budget * 2)) { try $0.perform(permit, $1) } }
        catch {
            // A timeout during delivery cannot open up a second route.
            if permit.dispatchNS != nil { return .result(.uncertain(axCode: nil)) }
            return .result(.notSent(error as? FreeglideError ?? .unavailable))
        }
    }

    public func verifyInsertion(_ proposal: PreparedAction, prefix: String) async -> Verification {
        // A web view updates its tree some time after the text is on the screen.
        await observe(for: min(.milliseconds(800), observationTime)) {
            try $0.insertion(proposal, prefix: prefix, final: false, gate: $1)
        }
    }

    public func verify(_ proposal: PreparedAction) async -> Verification {
        let window: Duration
        if case .frontmost = proposal.step.expected {
            window = min(.milliseconds(4_700), observationTime * 4)
        } else {
            window = observationTime
        }
        return await observe(for: window) { try $0.verify(proposal, $1) }
    }

    /// Poll only independent observations. Never repeat the action. Sleep
    /// outside the lane so a cancellation or a new binding can intervene.
    private func observe(for duration: Duration,
                         _ check: @escaping @Sendable (Session, AXDeadline) throws -> Verification) async -> Verification {
        let end = ContinuousClock.now + duration
        repeat {
            do {
                try Task.checkCancellation()
                // The caller waits a little longer than `duration`, never for a whole slow reading.
                let left = max(.milliseconds(200), ContinuousClock.now.duration(to: end))
                let verdict = try await lane.run(within: min(left, .milliseconds(lane.budget)), check)
                if verdict != .unknown { return verdict }
            } catch let error as FreeglideError {
                switch error {
                case .protectedField, .restricted, .cancelled, .verificationFailed: return .failed(error)
                // The window may be opening, closing or busy with what was asked of it. Look again.
                default: break
                }
            } catch { return Task.isCancelled ? .failed(.cancelled) : .unknown }
            guard .now + .milliseconds(25) < end else { return .unknown }
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return .failed(.cancelled) }
        } while .now < end
        return .unknown
    }
}
