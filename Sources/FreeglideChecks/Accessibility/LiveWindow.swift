import ApplicationServices
import Foundation
import FreeglideAccessibility
import FreeglideCore
import Synchronization

/// What one element in a real app answers. The shapes, error codes and missing values
/// are copied from measurements of real windows, never the text.
struct Element: Sendable {
    var role: String
    var title = ""
    var about = ""
    var value: String?
    var children: [Int] = []
    var frame: CGRect?
    var subrole: String?
    var enabled: Bool? = true
    var selected: Bool?
    var expanded: Bool?
    var modal = false
    var edited: Bool?
    var document: Int?
    var number: Double?
    var mark = ""
    var button: Int?
    var vertical: Int?
    var rows: [Int]?
    var visibleRows: [Int] = []
    /// Error codes for single attributes, as macOS reports them.
    var errors: [String: AXError] = [:]
    /// The element itself fails this way, for example because it is gone.
    var failure: FreeglideError?
    /// Answers too late this many times. An app that was asleep does.
    var naps = 0
    var selection: NSRange?

    init(_ role: String, _ title: String = "", _ frame: CGRect? = nil, subrole: String? = nil) {
        self.role = role
        self.title = title
        self.frame = frame
        self.subrole = subrole
    }
}

struct LiveState: Sendable {
    var process = ProcessIdentity(42, 500, "com.example.app")
    /// Nil when the app has no window in front.
    var window: Int? = 1
    var focus: Int?
    var bar: Int?
    var openMenus: [Int] = []
    var items: [Int: Element] = [:]
    var parents: [Int: Int] = [:]
    var windows: Set<Int> = [1]
    var secureInput = false
    /// The focus moves here after some questions, and again for each one that is left.
    var restless: [Int] = []
    /// How long one question takes.
    var delay: UInt32 = 0
    /// An element from another process that lies on top.
    var cover: CGRect?
    /// These get their children only some time after the first question, like a web view.
    var lazy: [Int: [Int]] = [:]
    var askedLazy: ContinuousClock.Instant?

    var code: Int32 = 0
    /// How long the app works on a press before it answers.
    var pressTime: UInt32 = 0
    var presses: [Int] = []
    var onPress: (@Sendable (inout LiveState) -> Void)?
    var questions = 0
    var valuesRead: [Int] = []
    var labelsRead = Set<Int>()

    @discardableResult
    mutating func add(_ element: Element, to parent: Int? = nil) -> Int {
        let id = (items.keys.max() ?? 0) + 1
        items[id] = element
        if let parent {
            items[parent]?.children.append(id)
            parents[id] = parent
        }
        return id
    }

    func find(_ title: String) -> Int {
        items.keys.sorted().first { items[$0]?.title == title || items[$0]?.about == title } ?? -1
    }

    mutating func remove(_ id: Int) {
        if let parent = parents[id] { items[parent]?.children.removeAll { $0 == id } }
        items[id] = nil
    }
}

/// Answers like macOS does: real AXUIElement references and AXError values go through the
/// same parser as in the app. The references are never sent anywhere.
final class LiveWindow: AXTransport {
    private static let base: pid_t = 1_000_000_000
    private let state: Mutex<LiveState>

    init(_ build: (inout LiveState) -> Void) {
        var state = LiveState()
        build(&state)
        self.state = Mutex(state)
    }

    var now: LiveState { state.withLock { $0 } }
    func change(_ body: (inout LiveState) -> Void) { state.withLock { body(&$0) } }

    private static func element(_ id: Int) -> AXUIElement { AXUIElementCreateApplication(base + pid_t(id)) }
    private static func handle(_ id: Int) -> AXHandle { .native(element(id)) }

    private func id(_ ref: AXHandle) throws -> Int {
        var pid: pid_t = 0
        guard case .native(let item) = ref, AXUIElementGetPid(item, &pid) == .success else {
            throw FreeglideError.staleTarget
        }
        return Int(pid - Self.base)
    }

    /// One question to the app, with the time and the failures that come with it.
    private func ask(_ ref: AXHandle) throws -> (id: Int, item: Element) {
        let id = try id(ref)
        let (item, delay) = state.withLock { state -> (Element?, UInt32) in
            state.questions += 1
            if state.questions.isMultiple(of: 12), !state.restless.isEmpty { state.focus = state.restless.removeFirst() }
            guard var item = state.items[id] else { return (nil, state.delay) }
            if item.naps > 0 {
                state.items[id]?.naps -= 1
                item.failure = .timeout
            }
            return (item, state.delay)
        }
        if delay > 0 { usleep(delay) }
        guard let item else { throw FreeglideError.staleTarget }
        if let failure = item.failure { throw failure }
        return (id, item)
    }

    private static func error(_ code: AXError) -> AnyObject {
        var code = code
        return AXValueCreate(.axError, &code) ?? kCFNull
    }

    private func raw(_ names: [String], _ item: Element) throws -> AXAttributes {
        try AXAttributes(names, names.map { name in
            if let code = item.errors[name] { return Self.error(code) }
            func flag(_ value: Bool?) -> AnyObject { value.map { $0 as NSNumber } ?? Self.error(.attributeUnsupported) }
            func text(_ value: String?) -> AnyObject { value.map { $0 as NSString } ?? Self.error(.noValue) }
            func link(_ value: Int?) -> AnyObject { value.map(Self.element) ?? Self.error(.noValue) }
            switch name {
            case kAXRoleAttribute: return text(item.role)
            case kAXSubroleAttribute: return text(item.subrole)
            case kAXTitleAttribute: return text(item.title.isEmpty ? nil : item.title)
            case kAXDescriptionAttribute: return text(item.about)
            case kAXValueAttribute: return text(item.value)
            case kAXPositionAttribute:
                guard var point = item.frame?.origin else { return Self.error(.noValue) }
                return AXValueCreate(.cgPoint, &point) ?? kCFNull
            case kAXSizeAttribute:
                guard var size = item.frame?.size else { return Self.error(.noValue) }
                return AXValueCreate(.cgSize, &size) ?? kCFNull
            case kAXEnabledAttribute: return flag(item.enabled)
            case kAXSelectedAttribute: return flag(item.selected)
            case kAXExpandedAttribute: return flag(item.expanded)
            case kAXModalAttribute: return flag(item.modal)
            case kAXEditedAttribute: return flag(item.edited)
            case kAXDefaultButtonAttribute: return link(item.button)
            case kAXVerticalScrollBarAttribute: return link(item.vertical)
            case kAXChildrenAttribute: return item.children.map(Self.element) as NSArray
            default: return Self.error(.attributeUnsupported)
            }
        })
    }

    private func facts(_ item: Element) throws -> AXFacts {
        let secure = now.secureInput
        return try raw(AXAttributes.structural, item).facts(secureInput: { secure })
    }

    func front() throws -> AXFront {
        let now = now
        guard let window = now.window else {
            return AXFront(now.process, window: Self.handle(0), focus: nil, hasWindow: false)
        }
        return AXFront(now.process, window: Self.handle(window), focus: now.focus.map(Self.handle),
                       menuBar: now.bar.map(Self.handle))
    }

    func containsWindow(_ window: AXHandle, of process: ProcessIdentity) throws -> Bool {
        now.windows.contains(try id(window))
    }

    func facts(_ ref: AXHandle, pid: Int32) throws -> AXFacts { try facts(ask(ref).item) }

    func visit(_ ref: AXHandle, pid: Int32) throws -> AXVisit {
        let (id, item) = try ask(ref)
        var answer = item
        state.withLock { state in
            guard let late = state.lazy[id] else { return }
            if let asked = state.askedLazy, asked + .milliseconds(60) < .now {
                state.items[id]?.children = late
                state.lazy[id] = nil
                answer.children = late
            } else if state.askedLazy == nil {
                state.askedLazy = .now
            }
        }
        return try AXVisit(facts(answer), raw([kAXChildrenAttribute], answer).handles(kAXChildrenAttribute))
    }

    func children(_ ref: AXHandle, limit: Int) throws -> [AXHandle] {
        let item = try ask(ref).item
        guard item.children.count <= limit else { throw FreeglideError.limitExceeded }
        guard let refs = try raw([kAXChildrenAttribute], item).handles(kAXChildrenAttribute) else {
            throw FreeglideError.unavailable
        }
        return refs
    }

    func parent(_ ref: AXHandle) throws -> AXHandle? { now.parents[try id(ref)].map(Self.handle) }

    func rows(_ ref: AXHandle) throws -> AXRows? {
        let item = try ask(ref).item
        guard let rows = item.rows else { return nil }
        let now = now
        return AXRows(all: rows.map(Self.handle), visible: item.visibleRows.map(Self.handle),
                      selected: rows.filter { now.items[$0]?.selected == true }.map(Self.handle))
    }

    func openMenus(_ bar: AXHandle) throws -> [AXHandle] { now.openMenus.map(Self.handle) }
    func menuMark(_ ref: AXHandle) throws -> String { try ask(ref).item.mark }

    func label(_ ref: AXHandle, facts: AXFacts, dialog: Bool) throws -> String {
        guard !facts.protected else { throw FreeglideError.protectedField }
        let (id, item) = try ask(ref)
        change { $0.labelsRead.insert(id) }
        let keys = facts.selected == true && ["AXRow", "AXCell", "AXIcon"].contains(facts.role)
            ? [kAXTitleAttribute] : [kAXTitleAttribute, kAXDescriptionAttribute]
        let text = try raw(keys, item).firstText(keys)
        return text.isEmpty && dialog && facts.role == "AXStaticText" ? item.value ?? "" : text
    }

    func number(_ ref: AXHandle, facts: AXFacts) throws -> Double? { try ask(ref).item.number }
    func documentToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? { try ask(ref).item.document }
    func textToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? { try ask(ref).item.value?.hashValue }

    func approvalValue(_ ref: AXHandle, facts: AXFacts) throws -> String {
        guard facts.isField, !facts.protected else { throw FreeglideError.protectedField }
        let (id, item) = try ask(ref)
        change { $0.valuesRead.append(id) }
        let now = now
        let tokens = facts.role == "AXTextField" ? item.children.compactMap { now.items[$0]?.value } : []
        guard let text = AXTokens.expand(item.value ?? "", tokens) else { throw FreeglideError.verificationFailed }
        return text
    }

    func contents(_ ref: AXHandle, facts: AXFacts) throws -> FieldContents {
        guard facts.isField, !facts.protected else { throw FreeglideError.protectedField }
        let (id, item) = try ask(ref)
        change { $0.valuesRead.append(id) }
        let text = item.value ?? ""
        return FieldContents(text, item.selection ?? NSRange(location: text.utf16.count, length: 0))
    }

    /// The innermost element at the point, the way macOS answers.
    func hit(_ point: CGPoint) throws -> AXHandle {
        let now = now
        if now.cover?.contains(point) == true { return Self.handle(99_999) } // Belongs to another process.
        func inner(_ id: Int) -> Int? {
            guard let item = now.items[id] else { return nil }
            let surface = item.frame.flatMap {
                $0.width > 0 && $0.height > 0 && $0.width < 1e6 && $0.minX.isFinite ? $0 : nil
            }
            guard surface?.contains(point) ?? true else { return nil }
            for child in item.children.reversed() { if let found = inner(child) { return found } }
            return surface == nil ? nil : id
        }
        guard let window = now.window, let found = inner(window) else { throw FreeglideError.staleTarget }
        return Self.handle(found)
    }

    func supports(_ action: NativeAction, on ref: AXHandle) throws -> Bool { true }

    func send(_ action: NativeAction, to ref: AXHandle, begin: () throws -> Void) throws -> Int32 {
        let id = try id(ref)
        try begin()
        let time = now.pressTime
        if time > 0 { usleep(time) }
        return state.withLock { state in
            state.presses.append(id)
            if action == .focus { state.focus = id }
            let answer = state.onPress
            answer?(&state)
            return state.code
        }
    }
}
