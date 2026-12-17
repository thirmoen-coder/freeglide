import CoreGraphics
import Foundation
import FreeglideAccessibility
import FreeglideAgent
import FreeglideCore
import FreeglideInput
import FreeglideLanguage
import FreeglideThink

/// A synthetic process. Only numbered nodes are used. The same lock protects
/// updates from the AX lane, the main actor (Quartz) and the test driver.
final class IntegrationWorld: @unchecked Sendable, AXTransport, EventTransport, KeyboardLayout, AppRegistry {
    struct Item {
        var facts: AXFacts
        var label: String
        var parent: Int
        var value = ""
        var number: Double?
        var document: Int?
    }

    struct State {
        var app: String
        var pid: Int32 = 73
        var window = 0
        var focus: Int?
        var items = [Int: Item]()
        var sent = [Int]()
        var typed = ""
        var shift = false
        var reads = [Int]()
        var cards = [Approval]()
        var events = [AgentEvent]()
        var onPost: (@Sendable (inout State) -> Void)?
        var onPress: (@Sendable (inout State, Int) -> Void)?

        mutating func add(_ id: Int, _ role: String, _ label: String, _ value: String = "", parent: Int = 0) {
            let frame = id == 0 ? CGRect(x: 0, y: 0, width: 800, height: 950) :
                CGRect(x: 30, y: 25 * id, width: 180, height: 22)
            let facts = AXFacts(role: role, subrole: "", frame: frame, enabled: true)
            items[id] = Item(facts: facts, label: label, parent: parent, value: value)
        }
    }

    private let lock = NSLock()
    private var state: State
    init(_ app: String = "app.freeglide.Fixture", _ configure: (inout State) -> Void) {
        state = State(app: app)
        state.add(0, "AXWindow", "Prøve", parent: -1)
        configure(&state)
    }
    var result: State { lock.withLock { state } }
    func edit(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }
    private func id(_ ref: AXHandle) throws -> Int {
        guard case .synthetic(let id) = ref else { throw FreeglideError.staleTarget }
        return id
    }
    func front() -> AXFront {
        let s = result
        return AXFront(ProcessIdentity(s.pid, 999, s.app), window: .synthetic(s.window),
                       focus: s.focus.map(AXHandle.synthetic))
    }
    func containsWindow(_ window: AXHandle, of process: ProcessIdentity) -> Bool { front().window == window }
    func facts(_ ref: AXHandle, pid: Int32) throws -> AXFacts {
        guard let facts = result.items[try id(ref)]?.facts else { throw FreeglideError.staleTarget }
        return facts
    }
    func children(_ ref: AXHandle, limit: Int) throws -> [AXHandle] {
        let parent = try id(ref)
        return result.items.filter { $0.value.parent == parent }.keys.sorted().map(AXHandle.synthetic)
    }
    func label(_ ref: AXHandle, facts: AXFacts, dialog: Bool) throws -> String { result.items[try id(ref)]?.label ?? "" }
    func number(_ ref: AXHandle, facts: AXFacts) throws -> Double? { result.items[try id(ref)]?.number }
    func documentToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? { result.items[try id(ref)]?.document }
    func approvalValue(_ ref: AXHandle, facts: AXFacts) throws -> String {
        let n = try id(ref)
        edit { $0.reads.append(n) }
        return result.items[n]?.value ?? ""
    }
    func contents(_ ref: AXHandle, facts: AXFacts) throws -> FieldContents {
        let value = try approvalValue(ref, facts: facts)
        return FieldContents(value, NSRange(location: value.utf16.count, length: 0))
    }
    func hit(_ point: CGPoint) -> AXHandle {
        .synthetic(result.items.first { $0.key != 0 && $0.value.facts.frame?.contains(point) == true }?.key ?? -1)
    }
    func supports(_ action: NativeAction, on ref: AXHandle) -> Bool { true }
    func send(_ action: NativeAction, to ref: AXHandle, begin: () throws -> Void) throws -> Int32 {
        let n = try id(ref)
        try begin()
        edit { s in
            s.sent.append(n)
            if action == .focus { s.focus = n }
            else if let press = s.onPress { press(&s, n) }
            else { s.items[n]?.facts.selected = true }
        }
        return 0
    }
    func candidates(for bundleID: String) -> [URL] { [URL(filePath: "/test.app")] }
    func launch(_ url: URL, bundleID: String, from binding: WindowBinding, begin: () throws -> Void) throws {
        try begin()
        edit { $0.sent.append(-1); $0.app = bundleID; $0.pid += 1 }
    }
    func current() -> KeyMap {
        KeyMap { code, _ in [6: "z", 13: "w", 27: "+", 44: "-"][code] }
    }
    func isVisible(_ point: CGPoint) -> Bool { true }
    func preflight(_ binding: WindowBinding) throws {
        guard result.pid == binding.pid else { throw FreeglideError.staleTarget }
    }
    @MainActor func post(_ event: CGEvent, to pid: Int32) {
        if event.type == .keyUp { return }
        var buffer = [UniChar](repeating: 0, count: 32)
        var count = 0
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &count, unicodeString: &buffer)
        edit { s in
            let wheel = event.type == .scrollWheel
            s.shift = event.flags.contains(.maskShift)
            let code = Int(event.getIntegerValueField(wheel ? .scrollWheelEventDeltaAxis1 : .keyboardEventKeycode))
            s.sent.append(code)
            if wheel {
                s.items[3]?.number? -= Double(code)
            } else if count > 0, !event.flags.contains(.maskCommand), let focus = s.focus,
                      s.items[focus]?.facts.isFieldForTest == true {
                let text = String(decoding: buffer.prefix(count), as: UTF16.self)
                s.items[focus]?.value.append(text)
                s.typed += text
            }
            let action = s.onPost
            action?(&s)
        }
    }
}

private extension AXFacts {
    var isFieldForTest: Bool { role == "AXTextField" || role == "AXTextArea" }
}

struct Chain: Sendable {
    let world: IntegrationWorld
    let desktop: Desktop
    let store = MemoryStore()
    let planner = LocalPlanner()
    let agent: Coordinator

    init(_ world: IntegrationWorld) {
        self.world = world
        desktop = Desktop(transport: world)
        let input = DesktopInput(desktop: desktop, events: world, keyboard: world, apps: world)
        agent = Coordinator(language: NorwegianLanguage(), desktop: desktop, input: input, planner: planner,
                            recipes: store, log: store)
    }

    func run(_ text: String, approve: Bool? = false, stop: StopSignal = StopSignal(),
             during: @escaping @Sendable (AgentEvent, IntegrationWorld) -> Void = { _, _ in }) async throws -> AgentOutcome {
        let command = Command(text: text, source: .speech, binding: try await desktop.frontmost())
        return await agent.run(command, stop: stop) { _, event in
            world.edit { $0.events.append(event) }
            during(event, world)
            if case .approval(let card) = event {
                world.edit { $0.cards.append(card) }
                guard let approve else { return }
                await agent.respond(ApprovalResponse(id: card.id, runID: card.runID, accepted: approve))
            }
        }
    }
}
