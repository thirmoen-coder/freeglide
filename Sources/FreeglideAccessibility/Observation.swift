import Foundation
import FreeglideCore

struct Node: Equatable {
    /// An unusable frame is stored as nil.
    let facts: AXFacts
    let parent: AXHandle?
    let role: ElementRole
    let label: String
    let protected: Bool
    let enabled: Bool
    let selected: Bool?
    let number: Double?
    let document: Int?
    let path: [String]
    let visible: Bool
    let inDialog: Bool
    let inTabs: Bool
    let sensitive: Bool
    /// Found by name in a menu that is not open. Its frame is that of the menu title.
    let inClosedMenu: Bool

    /// What is scrolled out of view still counts as a warning sign, but is never a target.
    func element(id: UUID, focused: Bool) -> ScreenElement {
        let role = visible || focused ? role : .other
        return ScreenElement(id: id, role: role, label: label, frame: facts.frame ?? .zero,
                             isEnabled: enabled, isProtected: protected, isSelected: selected,
                             menuPath: role == .menuItem ? path : [])
    }
}

enum Restrictions {
    static let applications = ["com.apple.terminal", "com.googlecode.iterm2", "com.apple.systempreferences",
                               "com.apple.securityagent", "com.apple.authorizationhost", "com.mitchellh.ghostty"]
    static let signals = ["bankid", "vipps", "nettbank", "passord", "password", "engangskode",
                          "verification code", "one-time code", "sikkerhetskode", "security code", "pin-kode"]

    static func sensitive(_ label: String) -> Bool {
        let key = Matching.key(label)
        return signals.contains { key.contains($0) }
    }

    static func offLimits(_ bundleID: String) -> Bool {
        applications.contains(bundleID.lowercased()) || sensitive(bundleID)
    }
}

/// A fresh, bounded reading of the window in front. No cached search index, values
/// or OCR fallback. Either the whole window, or only what one action depends on.
struct Observation {
    /// Nothing in front can be acted on. Opening another app is still possible.
    enum Seal: Equatable { case application, noWindow, identity }

    let front: AXFront
    let plan: ReadPlan
    let order: [AXHandle]
    let nodes: [AXHandle: Node]
    let warnings: [String]
    let restricted: Bool
    let dialogs: [AXHandle]
    let defaults: [AXHandle]
    let hiddenSelectionOrField: Bool
    let incomplete: Bool
    let unsure: Bool
    let seal: Seal?
    let stats: ReadStatistics
    let readAt: ContinuousClock.Instant

    /// The focused element, if it is part of the window that was read.
    var focus: AXHandle? { front.focus.flatMap { nodes[$0] == nil ? nil : $0 } }

    /// Nothing was read, so nothing is claimed about the window either.
    private init(sealed seal: Seal, front: AXFront, plan: ReadPlan, stats: ReadStatistics = ReadStatistics()) {
        self.init(front: front, plan: plan, unsure: true, seal: seal, stats: stats)
    }

    private init(front: AXFront, plan: ReadPlan, order: [AXHandle] = [], nodes: [AXHandle: Node] = [:],
                 warnings: [String] = [], restricted: Bool = false, dialogs: [AXHandle] = [],
                 defaults: [AXHandle] = [], hiddenSelectionOrField: Bool = false, incomplete: Bool = false,
                 unsure: Bool, seal: Seal? = nil, stats: ReadStatistics) {
        self.front = front
        self.plan = plan
        self.order = order
        self.nodes = nodes
        self.warnings = warnings
        self.restricted = restricted
        self.dialogs = dialogs
        self.defaults = defaults
        self.hiddenSelectionOrField = hiddenSelectionOrField
        self.incomplete = incomplete
        self.unsure = unsure
        self.seal = seal
        self.stats = stats
        readAt = .now
    }

    init(front: AXFront, transport: any AXTransport, gate: AXDeadline, plan: ReadPlan = ReadPlan()) throws {
        // Terminal and System Settings are never read, not even their title.
        if Restrictions.offLimits(front.process.bundleID) {
            self.init(sealed: .application, front: front, plan: plan)
            return
        }
        guard front.hasWindow else {
            self.init(sealed: .noWindow, front: front, plan: plan)
            return
        }
        if plan.purpose == .identity {
            self.init(sealed: .identity, front: front, plan: plan)
            return
        }
        var reader = TreeReader(front: front, transport: transport, gate: gate, plan: plan)
        try reader.run()
        guard reader.hasWindow else {
            self.init(sealed: .noWindow, front: front, plan: plan, stats: reader.stats)
            return
        }
        let order = reader.order()
        let nodes = reader.nodes
        var restricted = reader.restricted
        var defaults: [AXHandle] = []
        var dialogs: [AXHandle] = []
        var warnings: [String] = []
        for ref in order {
            guard let node = nodes[ref] else { continue }
            if node.facts.isDialog { dialogs.append(ref) }
            if let button = node.facts.defaultButton { defaults.append(button) }
            if node.inDialog, !node.protected, !node.facts.isField, !Matching.key(node.label).isEmpty {
                warnings.append(node.label)
            }
        }
        if !restricted {
            restricted = dialogs.contains { !Self.explains($0, order: order, nodes: nodes) }
                || dialogs.count > 1 || Set(defaults).count > 1
            for ref in defaults {
                guard let button = nodes[ref], button.role == .button, !button.protected,
                      !Matching.key(button.label).isEmpty else { restricted = true; continue }
                if button.sensitive { restricted = true }
                if !warnings.contains(button.label) { warnings.append(button.label) }
            }
            try gate.check()
            let now = try transport.front()
            let known = [front.focus, now.focus].contains { $0.map { nodes[$0] != nil } ?? false }
            guard now.process == front.process, now.window == front.window, now.hasWindow,
                  now.focus == front.focus || !known else { throw FreeglideError.staleTarget }
        }
        self.init(front: front, plan: plan, order: order, nodes: nodes, warnings: warnings, restricted: restricted,
                  dialogs: dialogs, defaults: defaults, hiddenSelectionOrField: reader.hiddenSelectionOrField,
                  incomplete: reader.incomplete, unsure: reader.unsure, stats: reader.stats)
    }

    /// A dialog must say something. A bare OK button is not enough to act on.
    private static func explains(_ dialog: AXHandle, order: [AXHandle], nodes: [AXHandle: Node]) -> Bool {
        var title = false, detail = false, any = false
        for ref in order {
            guard let node = nodes[ref], !node.protected, !node.facts.isField,
                  !Matching.key(node.label).isEmpty, within(ref, dialog, nodes) else { continue }
            any = true
            if ref == dialog { title = true }
            if node.facts.role == "AXStaticText" { detail = true }
        }
        return any && (title || detail)
    }

    private static func within(_ ref: AXHandle, _ ancestor: AXHandle, _ nodes: [AXHandle: Node]) -> Bool {
        var current: AXHandle? = ref
        while let item = current {
            if item == ancestor { return true }
            current = nodes[item]?.parent
        }
        return false
    }

    func within(_ ref: AXHandle, _ ancestor: AXHandle) -> Bool { Self.within(ref, ancestor, nodes) }

    /// The element and everything it sits in, innermost first.
    func path(to ref: AXHandle) -> [AXHandle] {
        var result: [AXHandle] = []
        var current: AXHandle? = ref
        while let item = current, let node = nodes[item] {
            result.append(item)
            current = node.parent
        }
        return result
    }

    /// Stands for content that could not be read in time. It has no name and can never
    /// be a target. Like a protected field, it makes a press in the window ask first,
    /// since a second control with the same name may be among what is missing.
    static let unreadID = UUID(uuid: (0x55, 0x4E, 0x52, 0x45, 0x41, 0x44, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    func project(_ binding: WindowBinding, aliases: [AXHandle: UUID]) -> ScreenSnapshot {
        var elements = order.compactMap { ref -> ScreenElement? in
            guard let node = nodes[ref], let id = aliases[ref],
                  node.role != .other || ref == front.focus || node.protected else { return nil }
            return node.element(id: id, focused: ref == front.focus)
        }
        if incomplete {
            elements.append(ScreenElement(id: Self.unreadID, role: .other, label: "", frame: .zero,
                                          isEnabled: false, isProtected: true))
        }
        return ScreenSnapshot(binding: binding, elements: elements,
                              focusedID: front.focus.flatMap { aliases[$0] },
                              warnings: warnings, isRestricted: restricted)
    }
}

extension Observation {
    /// Large, empty areas in a window that otherwise answers. Typical of a web view that
    /// nobody has asked about before, but also of a pane that simply has nothing to show.
    var unbuilt: [AXHandle] {
        guard seal == nil, !restricted, let window = nodes[front.window]?.facts.frame else { return [] }
        let parents = Set(nodes.values.compactMap(\.parent))
        return order.filter { ref in
            guard ref != front.window, !parents.contains(ref), let node = nodes[ref], node.visible,
                  let frame = node.facts.frame,
                  ["AXGroup", "AXScrollArea", "AXWebArea"].contains(node.facts.role) else { return false }
            return frame.width * frame.height >= window.width * window.height / 3
        }
    }
}

extension AXFacts {
    var isZoomControl: Bool {
        role == "AXSlider" && ["zoom", "zoomlevel", "zoomslider"].contains(identifier?.lowercased() ?? "")
    }
}
