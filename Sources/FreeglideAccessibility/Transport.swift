import ApplicationServices
import Foundation
import FreeglideCore

// These references never leave the serial AX lane. Only observation-local UUIDs
// are allowed across the AccessibilityService boundary.
package enum AXHandle: Hashable {
    case native(AXUIElement)
    case synthetic(Int)
}

package struct ProcessIdentity: Equatable, Sendable {
    package let pid: Int32
    package let launchedAt: UInt64
    package let bundleID: String

    package init(_ pid: Int32, _ launchedAt: UInt64, _ bundleID: String) {
        self.pid = pid
        self.launchedAt = launchedAt
        self.bundleID = bundleID
    }
}

package struct AXFront: Equatable {
    package let process: ProcessIdentity
    package let window: AXHandle
    package let focus: AXHandle?
    package let menuBar: AXHandle?
    /// False when the app has no window in front. `window` then stands for the
    /// app itself, so that a command can still open another app.
    package let hasWindow: Bool

    package init(_ process: ProcessIdentity, window: AXHandle, focus: AXHandle?, menuBar: AXHandle? = nil,
                 hasWindow: Bool = true) {
        self.process = process
        self.window = window
        self.focus = focus
        self.menuBar = menuBar
        self.hasWindow = hasWindow
    }
}

/// One element with its children. Nil children could not be read.
package struct AXVisit {
    package let facts: AXFacts
    package let children: [AXHandle]?

    package init(_ facts: AXFacts, _ children: [AXHandle]?) {
        self.facts = facts
        self.children = children
    }
}

/// What a long table itself says about its rows, without reading each of them.
package struct AXRows {
    package let all: [AXHandle]
    package let visible: [AXHandle]
    package let selected: [AXHandle]

    package init(all: [AXHandle], visible: [AXHandle], selected: [AXHandle]) {
        self.all = all
        self.visible = visible
        self.selected = selected
    }
}

// Structural attributes only. Never request AXValue as part of a general batch.
// An empty subrole means a positively identified plain control. Nil means unknown.
package struct AXFacts: Equatable {
    package var role: String
    package var subrole: String?
    package var frame: CGRect?
    package var enabled: Bool?
    package var selected: Bool?
    package var expanded: Bool?
    package var hidden = false
    package var modal = false
    package var defaultButton: AXHandle?
    package var horizontal: AXHandle?
    package var vertical: AXHandle?
    package var edited: Bool?
    package var identifier: String?

    package init(role: String, subrole: String?, frame: CGRect?, enabled: Bool?) {
        self.role = role
        self.subrole = subrole
        self.frame = frame
        self.enabled = enabled
    }
}

package struct FieldContents: Equatable, Sendable {
    package let value: String
    package let selection: NSRange

    package init(_ value: String, _ selection: NSRange) {
        self.value = value
        self.selection = selection
    }

    func inserting(_ prefix: String) throws -> Self {
        guard let range = Range(selection, in: value) else { throw FreeglideError.verificationFailed }
        return Self(value.replacingCharacters(in: range, with: prefix),
                    NSRange(location: selection.location + prefix.utf16.count, length: 0))
    }
}

package enum NativeAction: Sendable { case press, focus }

/// All methods are synchronous, called from the same bounded worker. Separate
/// sensitive reads make the order of protection checks testable without TCC.
package protocol AXTransport: Sendable {
    func front() throws -> AXFront
    func containsWindow(_ window: AXHandle, of process: ProcessIdentity) throws -> Bool
    func facts(_ ref: AXHandle, pid: Int32) throws -> AXFacts
    func children(_ ref: AXHandle, limit: Int) throws -> [AXHandle]
    func label(_ ref: AXHandle, facts: AXFacts, dialog: Bool) throws -> String
    func number(_ ref: AXHandle, facts: AXFacts) throws -> Double?
    func documentToken(_ ref: AXHandle, facts: AXFacts) throws -> Int?
    func approvalValue(_ ref: AXHandle, facts: AXFacts) throws -> String
    func contents(_ ref: AXHandle, facts: AXFacts) throws -> FieldContents
    func hit(_ point: CGPoint) throws -> AXHandle
    func supports(_ action: NativeAction, on ref: AXHandle) throws -> Bool
    func send(_ action: NativeAction, to ref: AXHandle, begin: () throws -> Void) throws -> Int32

    /// Throws `unsupported` for an element that belongs to another process.
    func visit(_ ref: AXHandle, pid: Int32) throws -> AXVisit
    func parent(_ ref: AXHandle) throws -> AXHandle?
    func rows(_ ref: AXHandle) throws -> AXRows?
    /// The parts of the menu bar that are open right now. Never opens a menu.
    func openMenus(_ bar: AXHandle) throws -> [AXHandle]
    /// The check mark of a menu item, empty when it has none.
    func menuMark(_ ref: AXHandle) throws -> String
    /// The innermost element at the point. Skips this app's own overlay.
    func hit(_ point: CGPoint, pid: Int32) throws -> AXHandle
    /// A one-way token for the text of a plain label, only to see that it changed.
    func textToken(_ ref: AXHandle, facts: AXFacts) throws -> Int?
}

extension CGRect {
    var usable: Bool {
        !isNull && !isInfinite && width > 0 && height > 0
            && [origin.x, origin.y, maxX, maxY].allSatisfy { $0.isFinite && abs($0) < 10_000_000 }
    }
}

extension AXFacts {
    package var isField: Bool { role == "AXTextField" || role == "AXTextArea" }

    package var protected: Bool {
        let kind = (role + (subrole ?? "")).lowercased()
        if kind.contains("secure") || kind.contains("password") {
            return true
        }
        if isField { return subrole != "" && subrole != "AXSearchField" }
        return role.hasSuffix("TextField") || role.hasSuffix("TextArea")
            || ["AXComboBox", "AXEditableText"].contains(role)
    }

    /// A search box with suggestions, such as the one that has focus when Google opens.
    /// WebKit also shows a password field this way when the page calls it a combo box, with
    /// its text in the clear. It is therefore never read, named or typed in. With no sign of
    /// secure input it does not close the rest of the window, where every press then asks first.
    var isPlainCombo: Bool { role == "AXComboBox" && subrole == "" }

    var isDialog: Bool {
        modal || role == "AXSheet" || role == "AXDialog"
            || subrole == "AXDialog" || subrole == "AXSystemDialog"
    }

    func normalizedRole(inTabGroup: Bool) -> ElementRole {
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton": .button
        case "AXTextField", "AXSecureTextField": .textField
        case "AXTextArea": .textArea
        case "AXCheckBox": .checkbox
        case "AXMenuItem": .menuItem
        case "AXLink": .link
        case "AXTab": .tab
        case "AXRadioButton" where inTabGroup || subrole == "AXTabButton": .tab
        case "AXList", "AXTable", "AXOutline": .list
        case "AXScrollArea": .scrollArea
        default: .other
        }
    }
}

extension AXTransport {
    package func approvalValue(_ ref: AXHandle, facts: AXFacts) throws -> String {
        throw FreeglideError.unsupported
    }

    package func visit(_ ref: AXHandle, pid: Int32) throws -> AXVisit {
        let facts = try facts(ref, pid: pid)
        return AXVisit(facts, try? children(ref, limit: .max))
    }

    package func parent(_ ref: AXHandle) throws -> AXHandle? { nil }
    package func rows(_ ref: AXHandle) throws -> AXRows? { nil }
    package func openMenus(_ bar: AXHandle) throws -> [AXHandle] { [bar] }
    package func menuMark(_ ref: AXHandle) throws -> String { throw FreeglideError.unsupported }
    package func hit(_ point: CGPoint, pid: Int32) throws -> AXHandle { try hit(point) }
    package func textToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? { nil }
}
