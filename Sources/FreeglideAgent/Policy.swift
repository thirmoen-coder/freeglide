import Foundation
import FreeglideCore

/// Cross-check typed boundaries independently of transport, aliases and storage.
enum Policy {
    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func key(_ text: String) -> String { Candidate.key(text) }

    static func valid(_ binding: WindowBinding) -> Bool {
        binding.pid > 0 && binding.launchedAt > 0 && bundle(binding.bundleID)
    }

    static func bundle(_ id: String) -> Bool {
        id.contains(".") && id.utf8.count <= 255 && id.split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy { part in
                !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45 }
            }
    }

    private static func visible(_ text: String) -> Bool {
        text.utf8.count <= 512 && !normalized(text).isEmpty &&
        text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) &&
            !CharacterSet.newlines.contains($0) }
    }

    private static func query(_ value: ElementQuery) -> Bool {
        guard value.role != .other, (1...1000).contains(value.ordinal ?? 1) else { return false }
        return visible(value.label) || (value.label.isEmpty && value.role != nil && value.ordinal != nil)
    }

    static func kind(of step: PlanStep) throws -> ActionKind {
        switch step.expected {
        case .appeared(let q), .disappeared(let q):
            guard query(q) else { throw FreeglideError.invalidPlan }
        default: break
        }
        switch step.action {
        case .scroll(_, let count):
            guard (1...10).contains(count), step.expected == .scrolled else { throw FreeglideError.invalidPlan }
            return .scroll
        case .openApp(let id):
            guard bundle(id), step.expected == .frontmost(bundleID: id) else { throw FreeglideError.invalidPlan }
            return .openApp
        case .shortcut(let key):
            switch (key, step.expected) {
            case (.nextTab, .tabChanged), (.previousTab, .tabChanged),
                 (.back, .navigationChanged), (.forward, .navigationChanged),
                 (.zoomIn, .zoomChanged), (.zoomOut, .zoomChanged),
                 (.undo, .documentChanged), (.closeWindow, .windowClosed), (.quit, .windowClosed),
                 (.tab, .focused), (.space, .selected),
                 (.enter, .activationObserved), (.commandEnter, .activationObserved),
                 (.space, .activationObserved), (.quit, .activationObserved):
                return .shortcut
            default: throw FreeglideError.invalidPlan
            }
        case .write(let text, let field):
            guard !text.isEmpty, text.utf8.count <= 16_384, step.expected == .textInserted,
                  text.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil,
                  field.map(query) ?? true else { throw FreeglideError.invalidPlan }
            return .write
        case .focus(let q):
            guard query(q), step.expected == .focused else { throw FreeglideError.invalidPlan }
            return .focus
        case .press(let q):
            guard query(q), activation(step.expected) else { throw FreeglideError.invalidPlan }
            return .press
        case .menu(let path):
            guard (2...8).contains(path.count), path.allSatisfy(visible),
                  activation(step.expected) else { throw FreeglideError.invalidPlan }
            return .menu
        }
    }

    private static func activation(_ expected: ExpectedEffect) -> Bool {
        switch expected {
        case .activationObserved, .appeared, .disappeared, .documentChanged, .focused,
             .navigationChanged, .selected, .tabChanged, .windowClosed, .zoomChanged: true
        default: false
        }
    }

    static func check(_ proposal: PreparedAction, step: PlanStep, screen: ScreenSnapshot,
                      desktop: any AccessibilityService) throws {
        guard proposal.skill == nil, proposal.snapshot == screen, proposal.step == step else { throw FreeglideError.staleTarget }
        if case .openApp = step.action {
            guard proposal.target == nil else { throw FreeglideError.staleTarget }
            return
        }
        guard let item = proposal.target else { throw FreeglideError.noMatch }
        guard !item.isProtected else { throw FreeglideError.protectedField }
        guard item.isEnabled else { throw FreeglideError.disabled }
        guard item.role != .other, item.frame.origin.x.isFinite, item.frame.origin.y.isFinite,
              item.frame.size.width.isFinite, item.frame.size.height.isFinite,
              item.frame.size.width > 0, item.frame.size.height > 0, screen.elements.contains(item),
              screen.elements.lazy.filter({ $0.id == item.id }).count == 1 else { throw FreeglideError.staleTarget }
        switch step.expected {
        case .appeared(let query):
            guard case .missing = desktop.match(query, in: screen) else { throw FreeglideError.invalidPlan }
        case .disappeared(let query):
            guard case .unique = desktop.match(query, in: screen) else { throw FreeglideError.ambiguous }
        case .selected(let desired):
            guard let selected = item.isSelected, selected != desired else { throw FreeglideError.invalidPlan }
        default: break
        }
        let selector: ElementQuery?
        switch step.action {
        case .press(let q):
            guard [.button, .link, .tab, .checkbox].contains(item.role) else { throw FreeglideError.invalidPlan }
            selector = q
        case .focus(let q): selector = q
        case .write(_, let field):
            guard item.role == .textArea || item.role == .textField,
                  item.id == screen.focusedID else { throw FreeglideError.staleTarget }
            selector = field
        case .shortcut:
            guard item.id == screen.focusedID else { throw FreeglideError.staleTarget }
            selector = nil
        case .menu(let path):
            guard let name = path.last, item.role == .menuItem,
                  key(name) == key(item.label) else { throw FreeglideError.staleTarget }
            // Only the AX owner has the ancestry needed to check the full path.
            selector = nil
        case .scroll: selector = nil
        case .openApp: throw FreeglideError.invalidPlan
        }
        if let selector {
            guard selector.role == nil || selector.role == item.role,
                  selector.label.isEmpty || key(selector.label) == key(item.label),
                  case .unique(let exact) = desktop.match(selector, in: screen),
                  exact == item else { throw FreeglideError.ambiguous }
        }
    }

    /// A danger score cannot supply missing recipients, amounts or contents.
    static func hasDetails(_ proposal: PreparedAction, risk: RiskLevel) -> Bool {
        if let skill = proposal.skill { return skill.isValid(for: risk) }
        // Opening an app is fully described by the app's name, which the card shows.
        if risk == .yellow, case .openApp = proposal.step.action, proposal.target == nil { return true }
        guard let target = proposal.target else { return false }
        if risk == .yellow {
            if case .shortcut(let key) = proposal.step.action, ![.enter, .commandEnter, .space, .tab].contains(key) {
                return true
            }
            guard visible(target.label) else { return false }
            if proposal.step.expected == .activationObserved,
               ["ok", "ja", "fortsett", "bekreft", "stadfest", "yes", "confirm"].contains(key(target.label)) {
                // «OK» says nothing on its own. The card can only explain it with the dialog's own text.
                return proposal.snapshot.warnings.contains { visible($0) && key($0) != key(target.label) }
            }
            switch proposal.step.action {
            case .shortcut(.enter):
                // Return in a named text field: the card names the field and warns that it may send.
                return target.role == .textArea || target.role == .textField
            case .shortcut(.commandEnter), .shortcut(.space):
                return false
            default: return true
            }
        }
        return risk == .red && proposal.consequence?.matches(proposal) == true
    }
}
