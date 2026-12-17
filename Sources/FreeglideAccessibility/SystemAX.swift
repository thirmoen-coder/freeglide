import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Darwin
import FreeglideCore

/// All native calls (including permission checks) are made on AXLane.
/// Never prompt for permission and never use a private AX window number.
struct SystemAX: AXTransport {
    // A busy app answers a single question in up to 70 ms. An action that opens a
    // dialog answers even later, and must not be mistaken for a failed one.
    private static let readTimeout: Float = 0.15
    private static let actionTimeout: Float = 0.5

    /// Only the reading probe binds a process that is not in front.
    private let observed: pid_t?

    init(observing pid: pid_t? = nil) { observed = pid }

    private func check(_ error: AXError) throws { try AXAttributes.check(error) }

    private func element(_ ref: AXHandle, timeout: Float = SystemAX.readTimeout) throws -> AXUIElement {
        guard case .native(let item) = ref else { throw FreeglideError.staleTarget }
        try check(AXUIElementSetMessagingTimeout(item, timeout))
        return item
    }

    private func get(_ item: AXUIElement, _ name: String) throws -> AnyObject? {
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(item, name as CFString, &result)
        if error == .attributeUnsupported || error == .noValue { return nil }
        try check(error)
        return result
    }

    private func batch(_ item: AXUIElement, _ names: [String]) throws -> AXAttributes {
        var values: CFArray?
        try check(AXUIElementCopyMultipleAttributeValues(item, names as CFArray, [], &values))
        guard let values = values as? [AnyObject] else { throw FreeglideError.unavailable }
        return try AXAttributes(names, values)
    }

    private func identity(_ application: NSRunningApplication) throws -> ProcessIdentity {
        let pid = application.processIdentifier
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, !application.isTerminated, let bundle = application.bundleIdentifier, !bundle.isEmpty,
              proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_start_tvsec > 0, info.pbi_start_tvusec < 1_000_000
        else { throw FreeglideError.unavailable }
        return ProcessIdentity(pid, info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec, bundle)
    }

    private func current() -> NSRunningApplication? {
        if let observed { return NSRunningApplication(processIdentifier: observed) }
        return NSWorkspace.shared.frontmostApplication
    }

    func front() throws -> AXFront {
        guard AXIsProcessTrusted() else { throw FreeglideError.permissionDenied }
        guard let app = current() else { throw FreeglideError.unavailable }
        let process = try identity(app)
        let application = AXHandle.native(AXUIElementCreateApplication(process.pid))
        // An app without a window, or one that does not answer, can still be left.
        // Nothing else is possible then, see Observation.Seal.
        let data: AXAttributes?
        do {
            data = try batch(element(application), [kAXFrontmostAttribute, kAXFocusedWindowAttribute,
                                                    kAXFocusedUIElementAttribute, kAXMenuBarAttribute])
        } catch FreeglideError.timeout { data = nil }
        if observed == nil, data?.flag(kAXFrontmostAttribute) == false { throw FreeglideError.staleTarget }
        guard current()?.processIdentifier == process.pid, try identity(app) == process else {
            throw FreeglideError.staleTarget
        }
        guard let data, let window = data.handle(kAXFocusedWindowAttribute) else {
            return AXFront(process, window: application, focus: nil, hasWindow: false)
        }
        guard try owner(element(window)) == process.pid else { throw FreeglideError.staleTarget }
        return AXFront(process, window: window, focus: data.handle(kAXFocusedUIElementAttribute),
                       menuBar: data.handle(kAXMenuBarAttribute))
    }

    func containsWindow(_ window: AXHandle, of process: ProcessIdentity) throws -> Bool {
        guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: process.pid),
              try identity(app) == process else { throw FreeglideError.staleTarget }
        let item = try element(.native(AXUIElementCreateApplication(process.pid)))
        let windows = try list(item, kAXWindowsAttribute, limit: 128, optional: false)
        guard try identity(app) == process else { throw FreeglideError.staleTarget }
        return windows.contains(window)
    }

    private func owner(_ item: AXUIElement) throws -> pid_t {
        var pid: pid_t = 0
        try check(AXUIElementGetPid(item, &pid))
        return pid
    }

    func facts(_ ref: AXHandle, pid: Int32) throws -> AXFacts {
        let item = try element(ref)
        guard try owner(item) == pid else { throw FreeglideError.staleTarget }
        return try batch(item, AXAttributes.structural).facts(secureInput: IsSecureEventInputEnabled)
    }

    func visit(_ ref: AXHandle, pid: Int32) throws -> AXVisit {
        let item = try element(ref)
        guard try owner(item) == pid else {
            // macOS draws open and save panels from another process. Its dividers hold nothing
            // and cannot be pressed. Anything else from there is content that is not known.
            let data = try batch(item, [kAXRoleAttribute, kAXChildrenAttribute])
            guard data.string(kAXRoleAttribute) == kAXSplitterRole, data.handles(kAXChildrenAttribute)?.isEmpty == true
            else { throw FreeglideError.unsupported }
            return AXVisit(AXFacts(role: kAXSplitterRole, subrole: "", frame: nil, enabled: nil), [])
        }
        let data = try batch(item, AXAttributes.structural + [kAXChildrenAttribute])
        return AXVisit(data.facts(secureInput: IsSecureEventInputEnabled), data.handles(kAXChildrenAttribute))
    }

    func parent(_ ref: AXHandle) throws -> AXHandle? {
        AXAttributes.handle(try get(element(ref), kAXParentAttribute))
    }

    func rows(_ ref: AXHandle) throws -> AXRows? {
        let data = try batch(element(ref), [kAXRowsAttribute, kAXVisibleRowsAttribute, kAXSelectedRowsAttribute])
        guard let all = data.handles(kAXRowsAttribute), let visible = data.handles(kAXVisibleRowsAttribute),
              let selected = data.handles(kAXSelectedRowsAttribute), !all.isEmpty, !visible.isEmpty else { return nil }
        return AXRows(all: all, visible: visible, selected: selected)
    }

    private func list(_ item: AXUIElement, _ name: String, limit: Int, optional: Bool) throws -> [AXHandle] {
        var count = 0
        let error = AXUIElementGetAttributeValueCount(item, name as CFString, &count)
        if optional && (error == .attributeUnsupported || error == .noValue) { return [] }
        try check(error)
        guard count >= 0, count <= limit else { throw FreeglideError.limitExceeded }
        if count == 0 { return [] }
        var values: CFArray?
        try check(AXUIElementCopyAttributeValues(item, name as CFString, 0, count, &values))
        guard let values = values as? [AnyObject], values.count == count else { throw FreeglideError.staleTarget }
        return try values.map {
            guard let child = AXAttributes.handle($0) else { throw FreeglideError.staleTarget }
            return child
        }
    }

    func children(_ ref: AXHandle, limit: Int) throws -> [AXHandle] {
        try list(element(ref), kAXChildrenAttribute, limit: limit, optional: true)
    }

    func openMenus(_ bar: AXHandle) throws -> [AXHandle] {
        try list(element(bar), kAXSelectedChildrenAttribute, limit: 64, optional: true)
    }

    func menuMark(_ ref: AXHandle) throws -> String {
        let data = try batch(element(ref), [kAXMenuItemMarkCharAttribute])
        guard !data.failed.contains(kAXMenuItemMarkCharAttribute) else { throw FreeglideError.unavailable }
        return data.string(kAXMenuItemMarkCharAttribute) ?? ""
    }

    func label(_ ref: AXHandle, facts: AXFacts, dialog: Bool) throws -> String {
        guard !facts.protected else { throw FreeglideError.protectedField }
        let item = try element(ref)
        // A generic AX description such as "row" cannot identify the object to delete.
        if facts.selected == true, ["AXRow", "AXCell", "AXIcon"].contains(facts.role) {
            return try batch(item, [kAXTitleAttribute]).string(kAXTitleAttribute) ?? ""
        }
        let keys = [kAXTitleAttribute, kAXDescriptionAttribute] + (facts.isField ? [kAXPlaceholderValueAttribute] : [])
        let text = try batch(item, keys).firstText(keys)
        if !text.isEmpty { return text }
        if dialog && facts.role == "AXStaticText" {
            try confirmRole(item, facts)
            return try get(item, kAXValueAttribute) as? String ?? ""
        }
        return ""
    }

    private func confirmRole(_ item: AXUIElement, _ facts: AXFacts) throws {
        let now = try batch(item, [kAXRoleAttribute, kAXSubroleAttribute]).facts(secureInput: IsSecureEventInputEnabled)
        guard !facts.protected, now.role == facts.role, now.subrole == facts.subrole else {
            throw FreeglideError.protectedField
        }
    }

    func number(_ ref: AXHandle, facts: AXFacts) throws -> Double? {
        guard ["AXCheckBox", "AXTab", "AXRadioButton", "AXScrollBar"].contains(facts.role)
                || facts.isZoomControl else { throw FreeglideError.unsupported }
        let item = try element(ref)
        try confirmRole(item, facts)
        return try (get(item, kAXValueAttribute) as? NSNumber)?.doubleValue
    }

    func documentToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? {
        guard ["AXWindow", "AXWebArea"].contains(facts.role), !facts.protected else { throw FreeglideError.unsupported }
        let item = try element(ref)
        let value = try get(item, facts.role == "AXWindow" ? kAXDocumentAttribute : kAXURLAttribute)
        return (value as? String)?.hashValue ?? (value as? URL)?.hashValue
    }

    func textToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? {
        guard facts.role == "AXStaticText", !facts.protected, !facts.hidden else { return nil }
        return (try get(element(ref), kAXValueAttribute) as? String)?.hashValue
    }

    func approvalValue(_ ref: AXHandle, facts: AXFacts) throws -> String {
        guard facts.isField, !facts.protected, !facts.hidden else { throw FreeglideError.protectedField }
        let item = try element(ref)
        try confirmRole(item, facts)
        guard let value = try get(item, kAXValueAttribute) as? String, value.utf8.count <= 65_536 else {
            throw FreeglideError.verificationFailed
        }
        var tokens: [String] = []
        if facts.role == "AXTextField", value.contains("\u{FFFC}") {
            for child in try children(ref, limit: 64) {
                let part = try batch(element(child), [kAXSubroleAttribute, kAXValueAttribute])
                guard part.string(kAXSubroleAttribute) == "AXTextAttachment",
                      let name = part.string(kAXValueAttribute) else { throw FreeglideError.verificationFailed }
                tokens.append(name)
            }
        }
        try confirmRole(item, facts)
        guard facts.role == "AXTextField" else { return value }
        guard let text = AXTokens.expand(value, tokens) else { throw FreeglideError.verificationFailed }
        return text
    }

    func contents(_ ref: AXHandle, facts: AXFacts) throws -> FieldContents {
        guard facts.isField, !facts.protected else { throw FreeglideError.protectedField }
        let item = try element(ref)
        try confirmRole(item, facts)
        let data = try batch(item, [kAXValueAttribute, kAXSelectedTextRangeAttribute, kAXFocusedAttribute])
        // An empty field may have no value at all.
        guard data.flag(kAXFocusedAttribute) == true,
              let value = data.string(kAXValueAttribute) ?? (data.isAbsent(kAXValueAttribute) ? "" : nil),
              let range = data.range(kAXSelectedTextRangeAttribute) else {
            throw FreeglideError.verificationFailed
        }
        try confirmRole(item, facts)
        return FieldContents(value, NSRange(location: range.location, length: range.length))
    }

    func hit(_ point: CGPoint) throws -> AXHandle {
        try hit(point, in: AXUIElementCreateSystemWide())
    }

    /// Input is posted to the bound process, so the app's own overlay never receives
    /// it. Look behind that overlay. Any other covering app still counts as a miss.
    func hit(_ point: CGPoint, pid: Int32) throws -> AXHandle {
        // A window in the background is covered by others. The probe only asks the app itself.
        if observed != nil { return try hit(point, in: AXUIElementCreateApplication(pid)) }
        let result = try hit(point)
        guard try owner(element(result)) == getpid(), pid != getpid() else { return result }
        return try hit(point, in: AXUIElementCreateApplication(pid))
    }

    private func hit(_ point: CGPoint, in root: AXUIElement) throws -> AXHandle {
        let root = try element(.native(root))
        var result: AXUIElement?
        try check(AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &result))
        guard let result else { throw FreeglideError.staleTarget }
        return .native(result)
    }

    func supports(_ action: NativeAction, on ref: AXHandle) throws -> Bool {
        let item = try element(ref)
        switch action {
        case .press:
            var names: CFArray?
            try check(AXUIElementCopyActionNames(item, &names))
            guard let actions = names as? [String] else { throw FreeglideError.unavailable }
            return actions.contains(kAXPressAction)
        case .focus:
            var writable = DarwinBoolean(false)
            try check(AXUIElementIsAttributeSettable(item, kAXFocusedAttribute as CFString, &writable))
            return writable.boolValue
        }
    }

    func send(_ action: NativeAction, to ref: AXHandle, begin: () throws -> Void) throws -> Int32 {
        guard observed == nil else { throw FreeglideError.unsupported } // The probe never acts.
        let item = try element(ref, timeout: Self.actionTimeout)
        switch action {
        case .press:
            try begin()
            return AXUIElementPerformAction(item, kAXPressAction as CFString).rawValue
        case .focus:
            try begin()
            return AXUIElementSetAttributeValue(item, kAXFocusedAttribute as CFString, kCFBooleanTrue).rawValue
        }
    }
}
