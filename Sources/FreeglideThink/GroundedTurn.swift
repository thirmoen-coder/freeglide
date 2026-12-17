import Foundation
import FoundationModels
import FreeglideCore

enum Verb: String, Sendable {
    case press, focus, write, ask, stop, done, skill
}

/// The only two properties representable by the model. No text, selectors or coordinates.
struct Choice {
    let verb: Verb
    let alias: Int

    init(_ content: GeneratedContent) throws {
        guard content.isComplete, case .structure(let fields, let keys) = content.kind,
              keys.count == 2, Set(keys) == ["action", "id"], fields.count == 2,
              case .string(let action) = fields["action"]?.kind, let verb = Verb(rawValue: action),
              case .number(let raw) = fields["id"]?.kind, let alias = Int(exactly: raw),
              (0...10).contains(alias) else { throw FreeglideError.invalidPlan }
        self.verb = verb
        self.alias = alias
    }
}

/// A constraint derived from the original command before considering screen data.
struct Goal: Sendable {
    let verb: Verb
    let userLabel: String
    let label: String
    let role: ElementRole?
    let payload: String?
    let effect: ExpectedEffect

    init(_ verb: Verb, label: String, role: ElementRole? = nil, payload: String? = nil,
         effect: ExpectedEffect = .activationObserved) throws {
        guard PlannerText.validLabel(label) else { throw FreeglideError.ambiguous }
        self.verb = verb
        userLabel = label
        self.label = PlannerText.key(label)
        self.role = role
        self.payload = payload
        self.effect = effect
    }

    func accepts(_ candidate: ElementRole) -> Bool {
        if let role { return candidate == role }
        return candidate == .textField || candidate == .textArea
    }

    func step(_ verb: Verb, query: ElementQuery) throws -> PlanStep {
        switch verb {
        case .press: return PlanStep(.press(query), expecting: effect)
        case .focus: return PlanStep(.focus(query), expecting: .focused)
        case .write:
            guard let payload else { throw FreeglideError.invalidPlan }
            return PlanStep(.write(text: payload, field: query), expecting: .textInserted)
        default: throw FreeglideError.invalidPlan
        }
    }

    /// Reconcile the *entire* verified prefix, including target, text and expected effect.
    /// A write may need a separate, verified focus before insertion.
    func verified(_ step: PlanStep) throws -> (Verb, ElementQuery) {
        let query: ElementQuery
        let action: Verb
        switch step.action {
        case .press(let item): (action, query) = (.press, item)
        case .focus(let item): (action, query) = (.focus, item)
        case .write(let text, .some(let item)):
            guard let payload, payload.utf8.elementsEqual(text.utf8) else { throw FreeglideError.invalidPlan }
            (action, query) = (.write, item)
        default: throw FreeglideError.invalidPlan
        }
        guard action == verb || (verb == .write && action == .focus),
              query.ordinal == nil, let role = query.role, accepts(role),
              PlannerText.validLabel(query.label), PlannerText.key(query.label) == label,
              try self.step(action, query: query) == step else { throw FreeglideError.invalidPlan }
        return (action, query)
    }
}

private struct Progress {
    let current: Goal?
    let lastQuery: ElementQuery?
    let pendingFocus: ElementQuery?
    let verified: [Verb]

    init(goals: [Goal], completed: [PlanStep]) throws {
        var remaining = goals[...]
        var latest: ElementQuery?
        var focus: ElementQuery?
        var verbs: [Verb] = []
        for step in completed {
            guard let goal = remaining.first else { throw FreeglideError.invalidPlan }
            let (verb, query) = try goal.verified(step)
            if let focus, focus != query || verb != .write { throw FreeglideError.invalidPlan }
            if verb == .focus && goal.verb == .write {
                focus = query
            } else {
                focus = nil
                remaining.removeFirst()
            }
            latest = query
            verbs.append(verb)
        }
        current = remaining.first
        lastQuery = latest
        pendingFocus = focus
        verified = verbs
    }
}

/// Only generic, unambiguous context and the exact goal reach the prompt.
/// Resolve across the entire observation before capping the display list.
private struct Candidates {
    let target: ScreenElement
    let query: ElementQuery
    let rows: [String]
    let alias: Int

    init(goal: Goal, snapshot: ScreenSnapshot) throws {
        let publicItems = snapshot.elements.filter { !$0.isProtected }
        let groups = Dictionary(grouping: publicItems) { PlannerText.key($0.label) }
        guard let matches = groups[goal.label], let element = matches.first else { throw FreeglideError.noMatch }
        guard matches.count == 1 else { throw FreeglideError.ambiguous }
        guard goal.accepts(element.role) else { throw FreeglideError.noMatch }
        guard Self.readable(element) else { throw FreeglideError.ambiguous }
        let relevant = publicItems.filter { goal.accepts($0.role) }
        let context = relevant.filter {
            let key = PlannerText.key($0.label)
            return key != goal.label && PlannerText.context.contains(key) &&
                groups[key]?.count == 1 && Self.readable($0)
        }
        // Preserve reading order, reserving one slot for the independently resolved target.
        let keep = Set(context.prefix(9).map(\.id)).union([element.id])
        let visible = relevant.filter { keep.contains($0.id) }
        guard let index = visible.firstIndex(of: element), visible.count <= 10 else { throw FreeglideError.invalidPlan }
        target = element
        query = ElementQuery(label: element.label, role: element.role)
        alias = index + 1
        rows = visible.enumerated().map { "\($0.offset + 1)|\($0.element.role.rawValue)|\($0.element.label)" }
    }

    private static func readable(_ element: ScreenElement) -> Bool {
        let frame = element.frame
        return element.isEnabled && !element.isProtected && frame.origin.x.isFinite && frame.origin.y.isFinite &&
            frame.size.width.isFinite && frame.size.height.isFinite && frame.size.width > 0 && frame.size.height > 0 &&
            frame.maxX.isFinite && frame.maxY.isFinite && PlannerText.validLabel(element.label)
    }
}

struct GroundedTurn: Sendable {
    let input: ModelInput
    private let verb: Verb
    private let alias: Int
    let proposal: PlanDecision
    private let expires: ContinuousClock.Instant

    init(_ request: PlanRequest) throws {
        let screen = request.snapshot
        let binding = request.command.binding
        // Upper bound from the AX handle lifetime. Live validation is still mandatory.
        let now = ContinuousClock.now
        expires = screen.observedAt + .seconds(15)
        guard screen.observedAt <= now, now < expires, binding == screen.binding,
              binding.pid > 0, binding.launchedAt > 0,
              !binding.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw FreeglideError.staleTarget }
        guard !screen.isRestricted else { throw FreeglideError.invalidPlan }
        guard request.completed.count <= 8, screen.elements.count <= 4096,
              screen.elements.allSatisfy({ $0.label.utf8.count <= 1024 }) else { throw FreeglideError.limitExceeded }
        guard !screen.elements.isEmpty else { throw FreeglideError.noMatch }
        guard Set(screen.elements.map(\.id)).count == screen.elements.count else { throw FreeglideError.invalidPlan }
        if let id = screen.focusedID {
            guard let focused = screen.elements.first(where: { $0.id == id }) else { throw FreeglideError.staleTarget }
            guard !focused.isProtected else { throw FreeglideError.invalidPlan }
        }

        let goals = try PlannerText.goals(request.command.text)
        let progress = try Progress(goals: goals, completed: request.completed)
        guard let goal = progress.current else {
            guard let last = goals.last, !progress.verified.isEmpty else { throw FreeglideError.invalidPlan }
            if last.verb == .focus || last.verb == .write {
                let field = try Candidates(goal: last, snapshot: screen)
                guard field.target.id == screen.focusedID, field.query == progress.lastQuery
                else { throw FreeglideError.staleTarget }
            }
            verb = .done
            alias = 0
            proposal = .done
            input = try ModelInput(verb: .done, label: "", verified: progress.verified, rows: [])
            return
        }

        if case .appeared(let expected) = goal.effect,
           screen.elements.contains(where: { PlannerText.key($0.label) == PlannerText.key(expected.label) }) {
            throw FreeglideError.ambiguous
        }
        let candidates = try Candidates(goal: goal, snapshot: screen)
        let focused = candidates.target.id == screen.focusedID
        if let previous = progress.pendingFocus, !focused || previous != candidates.query {
            throw FreeglideError.staleTarget
        }
        verb = goal.verb == .write && !focused ? .focus : goal.verb
        alias = candidates.alias
        let step = try goal.step(verb, query: candidates.query)
        proposal = .next(step, snapshotID: screen.id, targetID: candidates.target.id)
        input = try ModelInput(verb: verb, label: goal.userLabel,
                               verified: progress.verified, rows: candidates.rows)
    }

    func decision(for content: GeneratedContent) throws -> PlanDecision {
        guard ContinuousClock.now < expires else { throw FreeglideError.staleTarget }
        let choice = try Choice(content)
        switch (choice.verb, choice.alias) {
        case (.ask, 0): return .ask(.ambiguous)
        case (.stop, 0): return .ask(.cancelled)
        default:
            guard choice.verb == verb, choice.alias == alias else { throw FreeglideError.invalidPlan }
            return proposal
        }
    }
}
