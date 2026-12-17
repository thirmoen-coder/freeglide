import Foundation
import FreeglideCore

/// A live window is never completely still: clocks tick, advertisements change and
/// chats receive messages. Only what the action depends on must be the same.
extension Observation {
    enum Phase { case resting, typing, scrolling }

    /// Everything that decides what the action does and how risky it is.
    func dependencies(of target: AXHandle?, also object: AXHandle? = nil) -> Set<AXHandle> {
        var result = Set<AXHandle>()
        for ref in [target, focus, object].compactMap({ $0 }) + defaults + dialogs {
            result.formUnion(path(to: ref))
        }
        if let target, let facts = nodes[target]?.facts {
            for bar in [facts.vertical, facts.horizontal].compactMap({ $0 }) { result.formUnion(path(to: bar)) }
        }
        return result
    }

    /// Throws `staleTarget` when a dependency changed, also when this is a partial reading.
    func confirm(_ before: Observation, target: AXHandle?, phase: Phase) throws {
        guard !restricted else { throw FreeglideError.restricted }
        guard seal == before.seal, front.process == before.front.process, front.window == before.front.window,
              focus == before.focus,
              dialogs == before.dialogs, defaults == before.defaults, warnings == before.warnings
        else { throw FreeglideError.staleTarget }
        guard seal == nil else { return }
        guard let root = nodes[front.window], let oldRoot = before.nodes[front.window],
              root.facts.role == oldRoot.facts.role, root.facts.frame == oldRoot.facts.frame,
              root.facts.modal == oldRoot.facts.modal, root.facts.subrole == oldRoot.facts.subrole
        else { throw FreeglideError.staleTarget }
        // The first letter makes a document "edited", in the title and on disk. The
        // field and its full contents are compared instead.
        if phase != .typing {
            guard Self.title(root.label) == Self.title(oldRoot.label), root.document == oldRoot.document
            else { throw FreeglideError.staleTarget }
        }
        // A new password field or a new sign of BankID can raise the risk of the action.
        if nodes.values.contains(where: \.protected), !before.nodes.values.contains(where: \.protected) {
            throw FreeglideError.staleTarget
        }
        if nodes.values.contains(where: \.sensitive), !before.nodes.values.contains(where: \.sensitive) {
            throw FreeglideError.staleTarget
        }
        for ref in defaults where ref != target {
            guard let now = nodes[ref], let old = before.nodes[ref], now.label == old.label, now.role == old.role,
                  now.protected == old.protected, phase == .typing || now.enabled == old.enabled
            else { throw FreeglideError.staleTarget }
        }
        // Clocks and advertisements do not tick boxes. A changed choice is a changed question.
        if phase == .resting, plan.scope == nil {
            for (ref, old) in before.nodes where old.visible && (old.role == .checkbox || old.role == .tab) {
                guard let now = nodes[ref] else { continue }
                guard now.selected == old.selected else { throw FreeglideError.staleTarget }
            }
        }
        if let focus, focus != target {
            guard let now = nodes[focus], let old = before.nodes[focus], now.alike(old), now.enabled == old.enabled
            else { throw FreeglideError.staleTarget }
        }
        guard let target else { return }
        guard let now = nodes[target], let old = before.nodes[target] else { throw FreeglideError.staleTarget }
        if phase == .typing {
            // A message field grows while it is filled.
            guard now.alike(old), now.enabled, now.facts.frame != nil else { throw FreeglideError.staleTarget }
        } else {
            guard now == old else { throw FreeglideError.staleTarget }
        }
        let path = path(to: target), oldPath = before.path(to: target)
        guard path == oldPath else { throw FreeglideError.staleTarget }
        for ref in path.dropFirst() where ref != front.window {
            guard let now = nodes[ref], let old = before.nodes[ref], now.alike(old), now.enabled == old.enabled,
                  now.document == old.document else { throw FreeglideError.staleTarget }
        }
    }

    /// A browser or chat counts unread messages in front of the title: «(3) Innboks».
    static func title(_ label: String) -> String {
        label.replacing(/^\([0-9]{1,4}\+?\)\s*/, with: "")
    }

    /// A press was received and the window answered. New or missing controls, another page,
    /// title or dialog count. Text in labels, frames and focus alone do not.
    func answered(since before: Observation, pressed target: AXHandle) -> Bool {
        guard seal == nil, before.seal == nil, front.process == before.front.process else { return false }
        if dialogs != before.dialogs { return true }
        if let now = nodes[target], let old = before.nodes[target], now.alike(old),
           now.selected != old.selected || now.facts.expanded != old.facts.expanded || now.enabled != old.enabled {
            return true
        }
        let root = nodes[front.window], old = before.nodes[before.front.window]
        if Self.title(root?.label ?? "") != Self.title(old?.label ?? "") { return true }
        if root?.document != old?.document { return true }
        let pages = documents, oldPages = before.documents
        if pages != oldPages, !pages.isEmpty, !oldPages.isEmpty { return true }
        guard !incomplete, !before.incomplete else { return false }
        return controls != before.controls
    }

    private var documents: Set<Int> {
        Set(nodes.values.lazy.filter { $0.facts.role == "AXWebArea" && $0.visible }.compactMap(\.document))
    }

    private struct Control: Hashable {
        let role: ElementRole
        let label: String
        let enabled: Bool
        let selected: Bool?
        let expanded: Bool?
    }

    private var controls: [Control: Int] {
        var result: [Control: Int] = [:]
        for node in nodes.values where node.visible && !node.protected {
            guard ![.other, .menuItem, .scrollArea, .list].contains(node.role) else { continue }
            // A counter or a clock on a button is not an answer.
            let label = Matching.key(node.label).replacing(/[0-9]+/, with: "#")
            result[Control(role: node.role, label: label, enabled: node.enabled, selected: node.selected,
                           expanded: node.facts.expanded), default: 0] += 1
        }
        return result
    }

    /// Plain labels that can be seen, such as the display of a calculator.
    var texts: [AXHandle] {
        Array(order.lazy.filter { ref in
            guard let node = nodes[ref] else { return false }
            return node.facts.role == "AXStaticText" && node.visible && !node.inDialog && !node.protected
        }.prefix(48))
    }
}

extension Node {
    /// The same control, whatever its size, position and state.
    func alike(_ other: Node) -> Bool {
        role == other.role && facts.role == other.facts.role && facts.subrole == other.facts.subrole
            && label == other.label && facts.identifier == other.facts.identifier && parent == other.parent
            && protected == other.protected
    }
}
