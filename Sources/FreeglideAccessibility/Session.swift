import Foundation
import FreeglideCore

struct Record {
    let before: Observation
    let aliases: [AXHandle: UUID]
    let screen: ScreenSnapshot
    var proposal: PreparedAction?
    var target: AXHandle?
    var selectedObject: AXHandle?
    var baseline: FieldContents?
    var progress = ""
    /// The last complete reading that agreed with `before`.
    var latest: Observation
    /// Tokens for plain labels, to see whether the window answered a press.
    var texts: [AXHandle: Int] = [:]
    /// The app accepted the press. Set at most once, never from a guess.
    var delivered = false
    var windowlessSince: ContinuousClock.Instant?

    init(_ before: Observation, binding: WindowBinding) {
        self.before = before
        latest = before
        aliases = Dictionary(uniqueKeysWithValues: before.order.map { ($0, UUID()) })
        screen = before.project(binding, aliases: aliases)
    }

    func resolve(_ action: Action) throws -> AXHandle? {
        if screen.isRestricted { throw FreeglideError.restricted }
        if case .openApp(let bundle) = action {
            guard !bundle.isEmpty, bundle.contains("."), !bundle.contains(where: \.isWhitespace) else {
                throw FreeglideError.invalidCommand
            }
            return nil
        }
        switch before.seal {
        case .application: throw FreeglideError.restricted
        case .noWindow: throw FreeglideError.noMatch
        case .identity: throw FreeglideError.staleTarget
        case nil: break
        }
        let ref: AXHandle?
        switch action {
        case .openApp: return nil
        case .press(let query), .focus(let query):
            ref = try matched(query)
        case .write(let text, let field):
            guard !text.isEmpty, !text.contains(where: \.isNewline) else { throw FreeglideError.invalidCommand }
            ref = try field.map(matched) ?? before.focus
            guard ref == before.focus else { throw FreeglideError.staleTarget }
        case .shortcut(let key):
            // AX doesn't tell us the next tab stop in this interface.
            if key == .tab && (before.incomplete || before.nodes.values.contains(where: { $0.protected })) {
                throw FreeglideError.protectedField
            }
            ref = before.focus
        case .scroll(let direction, let count):
            guard (1...10).contains(count) else { throw FreeglideError.invalidCommand }
            ref = try before.scrollArea(for: direction)
        case .menu(let path):
            let keys = path.map(Matching.key)
            guard keys.count >= 2, !keys.contains("") else { throw FreeglideError.invalidCommand }
            let matches = before.order.filter {
                guard let node = before.nodes[$0], node.role == .menuItem else { return false }
                return node.path.map(Matching.key) == keys
            }
            if matches.count > 1 { throw FreeglideError.ambiguous }
            ref = matches.first
        }
        guard let ref, let node = before.nodes[ref] else { throw FreeglideError.noMatch }
        guard !node.protected else { throw FreeglideError.protectedField }
        guard node.role != .other, node.facts.frame?.usable == true else { throw FreeglideError.unsupported }
        guard node.enabled else { throw FreeglideError.disabled }
        guard !node.sensitive, !Restrictions.sensitive(node.label), !node.path.contains(where: Restrictions.sensitive)
        else { throw FreeglideError.restricted }
        if let dialog = before.dialogs.first, !before.within(ref, dialog) { throw FreeglideError.restricted }
        switch action {
        case .write where !node.facts.isField: throw FreeglideError.protectedField
        case .press where ![.button, .link, .checkbox, .tab].contains(node.role): throw FreeglideError.unsupported
        case .focus where node.role == .menuItem: throw FreeglideError.unsupported
        default: break
        }
        return ref
    }

    private func matched(_ query: ElementQuery) throws -> AXHandle {
        switch Matching.find(query, in: screen) {
        case .ambiguous: throw FreeglideError.ambiguous
        case .missing: throw FreeglideError.noMatch
        case .unique(let match):
            guard let ref = aliases.first(where: { $0.value == match.id })?.key else {
                throw FreeglideError.staleTarget
            }
            return ref
        }
    }
}

extension Observation {
    /// The area around the focus, as long as it can scroll. Otherwise the area that fills
    /// most of the window, such as the message list above a small reply field.
    func scrollArea(for direction: Direction) throws -> AXHandle? {
        func size(_ ref: AXHandle) -> Double {
            nodes[ref]?.facts.frame.map { Double($0.width * $0.height) } ?? 0
        }
        func scrolls(_ ref: AXHandle) -> Bool {
            let facts = nodes[ref]?.facts
            return (direction == .up || direction == .down ? facts?.vertical : facts?.horizontal) != nil
        }
        let areas = order.filter { nodes[$0]?.role == .scrollArea && nodes[$0]?.visible == true }
        let outer = areas.filter { area in !areas.contains { $0 != area && within(area, $0) } }
        let ranked = outer.sorted { size($0) > size($1) }
        let main = ranked.first.flatMap { first in
            ranked.count == 1 || size(first) >= 1.5 * size(ranked[1]) ? first : nil
        }
        if let focus {
            let around = path(to: focus).filter { nodes[$0]?.role == .scrollArea }
            if let area = around.first(where: scrolls) { return area }
            if let area = around.first, main == nil || main == area || areas.count == 1 { return area }
        }
        if main == nil, areas.count > 1 { throw FreeglideError.ambiguous }
        return main ?? areas.first
    }
}

/// Owned exclusively by AXLane. The desktop has a single active binding and
/// observation, just as the coordinator has a single active run.
final class Session {
    let transport: any AXTransport
    let lifetime: Duration
    /// A complete reading this recent is not repeated. Only the target is checked again.
    static let fresh = Duration.milliseconds(500)
    static let freshWhileMoving = Duration.seconds(3)

    private(set) var expiry: ContinuousClock.Instant?
    private var bindingExpiry: ContinuousClock.Instant?
    private var window: AXHandle?
    private var binding: WindowBinding?
    private var settled: AXHandle?
    var record: Record?

    init(_ transport: any AXTransport, lifetime: Duration) {
        self.transport = transport
        self.lifetime = lifetime
    }

    /// The references behind a proposal are dropped first. The identity of the window is
    /// checked against the live window every time, and lasts through a long dictation.
    func expire() {
        if let expiry, expiry <= .now { drop() }
        if let bindingExpiry, bindingExpiry <= .now { invalidate() }
    }

    var nextExpiry: ContinuousClock.Instant? { [expiry, bindingExpiry].compactMap { $0 }.min() }

    private func drop() {
        record = nil
        expiry = nil
    }

    private func invalidate() {
        drop()
        binding = nil
        window = nil
        settled = nil
        bindingExpiry = nil
    }

    func frontmost() throws -> WindowBinding {
        let front = try transport.front()
        let process = front.process
        guard process.pid > 0, process.launchedAt > 0, !process.bundleID.isEmpty else {
            throw FreeglideError.unavailable
        }
        if let binding, sameWindow(front, binding) {
            bindingExpiry = .now + lifetime * 5
            return binding
        }
        invalidate()
        let result = WindowBinding(pid: process.pid, launchedAt: process.launchedAt,
                                   bundleID: process.bundleID, windowID: UUID())
        binding = result
        window = front.window
        bindingExpiry = .now + lifetime * 5
        return result
    }

    private func sameWindow(_ front: AXFront, _ expected: WindowBinding) -> Bool {
        binding == expected && window == front.window &&
            front.process == ProcessIdentity(expected.pid, expected.launchedAt, expected.bundleID)
    }

    func read(_ expected: WindowBinding, _ gate: AXDeadline, _ plan: ReadPlan = ReadPlan()) throws -> Observation {
        try gate.check()
        guard binding == expected, let bindingExpiry, .now < bindingExpiry else { throw FreeglideError.staleTarget }
        let front = try transport.front()
        guard sameWindow(front, expected) else {
            if record?.delivered != true { invalidate() }
            throw FreeglideError.staleTarget
        }
        return try Observation(front: front, transport: transport, gate: gate, plan: plan)
    }

    /// Calculator and Safari settle their focus only after the first question. Nothing has been
    /// promised about the window yet, so a reading that was overtaken is made once more.
    private func readAgain(_ expected: WindowBinding, _ gate: AXDeadline, _ plan: ReadPlan) throws -> Observation {
        do { return try read(expected, gate, plan) }
        catch FreeglideError.staleTarget where binding == expected && gate.left > .milliseconds(500) {
            return try read(expected, gate, plan)
        }
    }

    func snapshot(_ binding: WindowBinding, _ gate: AXDeadline,
                  purpose: ReadPlan.Purpose = .window) throws -> ScreenSnapshot {
        drop()
        let plan = ReadPlan(purpose: purpose)
        let start = ContinuousClock.now
        var observation = try readAgain(binding, gate, plan)
        if settled != observation.front.window {
            settled = observation.front.window
            let took = start.duration(to: .now)
            // WebKit and Chromium build their tree after the first question about it. Ask the
            // empty areas alone, and read the window again only when one of them has filled.
            for _ in 0..<2 {
                let empty = observation.unbuilt
                guard !empty.isEmpty, gate.left > took + .milliseconds(250) else { break }
                Thread.sleep(forTimeInterval: 0.1)
                let pid = observation.front.process.pid
                guard empty.contains(where: { (try? transport.visit($0, pid: pid).children?.isEmpty) == false })
                else { continue }
                observation = try readAgain(binding, gate, plan)
            }
        }
        let fresh = Record(observation, binding: binding)
        record = fresh
        expiry = .now + lifetime
        return fresh.screen
    }

    /// Read again what the action depends on. The whole window is read again when the
    /// last complete reading has aged, when the action is serious, or when asked to.
    func recheck(_ current: inout Record, _ action: Action, _ gate: AXDeadline,
                 whole: Bool = false) throws -> Observation {
        // Opening another app depends on nothing in this window.
        if case .openApp = action { return try read(current.screen.binding, gate, ReadPlan(purpose: .identity)) }
        let phase: Observation.Phase
        switch action {
        case .scroll: phase = .scrolling
        case .write where !current.progress.isEmpty: phase = .typing
        default: phase = .resting
        }
        let limit = phase == .resting ? Self.fresh : Self.freshWhileMoving
        var plan = current.before.plan
        let full = whole || current.before.seal != nil || current.latest.readAt + limit < .now
        if !full { plan.scope = current.before.dependencies(of: current.target, also: current.selectedObject) }
        if whole { plan = plan.thorough }
        let live = try read(current.screen.binding, gate, plan)
        try live.confirm(current.before, target: current.target, phase: phase)
        if full {
            // The name must still lead to this control, and only to this one.
            guard try Record(live, binding: current.screen.binding).resolve(action) == current.target else {
                throw FreeglideError.staleTarget
            }
            current.latest = live
        }
        return live
    }

    func prepare(_ step: PlanStep, _ snapshot: ScreenSnapshot, _ gate: AXDeadline) throws -> PreparedAction {
        guard var current = record, current.screen == snapshot, current.proposal == nil,
              let expiry, .now < expiry else { throw FreeglideError.staleTarget }
        let ref = try current.resolve(step.action)
        current.target = ref
        let target = ref.flatMap { current.aliases[$0] }.flatMap { id in snapshot.elements.first { $0.id == id } }
        guard ref == nil || target != nil else { throw FreeglideError.staleTarget }
        let serious = isSerious(step.action, target: target, app: snapshot.binding.bundleID)
        let live = try recheck(&current, step.action, gate, whole: serious)
        if step.expected == .windowClosed {
            guard live.front.hasWindow,
                  try transport.containsWindow(live.front.window, of: live.front.process) else {
                throw FreeglideError.staleTarget
            }
        }
        if case .selected(let desired) = step.expected {
            // Sending an already satisfied toggle would undo the requested state.
            guard let selected = target?.isSelected, selected != desired else { throw FreeglideError.invalidPlan }
        }
        let details = try consequence(for: step, target: target, live: live, gate: gate)
        current.selectedObject = details?.object
        let proposal = PreparedAction(step: step, snapshot: snapshot, target: target, consequence: details?.value)
        current.proposal = proposal
        current.progress = ""
        current.baseline = nil
        if case .write = step.action {
            let text = try contents(current, live, gate)
            _ = try text.inserting("")
            current.baseline = text
        } else if case .shortcut(.undo) = step.action, target?.role == .textField || target?.role == .textArea {
            current.baseline = try contents(current, live, gate)
        }
        if details == nil, step.expected == .activationObserved, ref != nil { current.texts = tokens(current.before) }
        try gate.check()
        record = current
        // The card is shown from now on, and lives for a shorter time than these references.
        self.expiry = .now + lifetime
        return proposal
    }

    func tokens(_ observation: Observation) -> [AXHandle: Int] {
        var result: [AXHandle: Int] = [:]
        for ref in observation.texts {
            guard let facts = observation.nodes[ref]?.facts else { continue }
            result[ref] = try? transport.textToken(ref, facts: facts)
        }
        return result
    }

    func pinned(_ proposal: PreparedAction) throws -> Record {
        guard let record, record.proposal == proposal, let expiry, .now < expiry else { throw FreeglideError.staleTarget }
        return record
    }

    func contents(_ current: Record, _ live: Observation, _ gate: AXDeadline) throws -> FieldContents {
        try gate.check()
        guard let ref = current.target, let node = live.nodes[ref], node.facts.isField,
              !node.protected, !live.restricted else { throw FreeglideError.protectedField }
        guard let old = current.before.nodes[ref], node.alike(old), node.enabled, live.front.focus == ref
        else { throw FreeglideError.staleTarget }
        let facts = try transport.facts(ref, pid: live.front.process.pid)
        guard !facts.protected, facts.isField else { throw FreeglideError.protectedField }
        guard facts.role == node.facts.role, facts.subrole == node.facts.subrole, facts.enabled == node.facts.enabled,
              facts.identifier == node.facts.identifier, !facts.hidden, facts.frame?.usable == true
        else { throw FreeglideError.staleTarget }
        try gate.check()
        let value = try transport.contents(ref, facts: facts)
        let front = try transport.front()
        guard value.value.utf16.count <= 65_536, value.selection.location != NSNotFound,
              value.selection.location >= 0, value.selection.length >= 0,
              value.selection.location <= value.value.utf16.count,
              value.selection.length <= value.value.utf16.count - value.selection.location,
              front == live.front else { throw FreeglideError.staleTarget }
        return value
    }

    func validate(_ proposal: PreparedAction, _ point: CGPoint?, _ gate: AXDeadline) throws {
        var current = try pinned(proposal)
        let live = try recheck(&current, proposal.step.action, gate, whole: proposal.consequence != nil)
        if let baseline = current.baseline {
            let expected = current.progress.isEmpty ? baseline : try baseline.inserting(current.progress)
            guard try contents(current, live, gate) == expected else { throw FreeglideError.staleTarget }
        }
        if let point {
            guard let ref = current.target, let frame = proposal.target?.frame,
                  point.x.isFinite, point.y.isFinite, frame.contains(point) else { throw FreeglideError.staleTarget }
            let hit = try transport.hit(point, pid: live.front.process.pid)
            guard try reaches(ref, from: hit, proposal.step.action, live, gate) else { throw FreeglideError.staleTarget }
        }
        try gate.check()
        // Recheck the target *after* the point lookup or any slow siblings.
        if let ref = current.target, let node = live.nodes[ref] {
            var facts = try transport.facts(ref, pid: live.front.process.pid)
            if node.inClosedMenu { facts.frame = node.facts.frame }
            let inDialog = !live.dialogs.isEmpty
            guard facts == node.facts, !facts.protected,
                  try node.label == transport.label(ref, facts: facts, dialog: inDialog)
            else { throw FreeglideError.staleTarget }
            if node.role == .checkbox || node.role == .tab {
                guard try transport.number(ref, facts: facts) == node.number else { throw FreeglideError.staleTarget }
            }
        }
        if let expected = proposal.consequence {
            let fresh = try consequence(for: proposal.step, target: proposal.target, live: live, gate: gate)
            guard fresh?.value == expected, fresh?.object == current.selectedObject else {
                throw FreeglideError.staleTarget
            }
        }
        let front = try transport.front()
        guard sameWindow(front, proposal.snapshot.binding),
              front.focus == live.front.focus || live.focus == nil else { throw FreeglideError.staleTarget }
        try gate.check()
        _ = try pinned(proposal)
        record = current
    }

    /// The lookup answers with the innermost element, such as the text on a button or a
    /// row in a list. That is inside the target as long as nothing in between takes the event.
    private func reaches(_ target: AXHandle, from hit: AXHandle, _ action: Action,
                         _ live: Observation, _ gate: AXDeadline) throws -> Bool {
        let scrolling: Bool
        if case .scroll = action { scrolling = true } else { scrolling = false }
        var current = hit
        var seen = Set<AXHandle>()
        while current != target {
            try gate.check()
            guard current != live.front.window, seen.insert(current).inserted, seen.count <= TreeReader.maxDepth
            else { return false }
            // Also proves that it belongs to the same process. Another app in front ends here.
            let facts = try transport.facts(current, pid: live.front.process.pid)
            if scrolling {
                // The wheel would move this inner area instead.
                if facts.role == "AXScrollArea" || facts.isDialog { return false }
            } else if facts.normalizedRole(inTabGroup: false) != .other || facts.protected || facts.isDialog {
                return false
            }
            guard let parent = try live.nodes[current]?.parent ?? transport.parent(current) else { return false }
            current = parent
        }
        return true
    }

    func perform(_ permit: ExecutionPermit, _ gate: AXDeadline) throws -> PressResult {
        guard !permit.stop.isStopped else { throw FreeglideError.cancelled }
        guard permit.dispatchNS == nil else { throw FreeglideError.approvalDenied }
        let action: NativeAction
        switch permit.proposal.step.action {
        case .focus: action = .focus
        case .press, .menu: action = .press
        default: throw FreeglideError.unsupported
        }
        guard let ref = try pinned(permit.proposal).target, let expiry else { throw FreeglideError.staleTarget }
        let supported = try transport.supports(action, on: ref)
        // Labels that changed on their own since the plan was made say nothing about the press.
        if let current = record, !current.texts.isEmpty {
            let now = tokens(current.before)
            record?.texts = current.texts.filter { now[$0.key] == $0.value }
        }
        try validate(permit.proposal, nil, gate)
        guard !permit.stop.isStopped else { throw FreeglideError.cancelled }
        guard supported else { return .unsupportedBeforeDispatch }
        let code = try transport.send(action, to: ref) {
            try gate.begin(permit, expires: expiry)
        }
        if code == 0 {
            record?.delivered = true
            return .result(.sent)
        }
        // An app that opens a dialog inside the press answers too late. The press is never
        // repeated. It counts as sent only when the window itself shows that it arrived.
        if code == Self.cannotComplete, permit.proposal.consequence == nil,
           (try? arrived(permit.proposal, ref, gate)) == true {
            record?.delivered = true
            return .result(.sent)
        }
        return .result(.uncertain(axCode: code))
    }

    private static let cannotComplete: Int32 = -25204

    private func arrived(_ proposal: PreparedAction, _ ref: AXHandle, _ gate: AXDeadline) throws -> Bool {
        let current = try pinned(proposal)
        for _ in 0..<4 {
            let front = try transport.front()
            guard front.process == current.before.front.process else { return false }
            if case .focus = proposal.step.action {
                if front.focus == ref, current.before.front.focus != ref { return true }
            } else if front.hasWindow, front.window != current.before.front.window {
                return true
            } else {
                let live = try Observation(front: front, transport: transport, gate: gate,
                                           plan: .verification(current.before.plan.purpose))
                if live.answered(since: current.latest, pressed: ref) { return true }
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        return false
    }
}
