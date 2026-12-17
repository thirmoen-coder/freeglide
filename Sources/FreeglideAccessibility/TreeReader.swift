import CoreGraphics
import Foundation
import FreeglideCore

/// How much of the window one reading covers.
struct ReadPlan {
    enum Purpose: Equatable {
        /// Everything in the window, plus the menus that are open.
        case window
        /// Only the identity of the app in front. For commands that leave it.
        case identity
        /// The window and one path in the menu bar, without opening the menu.
        case menu([String])
    }

    var purpose = Purpose.window
    /// When set, read only these elements, the window's own children and all of any dialog.
    var scope: Set<AXHandle>?
    /// Time for what the user can see, and for the parts scrolled out of view.
    var visible = Duration.milliseconds(900)
    var rest = Duration.milliseconds(350)

    /// Verification is polled, so each reading must leave room for the next one.
    static func verification(_ purpose: Purpose) -> ReadPlan {
        ReadPlan(purpose: purpose, visible: .milliseconds(500), rest: .milliseconds(200))
    }

    /// For sending, deleting and paying, where what is out of view matters as well.
    var thorough: ReadPlan {
        var plan = self
        plan.visible = .seconds(1)
        plan.rest = .seconds(1)
        return plan
    }
}

/// Counts only. Never text from the screen.
package struct ReadStatistics: Equatable, Sendable {
    package internal(set) var elements = 0
    package internal(set) var depth = 0
    package internal(set) var unusableFrames = 0
    package internal(set) var failed = 0
    package internal(set) var timeouts = 0
    package internal(set) var foreign = 0
    package internal(set) var duplicates = 0
    package internal(set) var unread = 0
    package internal(set) var unreadRows = 0
    package internal(set) var protected = 0
    package internal(set) var offscreen = 0
}

/// Reads a live window, most important part first: the focused area and any dialog,
/// then what is visible, then the rest. One bad element never rejects the window.
/// It is skipped and counted, and can never be a target.
struct TreeReader {
    static let maxElements = 4_000
    static let maxDepth = 100
    private static let maxLabel = 1_024
    private static let maxTimeouts = 4
    /// What is inside the first elements of a long list comes before the rest of the list.
    private static let portion = 64
    private static let windowRoles: Set<String> = ["AXWindow", "AXSheet", "AXDialog"]
    // These float above the window and are not clipped by it.
    private static let floating: Set<String> = ["AXPopover", "AXSheet", "AXDialog", "AXMenu", "AXDrawer"]
    private static let menuRoles: Set<String> = ["AXMenu", "AXMenuItem", "AXMenuBarItem"]

    private struct Visit {
        let ref: AXHandle
        var parent: AXHandle?
        var depth = 0
        var clip: CGRect?
        /// The frame of the title in the menu bar. Set only while following a closed menu.
        var closedMenu: CGRect?
    }

    private let front: AXFront
    private let transport: any AXTransport
    private let gate: AXDeadline
    private let plan: ReadPlan
    private let start = ContinuousClock.now

    private(set) var nodes: [AXHandle: Node] = [:]
    private(set) var stats = ReadStatistics()
    private(set) var restricted = false
    private(set) var hiddenSelectionOrField = false
    /// Something that can be seen was not read. Uniqueness is then unproven.
    private(set) var incomplete = false
    /// Anything at all was not read, so nothing can be said about what is missing.
    private(set) var unsure = false
    private(set) var hasWindow = true

    private var links: [AXHandle: [AXHandle]] = [:]
    private var visited = Set<AXHandle>()
    private var queues: [[Visit]] = [[], [], []]
    private var heads = [0, 0, 0]
    private var tails: [ArraySlice<Visit>] = []
    private var quiet = Set<AXHandle>()
    private var chain = Set<AXHandle>()
    private var roots: [AXHandle] = []

    init(front: AXFront, transport: any AXTransport, gate: AXDeadline, plan: ReadPlan) {
        self.front = front
        self.transport = transport
        self.gate = gate
        self.plan = plan
    }

    mutating func run() throws {
        chain = try focusChain()
        roots = [front.window]
        try read(Visit(ref: front.window), tier: 0)
        guard let root = nodes[front.window] else {
            if !restricted { throw FreeglideError.staleTarget }
            return
        }
        // Finder answers with the desktop when it has no window. Nothing there is a target.
        guard Self.windowRoles.contains(root.facts.role) else {
            hasWindow = false
            nodes = [:]
            links = [:]
            return
        }
        guard root.facts.frame != nil else { throw FreeglideError.staleTarget }
        if let bar = front.menuBar { try enqueueMenus(bar) }
        try drain()
        if !restricted {
            try readDefaults()
            try checkFocus()
        }
        stats.protected = nodes.values.count { $0.protected }
        stats.offscreen = nodes.values.count { !$0.visible }
    }

    /// The parents of the focused element, so that it is read even in a huge window.
    private func focusChain() throws -> Set<AXHandle> {
        var result = Set<AXHandle>()
        var current = front.focus
        while let ref = current, result.count < Self.maxDepth, result.insert(ref).inserted, ref != front.window {
            try gate.check()
            current = try? transport.parent(ref)
        }
        return result
    }

    private mutating func enqueueMenus(_ bar: AXHandle) throws {
        if case .menu = plan.purpose {
            roots.append(bar)
            let frame = nodes[front.window]?.facts.frame ?? .zero
            queues[0].append(Visit(ref: bar, closedMenu: frame))
        } else if plan.scope == nil || plan.scope?.contains(bar) == true {
            // Reading the bar is only useful while one of its menus is open.
            let open = try attempt { try $0.openMenus(bar) } ?? []
            roots += open
            for ref in open { queues[1].append(Visit(ref: ref)) }
        }
    }

    private mutating func drain() throws {
        while !restricted, let tier = queues.indices.first(where: {
            heads[$0] < queues[$0].count || ($0 == 1 && !tails.isEmpty)
        }) {
            if heads[tier] == queues[tier].count {
                let list = tails.removeFirst()
                queues[tier] += list.prefix(Self.portion)
                if list.count > Self.portion { tails.append(list.dropFirst(Self.portion)) }
            }
            let elapsed = start.duration(to: .now)
            if elapsed > (tier == 2 ? plan.rest : plan.visible) || stats.elements >= Self.maxElements { break }
            let next = queues[tier][heads[tier]]
            heads[tier] += 1
            try read(next, tier: tier)
        }
        guard !restricted else { return }
        for list in tails { queues[1] += list }
        for tier in queues.indices {
            for visit in queues[tier][heads[tier]...] where !visited.contains(visit.ref) {
                if quiet.contains(visit.ref) { stats.unreadRows += 1 } else { missed(tier) }
            }
        }
    }

    private mutating func missed(_ tier: Int) {
        stats.unread += 1
        unsure = true
        if tier < 2 { incomplete = true }
    }

    /// An app that was asleep or busy answers late once, so a slow question is asked again.
    private mutating func ask<T>(_ body: (any AXTransport) throws -> T) throws -> T {
        do { return try body(transport) }
        catch FreeglideError.timeout {
            try gate.check()
            stats.timeouts += 1
            guard stats.timeouts <= Self.maxTimeouts else { throw FreeglideError.timeout }
            return try body(transport)
        }
    }

    /// Nil when this one question failed.
    private mutating func attempt<T>(_ body: (any AXTransport) throws -> T?) throws -> T? {
        do { return try ask(body) }
        catch let error as FreeglideError {
            try tolerate(error)
            return nil
        }
    }

    /// A stop or a missing permission ends the reading, and so does an app that has
    /// stopped answering. Everything else concerns one element only.
    private mutating func tolerate(_ error: FreeglideError) throws {
        switch error {
        case .permissionDenied, .cancelled: throw error
        case .timeout:
            try gate.check()
            stats.timeouts += 1
            if stats.timeouts > Self.maxTimeouts { throw error }
        default: break
        }
        stats.failed += 1
    }

    private mutating func read(_ visit: Visit, tier: Int) throws {
        try gate.check()
        let ref = visit.ref
        guard visited.insert(ref).inserted else {
            stats.duplicates += 1 // A table lists the same cell in its row and its column.
            return
        }
        let parent = visit.parent.flatMap { nodes[$0] }
        let inParentDialog = parent?.inDialog ?? false
        let item: AXVisit
        let pid = front.process.pid
        do { item = try ask { try $0.visit(ref, pid: pid) } }
        catch let error as FreeglideError {
            if ref == front.window { throw error }
            try tolerate(error)
            if error == .unsupported { stats.foreign += 1 }
            // A dialog must be read in full, or its warning may be what is missing.
            if inParentDialog { restricted = true }
            // An element that is gone is simply gone. Anything else is unknown content.
            if error != .staleTarget { missed(tier) }
            return
        }
        stats.elements += 1
        stats.depth = max(stats.depth, visit.depth)
        var facts = item.facts
        if facts.hidden {
            if facts.isField || facts.protected || facts.selected == true { hiddenSelectionOrField = true }
            return
        }
        if facts.subrole == "AXSystemDialog" {
            restricted = true
            return
        }
        if let frame = facts.frame, !frame.usable {
            if frame != .zero { stats.unusableFrames += 1 }
            facts.frame = nil // A divider or an empty group. Its children may still be fine.
        }
        var inClosedMenu = false
        if Self.menuRoles.contains(facts.role), facts.frame == nil {
            // A closed menu. Never a target unless the command names the path to it.
            guard let title = visit.closedMenu else { return }
            facts.frame = title
            inClosedMenu = true
        }
        let visible: Bool
        if let frame = facts.frame {
            visible = Self.floating.contains(facts.role) || visit.clip?.intersects(frame) != false
        } else {
            visible = parent?.visible ?? true
        }
        var role = facts.normalizedRole(inTabGroup: parent?.inTabs ?? false)
        let inDialog = inParentDialog || facts.isDialog
        var masked = facts.protected

        var raw = ""
        if !masked, needsLabel(facts, role: role, inDialog: inDialog) {
            let failures = stats.failed
            raw = try attempt { try $0.label(ref, facts: facts, dialog: inDialog) } ?? ""
            let unreadable = stats.failed > failures || raw.utf8.count > Self.maxLabel
            if unreadable {
                // No name means no target, and the screen is no longer fully known.
                if raw.isEmpty { missed(tier) } else { raw = "" }
                if facts.isField { masked = true } else { role = .other }
                if inDialog || ref == front.window { restricted = true }
            }
        }
        let sensitive = Restrictions.sensitive(raw)
        masked = masked || (facts.isField && sensitive)
        // A protected sibling is never a target or a source of text. Its mere
        // presence doesn't turn an unrelated control into a password field.
        if (masked || sensitive) && (inDialog || ref == front.window || (ref == front.focus && !facts.isPlainCombo)) {
            restricted = true
        }
        if inDialog, facts.role == "AXStaticText", Matching.key(raw).isEmpty { restricted = true }

        let label = masked ? "" : raw
        if let path = closedPath(visit, facts: facts, label: label, parent: parent) {
            guard path else { return }
        }
        var number: Double?
        var selected = masked ? nil : facts.selected
        if !masked, role == .checkbox || role == .tab || facts.role == "AXScrollBar" || facts.isZoomControl {
            number = try attempt { try $0.number(ref, facts: facts) }.flatMap { $0.isFinite ? $0 : nil }
            if role == .checkbox || role == .tab, let number {
                selected = number == 0 ? false : number == 1 ? true : nil
            }
        }
        let document = !masked && (facts.role == "AXWindow" || facts.role == "AXWebArea")
            ? try attempt { try $0.documentToken(ref, facts: facts) } : nil
        let path: [String]
        switch facts.role {
        case "AXMenuBarItem", "AXMenuButton", "AXPopUpButton": path = [label]
        case "AXMenuItem" where parent?.path.isEmpty == false && parent?.facts.role == "AXMenu":
            path = (parent?.path ?? []) + [label]
        case "AXMenu": path = parent?.path ?? []
        default: path = []
        }
        let enabled = (facts.enabled ?? (role == .other || role == .scrollArea || role == .list))
            && (parent?.enabled ?? true)
        nodes[ref] = Node(facts: facts, parent: visit.parent, role: role, label: label, protected: masked,
                          enabled: enabled, selected: selected, number: number, document: document, path: path,
                          visible: visible, inDialog: inDialog,
                          inTabs: parent?.inTabs == true || facts.role == "AXTabGroup", sensitive: sensitive,
                          inClosedMenu: inClosedMenu)
        // Children of text inputs can expose their entire contents as static text.
        guard !restricted, !masked, !facts.isField else { return }
        guard let children = item.children else {
            stats.failed += 1
            if inDialog { restricted = true }
            missed(tier)
            return
        }
        try enqueue(children, of: visit, facts: facts, visible: visible, inDialog: inDialog)
    }

    private func needsLabel(_ facts: AXFacts, role: ElementRole, inDialog: Bool) -> Bool {
        let selection = ["com.apple.Notes", "com.apple.finder"].contains(front.process.bundleID)
            && facts.selected == true && ["AXRow", "AXCell", "AXIcon"].contains(facts.role)
        return selection || role != .other || facts.role == "AXMenuBarItem" || facts.isDialog
            || facts.role == "AXWindow" || (inDialog && facts.role == "AXStaticText")
    }

    /// Nil outside a closed menu. Otherwise whether this item is on the requested path.
    private func closedPath(_ visit: Visit, facts: AXFacts, label: String, parent: Node?) -> Bool? {
        guard visit.closedMenu != nil, case .menu(let wanted) = plan.purpose,
              ["AXMenuBarItem", "AXMenuItem"].contains(facts.role) else { return nil }
        let level = parent?.path.count ?? 0
        return level < wanted.count && Matching.key(label) == Matching.key(wanted[level])
    }

    private mutating func enqueue(_ children: [AXHandle], of visit: Visit, facts: AXFacts,
                                  visible: Bool, inDialog: Bool) throws {
        guard !children.isEmpty else { return }
        let ref = visit.ref
        links[ref] = children
        var clip = visit.clip
        if let frame = facts.frame {
            if facts.role == "AXMenu" {
                clip = nil
            } else if Self.floating.contains(facts.role) || ref == front.window {
                clip = frame
            } else if facts.role == "AXScrollArea" {
                clip = clip.map { $0.intersection(frame) } ?? frame
            }
        }
        var offscreenRows = Set<AXHandle>()
        if ["AXOutline", "AXTable", "AXList"].contains(facts.role), children.count > 12, plan.scope == nil,
           let rows = try attempt({ try $0.rows(ref) }) {
            offscreenRows = Set(rows.all).subtracting(rows.visible).subtracting(rows.selected)
            quiet.formUnion(offscreenRows)
        }
        let closed = visit.closedMenu.map { facts.role == "AXMenuBarItem" ? facts.frame ?? $0 : $0 }
        var list: [Visit] = []
        for child in children {
            if let scope = plan.scope, !inDialog, ref != front.window, closed == nil, !scope.contains(child) { continue }
            let tier = inDialog || closed != nil || (chain.contains(ref) && chain.contains(child)) ? 0
                : visible && !offscreenRows.contains(child) ? 1 : 2
            let next = Visit(ref: child, parent: ref, depth: visit.depth + 1, clip: clip, closedMenu: closed)
            if next.depth > Self.maxDepth || queues[tier].count >= 8 * Self.maxElements {
                missed(tier)
            } else if tier == 1 {
                list.append(next)
            } else {
                queues[tier].append(next)
            }
        }
        queues[1] += list.prefix(Self.portion)
        if list.count > Self.portion { tails.append(list.dropFirst(Self.portion)) }
    }

    /// Enter activates the default button, so its name is needed even when it was not reached.
    private mutating func readDefaults() throws {
        for ref in nodes.values.compactMap(\.facts.defaultButton) where nodes[ref] == nil && !restricted {
            try read(Visit(ref: ref, parent: front.window, depth: 1), tier: 1)
        }
    }

    /// Calculator and some web views report a focus outside their own tree. The rest
    /// of the window still works, but keys and text need a known focus. A password
    /// field keeps the whole window closed even when it is hidden in that way.
    private mutating func checkFocus() throws {
        guard let focus = front.focus, nodes[focus] == nil else { return }
        let pid = front.process.pid
        if let facts = try attempt({ try $0.facts(focus, pid: pid) }), facts.protected, !facts.isPlainCombo {
            restricted = true
        }
    }

    /// Elements in document order, independent of the order they were read in.
    func order() -> [AXHandle] {
        var result: [AXHandle] = []
        result.reserveCapacity(nodes.count)
        var seen = Set<AXHandle>()
        var stack = Array(roots.reversed())
        while let ref = stack.popLast() {
            guard nodes[ref] != nil, seen.insert(ref).inserted else { continue }
            result.append(ref)
            for child in (links[ref] ?? []).reversed() where nodes[child]?.parent == ref { stack.append(child) }
        }
        return result
    }
}
