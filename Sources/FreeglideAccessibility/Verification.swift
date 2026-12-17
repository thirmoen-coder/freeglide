import Foundation
import FreeglideCore

extension Session {
    /// Only the expected prefix and a verdict cross the service boundary. A
    /// replacement is relative to the original selection, never the last chunk.
    func insertion(_ proposal: PreparedAction, prefix: String, final: Bool, gate: AXDeadline) throws -> Verification {
        var current = try pinned(proposal)
        guard case .write(let text, _) = proposal.step.action, let baseline = current.baseline,
              !prefix.isEmpty, text.hasPrefix(prefix), prefix.hasPrefix(current.progress),
              final || prefix != current.progress else { return .failed(.verificationFailed) }
        let expected = try baseline.inserting(prefix)
        let live: Observation
        do {
            // Text has been sent, so the window may already differ in the ways typing does.
            var typed = current
            typed.progress = prefix
            live = try recheck(&typed, proposal.step.action, gate)
            current.latest = typed.latest
        } catch FreeglideError.staleTarget { return .failed(.staleTarget) }
        let value = try contents(current, live, gate)
        guard value == expected, value.value != baseline.value else {
            let previous = current.progress.isEmpty ? baseline : try baseline.inserting(current.progress)
            if value == previous { return .unknown }
            // A web view can show the first letters of a chunk before the rest.
            let started = (current.progress.count + 1)..<max(current.progress.count + 1, prefix.count)
            let partial = try started.contains { try value == baseline.inserting(String(prefix.prefix($0))) }
            return partial ? .unknown : .failed(.verificationFailed)
        }
        try gate.check()
        current.progress = prefix
        record = current
        return .confirmed
    }

    func verify(_ proposal: PreparedAction, _ gate: AXDeadline) throws -> Verification {
        let current = try pinned(proposal)
        let before = current.before
        let action = proposal.step.action
        let condition = proposal.step.expected
        switch condition {
        case .frontmost(let bundle):
            guard case .openApp(let requested) = action, requested == bundle else { return .failed(.invalidPlan) }
            return try opened(bundle, before: before.front)
        case .windowClosed:
            // A different foreground window alone cannot prove closure.
            return try transport.containsWindow(before.front.window, of: before.front.process) ? .unknown : .confirmed
        case .textInserted:
            guard case .write(let text, _) = action else { return .failed(.invalidPlan) }
            return try insertion(proposal, prefix: text, final: true, gate: gate)
        default: break
        }
        guard let ref = current.target, let old = before.nodes[ref] else { return .failed(.noMatch) }
        let accepted = current.delivered && proposal.consequence == nil
        if accepted, condition == .activationObserved {
            // The press opened another window in the same app.
            let front = try transport.front()
            if front.process == before.front.process, front.hasWindow, front.window != before.front.window {
                return .confirmed
            }
        }
        var plan = ReadPlan.verification(before.plan.purpose)
        if Self.local(condition, action) { plan.scope = before.dependencies(of: ref) }
        let live = try read(current.screen.binding, gate, plan)
        guard !live.restricted else { return .failed(.restricted) }
        let now = live.nodes[ref]
        let same = now?.alike(old) == true
        switch condition {
        case .focused:
            if action == .shortcut(.tab) {
                guard let next = live.focus, next != ref,
                      let destination = live.nodes[next], destination.role != .other,
                      destination.enabled, !destination.protected,
                      destination == before.nodes[next], before.dialogs == live.dialogs,
                      before.warnings == live.warnings else { return .unknown }
                return .confirmed
            }
            guard same, before.front.focus != ref, live.front.focus == ref else { return .unknown }
            return .confirmed
        case .selected(let choice):
            guard same, let initial = old.selected, let observed = now?.selected,
                  initial != choice else { return .unknown }
            return observed == choice ? .confirmed : .unknown
        case .activationObserved:
            if let consequence = proposal.consequence {
                switch consequence.operation {
                case .trashFile, .deleteNote:
                    guard let object = current.selectedObject, let parent = before.nodes[object]?.parent,
                          live.nodes[parent] != nil, live.nodes[object] == nil, !live.unsure,
                          before.nodes[object]?.label.isEmpty == false,
                          !live.nodes.values.contains(where: { $0.label == before.nodes[object]?.label }),
                          live.dialogs.isEmpty else { return .unknown }
                    return .confirmed
                case .sendMail, .payment:
                    // A closed draft is not a delivery receipt. Confirm only activation.
                    break
                }
            }
            if case .press = action, old.role == .button, before.dialogs.isEmpty {
                let label = Matching.key(old.label)
                if ["lagre", "save", "innstillinger", "settings"].contains(label),
                   live.dialogs.count == 1, let dialog = live.dialogs.first, before.nodes[dialog] == nil,
                   let title = live.nodes[dialog]?.label, Matching.key(title) == label { return .confirmed }
                if ["søk", "search"].contains(label), let field = live.front.focus,
                   field != before.front.focus, let item = live.nodes[field], item.role == .textField,
                   item.facts.subrole == "AXSearchField", !item.protected, item.enabled,
                   Matching.key(item.label) == label { return .confirmed }
            }
            // The app accepted the press, and the window is not the one it was sent to.
            // Nothing is claimed about the meaning, only that the press had an effect.
            if accepted, live.answered(since: current.latest, pressed: ref) || answered(current.texts) {
                return .confirmed
            }
            // Without a receipt, only a change in the control itself is evidence.
            guard same, let now, old.facts.frame == now.facts.frame else { return .unknown }
            if let a = old.selected, let b = now.selected, a != b { return .confirmed }
            if let a = old.facts.expanded, let b = now.facts.expanded, a != b { return .confirmed }
            return .unknown
        case .appeared(let query), .disappeared(let query):
            let previous = Matching.find(query, in: current.screen)
            let after = Record(live, binding: current.screen.binding)
            let fresh = Matching.find(query, in: after.screen)
            // Relabelling the same object cannot prove its creation or removal.
            switch (condition, previous, fresh) {
            case (.appeared, .missing, .unique(let element)):
                guard !before.incomplete, let id = after.aliases.first(where: { $0.value == element.id })?.key,
                      before.nodes[id] == nil else { return .unknown }
                return .confirmed
            case (.disappeared, .unique(let element), .missing):
                guard !live.incomplete, let id = current.aliases.first(where: { $0.value == element.id })?.key,
                      live.nodes[id] == nil else { return .unknown }
                return .confirmed
            default: return .unknown
            }
        case .scrolled:
            guard same, case .scroll(let direction, _) = action else { return .unknown }
            let horizontal = direction == .left || direction == .right
            let increasing = direction == .down || direction == .right
            if let axis = horizontal ? old.facts.horizontal : old.facts.vertical {
                guard axis == (horizontal ? now?.facts.horizontal : now?.facts.vertical),
                      before.within(axis, ref), live.within(axis, ref),
                      before.nodes[axis]?.facts.role == "AXScrollBar", live.nodes[axis]?.facts.role == "AXScrollBar",
                      let start = before.nodes[axis]?.number, let end = live.nodes[axis]?.number else { return .unknown }
                return moved(start, end, increasing: increasing)
            }
            return try shifted(before, within: ref, horizontal: horizontal, increasing: increasing)
        case .zoomChanged:
            guard action == .shortcut(.zoomIn) || action == .shortcut(.zoomOut),
                  let zoom = before.only({ $0.facts.isZoomControl }), zoom == live.only({ $0.facts.isZoomControl }),
                  let start = before.nodes[zoom]?.number, let end = live.nodes[zoom]?.number else { return .unknown }
            return moved(start, end, increasing: action == .shortcut(.zoomIn))
        case .tabChanged:
            guard let from = before.only({ $0.role == .tab && $0.selected == true }),
                  let to = live.only({ $0.role == .tab && $0.selected == true }), from != to,
                  before.nodes[from]?.parent == live.nodes[to]?.parent,
                  before.nodes[to]?.selected == false, live.nodes[from]?.selected == false else { return .unknown }
            if old.role == .tab, case .press = action, ref != to { return .failed(.verificationFailed) }
            return .confirmed
        case .navigationChanged:
            if let page = before.only({ $0.facts.role == "AXWebArea" }),
               page == live.only({ $0.facts.role == "AXWebArea" }),
               let a = before.nodes[page]?.document, let b = live.nodes[page]?.document, a != b {
                return .confirmed
            }
            return changedDocument(before, live) ? .confirmed : .unknown
        case .documentChanged:
            if let initial = current.baseline, action == .shortcut(.undo) {
                let text = try contents(current, live, gate)
                if text.value != initial.value { return .confirmed }
            }
            if let a = before.nodes[before.front.window]?.facts.edited,
               let b = live.nodes[live.front.window]?.facts.edited, a != b { return .confirmed }
            return changedDocument(before, live) ? .confirmed : .unknown
        case .windowClosed, .frontmost, .textInserted: return .unknown
        }
    }

    /// These conditions concern the target alone. The rest of the window is not read again.
    private static func local(_ condition: ExpectedEffect, _ action: Action) -> Bool {
        switch condition {
        case .selected, .scrolled: true
        case .focused: action != .shortcut(.tab)
        default: false
        }
    }

    /// An app that was already in front stays in front. Otherwise another process must have
    /// come forward. It is given a moment to show its window, but may not have one.
    private func opened(_ bundle: String, before: AXFront) throws -> Verification {
        let front = try transport.front()
        guard front.process.bundleID == bundle, front.process.pid > 0, front.process.launchedAt > 0
        else { return .unknown }
        if front.process != before.process {
            guard front.process.pid != before.process.pid else { return .unknown }
        }
        guard !front.hasWindow else { return .confirmed }
        guard let since = record?.windowlessSince else {
            record?.windowlessSince = .now
            return .unknown
        }
        return since + .seconds(2) < .now ? .confirmed : .unknown
    }

    private func answered(_ texts: [AXHandle: Int]) -> Bool {
        guard let current = record else { return false }
        return texts.contains { ref, token in
            guard let facts = current.before.nodes[ref]?.facts,
                  let now = try? transport.textToken(ref, facts: facts) else { return false }
            return now != token
        }
    }

    private func moved(_ start: Double, _ end: Double, increasing: Bool) -> Verification {
        if start == end { return .unknown }
        return (end > start) == increasing ? .confirmed : .failed(.verificationFailed)
    }

    /// Chromium shows no scroll bar. The contents themselves must then have moved, all the same way.
    private func shifted(_ before: Observation, within area: AXHandle, horizontal: Bool,
                         increasing: Bool) throws -> Verification {
        let samples = before.order.lazy.filter { ref in
            guard let node = before.nodes[ref], node.visible, node.facts.frame != nil, ref != area,
                  !["AXScrollBar", "AXScrollArea", "AXWebArea"].contains(node.facts.role) else { return false }
            return before.within(ref, area)
        }.prefix(400)
        // Leaves near the end of the list move with the page. Groups can be fixed in place.
        let stride = max(1, samples.count / 24)
        var forward = 0, backward = 0
        for (index, ref) in samples.enumerated() where index.isMultiple(of: stride) {
            guard let old = before.nodes[ref]?.facts.frame,
                  let now = try? transport.facts(ref, pid: before.front.process.pid).frame, now.usable,
                  abs(now.width - old.width) < 1 else { continue }
            let distance = horizontal ? old.minX - now.minX : old.minY - now.minY
            if distance > 0.5 { forward += 1 } else if distance < -0.5 { backward += 1 }
        }
        guard forward + backward > 1, forward == 0 || backward == 0 else { return .unknown }
        return (forward > 0) == increasing ? .confirmed : .failed(.verificationFailed)
    }

    private func changedDocument(_ before: Observation, _ live: Observation) -> Bool {
        guard let a = before.nodes[before.front.window]?.document,
              let b = live.nodes[live.front.window]?.document else { return false }
        return a != b
    }
}

private extension Observation {
    func only(_ predicate: (Node) -> Bool) -> AXHandle? {
        let matches = order.filter { ref in nodes[ref].map(predicate) ?? false }
        return matches.count == 1 ? matches.first : nil
    }
}
