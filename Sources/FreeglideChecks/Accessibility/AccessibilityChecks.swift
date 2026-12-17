import Foundation
import FreeglideCore
import FreeglideAccessibility
import Synchronization

private struct Item: Sendable {
    var role: String
    var label: String
    var children: [Int]
    var frame: CGRect
    var enabled = true
    var subrole: String? = ""
    var selected: Bool?
    var expanded: Bool?
    var number: Double?
    var vertical: Int?
    var horizontal: Int?
    var identifier: String?
    var document: Int?
    var edited: Bool?
    var hidden = false
    var modal = false
    var defaultButton: Int?
    var text = FieldContents("", NSRange(location: 0, length: 0))

    init(_ role: String, _ label: String = "", _ children: [Int] = [], x: Int = -90, y: Int = 40) {
        self.role = role
        self.label = label
        self.children = children
        self.frame = CGRect(x: x, y: y, width: 80, height: 20)
        if role == "AXWindow" { frame = CGRect(x: -900, y: -240, width: 900, height: 740) }
    }
}

private struct World: Sendable {
    var process = ProcessIdentity(42, 500, "test.fixture")
    var window = 1
    var focus: Int? = 2
    var bar: Int?
    var hit: Int? = 2
    var items: [Int: Item] = [
        1: Item("AXWindow", "Dokument", [2, 3]),
        2: Item("AXButton", "Lagre"),
        3: Item("AXTextField", "Søk", y: 100)
    ]
    var closed = false
    var failure: FreeglideError?
    var supportFailure: FreeglideError?
    var supported = true
    var beforeSend: StopSignal?
    var changeLabelDuringHit = false
    var entered = false
    var stallBefore = false
    var stallAfter = false
    var code: Int32 = 0
    var attempts: [NativeAction] = []
    var valueReads = 0
    var readLabels = Set<Int>()
    var fronts = 0
    var replaceWindowAt: Int?
    var ranOnMain = false
}

private final class SimulatedAX: AXTransport {
    let state = Mutex(World())
    let release = DispatchSemaphore(value: 0)
    let finished = Mutex(false)

    func change(_ body: (inout World) -> Void) { state.withLock { body(&$0) } }
    var world: World { state.withLock { $0 } }

    private func key(_ ref: AXHandle) throws -> Int {
        guard case .synthetic(let id) = ref else { throw FreeglideError.unavailable }
        return id
    }

    private func item(_ ref: AXHandle) throws -> Item {
        guard let item = try world.items[key(ref)] else { throw FreeglideError.staleTarget }
        return item
    }

    func front() throws -> AXFront {
        change {
            $0.fronts += 1
            if $0.replaceWindowAt == $0.fronts { $0.window = 77 }
            if Thread.isMainThread { $0.ranOnMain = true }
        }
        let data = world
        if let failure = data.failure { throw failure }
        return AXFront(data.process, window: .synthetic(data.window), focus: data.focus.map(AXHandle.synthetic),
                       menuBar: data.bar.map(AXHandle.synthetic))
    }

    func containsWindow(_ window: AXHandle, of process: ProcessIdentity) throws -> Bool {
        guard process == world.process else { throw FreeglideError.staleTarget }
        return !world.closed
    }

    func facts(_ ref: AXHandle, pid: Int32) throws -> AXFacts {
        guard world.process.pid == pid else { throw FreeglideError.staleTarget }
        let item = try item(ref)
        var facts = AXFacts(role: item.role, subrole: item.subrole, frame: item.frame, enabled: item.enabled)
        facts.selected = item.selected
        facts.expanded = item.expanded
        facts.vertical = item.vertical.map(AXHandle.synthetic)
        facts.horizontal = item.horizontal.map(AXHandle.synthetic)
        facts.defaultButton = item.defaultButton.map(AXHandle.synthetic)
        facts.edited = item.edited
        facts.identifier = item.identifier
        facts.hidden = item.hidden
        facts.modal = item.modal
        return facts
    }

    func children(_ ref: AXHandle, limit: Int) throws -> [AXHandle] {
        try item(ref).children.map(AXHandle.synthetic)
    }

    func label(_ ref: AXHandle, facts: AXFacts, dialog: Bool) throws -> String {
        let id = try key(ref)
        change { $0.readLabels.insert(id) }
        return try item(ref).label
    }

    func number(_ ref: AXHandle, facts: AXFacts) throws -> Double? {
        change { $0.valueReads += 1 }
        return try item(ref).number
    }

    func documentToken(_ ref: AXHandle, facts: AXFacts) throws -> Int? { try item(ref).document }

    func contents(_ ref: AXHandle, facts: AXFacts) throws -> FieldContents {
        change { $0.valueReads += 1 }
        return try item(ref).text
    }

    func hit(_ point: CGPoint) throws -> AXHandle {
        guard let id = world.hit else { throw FreeglideError.staleTarget }
        if world.changeLabelDuringHit { change { $0.items[id]?.label = "Slett" } }
        return .synthetic(id)
    }

    func supports(_ action: NativeAction, on ref: AXHandle) throws -> Bool {
        if let error = world.supportFailure { throw error }
        return world.supported
    }

    func send(_ action: NativeAction, to ref: AXHandle, begin: () throws -> Void) throws -> Int32 {
        defer { finished.withLock { $0 = true } }
        change { $0.entered = true }
        if world.stallBefore { _ = release.wait(timeout: .now() + 2) }
        world.beforeSend?.stop()
        try begin()
        change { $0.attempts.append(action) }
        if world.stallAfter { _ = release.wait(timeout: .now() + 2) }
        return world.code
    }
}

private let saveStep = PlanStep(.press(.init(label: "Lagre")), expecting: .activationObserved)
private let fieldStep = PlanStep(.focus(.init(label: "Søk", role: .textField)), expecting: .focused)
private let writeStep = PlanStep(.write(text: "Ø👩🏾‍💻Å", field: nil), expecting: .textInserted)

private struct Rig {
    let ax: SimulatedAX
    let desktop: Desktop

    init(budget: Int = 250, lifetime: Duration = .seconds(15), wait: Duration = .zero) {
        let transport = SimulatedAX()
        self.ax = transport
        self.desktop = Desktop(transport: transport, budgetMS: budget, lifetime: lifetime, observationTime: wait)
    }

    func observe() async throws -> ScreenSnapshot {
        try await desktop.snapshot(for: desktop.frontmost())
    }

    func prepare(_ step: PlanStep = saveStep) async throws -> PreparedAction {
        try await desktop.prepare(step, in: observe())
    }

    func permit(_ step: PlanStep = saveStep, stop: StopSignal = StopSignal(),
                claim: Bool = true) async throws -> ExecutionPermit {
        let permit = try await ExecutionPermit(runID: UUID(), proposal: prepare(step), risk: .green, stop: stop)
        if claim { try permit.claim() }
        return permit
    }
}

@MainActor func checkAccessibility(_ suite: CheckSuite) async {
    await observationChecks(suite)
    await targetingChecks(suite)
    await nativeChecks(suite)
    await insertionChecks(suite)
    await effectChecks(suite)
    await timingChecks(suite)
    await realWindowChecks(suite)
}

@MainActor private func observationChecks(_ suite: CheckSuite) async {
    await suite.check("Permission denied, never on the main thread and never a real screen") {
        let rig = Rig()
        rig.ax.change { $0.failure = .permissionDenied }
        try await expectError(.permissionDenied) { _ = try await rig.desktop.frontmost() }
        try expect(!rig.ax.world.ranOnMain && rig.ax.world.attempts.isEmpty)
    }
    await suite.check("An identical window gets a stable binding, every read gets new aliases") {
        let rig = Rig()
        let a = try await rig.observe()
        let b = try await rig.observe()
        try expect(a.binding == b.binding && a.id != b.id && a.focusedID != b.focusedID)
        try expect(a.binding.pid == 42 && a.binding.launchedAt == 500 && a.binding.bundleID == "test.fixture")
        try expect(a.elements.first?.frame.origin.x == -90)
        try await expectError(.staleTarget) { _ = try await rig.desktop.prepare(saveStep, in: a) }
        rig.ax.change { $0.window = 7; $0.items[7] = $0.items[1] }
        try await expectError(.staleTarget) { _ = try await rig.desktop.snapshot(for: b.binding) }
        try expect(try await rig.desktop.frontmost().windowID != b.binding.windowID)
    }
    await suite.check("Changed PID, reused PID, another app and a forged window number") {
        for identity in [ProcessIdentity(3, 500, "test.fixture"), .init(42, 501, "test.fixture"),
                         .init(42, 500, "test.other")] {
            let rig = Rig()
            let binding = try await rig.desktop.frontmost()
            rig.ax.change { $0.process = identity }
            try await expectError(.staleTarget) { _ = try await rig.desktop.snapshot(for: binding) }
        }
        let rig = Rig()
        _ = try await rig.desktop.frontmost()
        let other = WindowBinding(pid: 42, launchedAt: 500, bundleID: "test.fixture", windowID: UUID())
        try await expectError(.staleTarget) { _ = try await rig.desktop.snapshot(for: other) }
    }
    await suite.check("Switch while the tree is read, empty tree, cycle and missing children") {
        let rig = Rig()
        rig.ax.change { $0.replaceWindowAt = 3 }
        try await expectError(.staleTarget) { _ = try await rig.observe() }
        let second = Rig()
        second.ax.change { $0.focus = nil; $0.items[1]?.children = [] }
        try await expectError(.noMatch) { _ = try await second.prepare() }
        // A window that contains itself, and children that are gone before they are read.
        second.ax.change { $0.items[1]?.children = [1, 2, 900, 2] }
        try expect(try await second.observe().elements.map(\.label) == ["Lagre"])
        _ = try await second.prepare()
    }
    await suite.check("Secure and unknown fields are hidden before label, value and children") {
        for subrole: String? in ["AXSecureTextField", "AXCustomInput", nil] {
            let rig = Rig()
            rig.ax.change {
                $0.focus = 3
                $0.items[3]?.subrole = subrole
                $0.items[3]?.label = "Skjult"
                $0.items[3]?.children = [4]
                $0.items[4] = Item("AXButton", "Skjult")
            }
            let s = try await rig.observe()
            try expect(s.isRestricted && s.elements.last?.isProtected == true && s.elements.last?.label == "")
            try expect(rig.desktop.match(.init(label: "Skjult"), in: s) == .missing)
            try await expectError(.restricted) { _ = try await rig.desktop.prepare(writeStep, in: s) }
            try expect(rig.ax.world.valueReads == 0 && rig.ax.world.readLabels.isDisjoint(with: [3, 4]))
        }
    }
    await suite.check("A protected neighbour is masked, an ordinary control is available and Tab is stopped") {
        let rig = Rig()
        rig.ax.change {
            $0.items[3]?.subrole = "AXSecureTextField"
            $0.items[1]?.children.append(4)
            $0.items[4] = Item("AXButton", "BankID")
        }
        let p = try await rig.prepare()
        try await rig.desktop.validate(p, at: nil)
        try expect(!p.snapshot.isRestricted && p.snapshot.elements[1].label.isEmpty)
        try await expectError(.protectedField) {
            _ = try await rig.prepare(.init(.shortcut(.tab), expecting: .focused))
        }
        try await expectError(.restricted) {
            _ = try await rig.prepare(.init(.press(.init(label: "BankID")), expecting: .activationObserved))
        }
        try expect(rig.ax.world.valueReads == 0 && !rig.ax.world.readLabels.contains(3))
        rig.ax.change { $0.items[1]?.modal = true }
        try expect(try await rig.observe().isRestricted)
    }
    await suite.check("An empty dialog with only an OK button gives no action") {
        let rig = Rig()
        rig.ax.change {
            $0.items[1]?.children.append(7)
            $0.items[7] = Item("AXSheet", "", [8])
            $0.items[8] = Item("AXButton", "OK")
        }
        try expect(try await rig.observe().isRestricted)
    }
    await suite.check("Blocked program, empty dialog and a warning on the default button") {
        let rig = Rig()
        rig.ax.change { $0.process = .init(5, 100, "com.apple.Terminal") }
        try expect(try await rig.observe().elements.isEmpty)
        for step in [saveStep, fieldStep, writeStep, PlanStep(.shortcut(.enter), expecting: .activationObserved),
                     PlanStep(.scroll(.down, count: 1), expecting: .scrolled)] {
            try await expectError(.restricted) { _ = try await rig.prepare(step) }
        }
        try expect(rig.ax.world.readLabels.isEmpty && rig.ax.world.valueReads == 0)
        rig.ax.change {
            $0.process = .init(42, 500, "test.fixture")
            $0.items[1]?.children.append(4)
            $0.items[4] = Item("AXSheet")
        }
        try expect(try await rig.observe().isRestricted)
        rig.ax.change {
            $0.items[1]?.children = [2, 3]
            $0.items[1]?.defaultButton = 2
            $0.items[2]?.label = "Send"
            $0.focus = 3
        }
        let p = try await rig.prepare(.init(.shortcut(.enter), expecting: .activationObserved))
        try expect(p.snapshot.warnings == ["Send"] && p.target?.role == .textField)
        rig.ax.change { $0.items[1]?.defaultButton = nil }
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: nil) }
    }
    await suite.check("Changed text in a confirmation dialog stops the action") {
        let rig = Rig()
        rig.ax.change {
            $0.items[1]?.modal = true
            $0.items[1]?.children.append(4)
            $0.items[4] = Item("AXStaticText", "Kan ikke angres")
        }
        let p = try await rig.prepare()
        try expect(p.snapshot.warnings.contains("Kan ikke angres"))
        rig.ax.change { $0.items[4]?.label = "Slett alt" }
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: nil) }
    }
}

@MainActor private func targetingChecks(_ suite: CheckSuite) async {
    await suite.check("Norwegian characters, canonical Unicode, hidden characters, role and unclear matches") {
        let desktop = Desktop()
        let sample = Sample()
        let items = ["Åpne", "Apne", "Øl", "Ol", "Ære", "Are", "Lagre"].map {
            ScreenElement(role: .button, label: $0, frame: sample.button.frame, isEnabled: true, isProtected: false)
        }
        let screen = ScreenSnapshot(binding: sample.binding, elements: items)
        for (index, key) in ["  A\u{30A}PNE ", "APNE", "ØL", "OL", "ÆRE", "ARE", "LA\u{200B}GRE"].enumerated() {
            try expect(desktop.match(.init(label: key), in: screen) == .unique(items[index]))
        }
        try expect(desktop.match(.init(label: "Lager"), in: screen) == .ambiguous([items[6]]))
        try expect(desktop.match(.init(label: "Lagre", role: .link), in: screen) == .missing)
        for key in ["", " ", "Uten treff"] {
            try expect(desktop.match(.init(label: key), in: screen) == .missing)
        }
    }
    await suite.check("Equal buttons on two displays, reading order and one-based number") {
        let rig = Rig()
        rig.ax.change {
            $0.items[1]?.frame.size.width = 1_800 // One window across two displays.
            $0.items[1]?.children += [4, 5]
            $0.items[4] = Item("AXButton", "Lagre", x: 400, y: -20)
            $0.items[5] = Item("AXButton", "Lagre", x: -800)
        }
        let screen = try await rig.observe()
        guard case .ambiguous(let hits) = rig.desktop.match(.init(label: "Lagre"), in: screen) else {
            throw FreeglideError.ambiguous
        }
        try expect(hits.map(\.frame.minX) == [400, -800, -90])
        for n in [Int.min, -1, 0, 4, Int.max] {
            try expect(rig.desktop.match(.init(label: "Lagre", ordinal: n), in: screen) == .missing)
        }
        try expect(rig.desktop.match(.init(label: "", role: .button, ordinal: 2), in: screen) == .unique(hits[1]))
        try await expectError(.ambiguous) { _ = try await rig.desktop.prepare(saveStep, in: screen) }
        let step = PlanStep(.press(.init(label: "Lagre", ordinal: 2)), expecting: .activationObserved)
        try expect(try await rig.desktop.prepare(step, in: screen).target == hits[1])
        try expect(rig.ax.world.attempts.isEmpty)
    }
    await suite.check("Rejects disabled, unknown, unreadable, almost equal and missing targets") {
        let rig = Rig()
        rig.ax.change { $0.items[2]?.enabled = false }
        try await expectError(.disabled) { _ = try await rig.prepare() }
        let typo = PlanStep(.press(.init(label: "Lagr")), expecting: .activationObserved)
        try await expectError(.ambiguous) { _ = try await rig.prepare(typo) }
        rig.ax.change { $0.items[2]?.role = "AXUnknown" }
        try await expectError(.noMatch) { _ = try await rig.prepare() }
        try await expectError(.unsupported) {
            _ = try await rig.prepare(.init(.shortcut(.space), expecting: .activationObserved))
        }
        rig.ax.change { $0.items[2]?.role = "" }
        try await expectError(.noMatch) { _ = try await rig.prepare() }
        try expect(try await rig.observe().elements.first?.role == .other)
        try expect(rig.ax.world.attempts.isEmpty)
    }
    await suite.check("The whole menu path must be visible, unique and unchanged") {
        let rig = Rig()
        rig.ax.change {
            $0.bar = 10
            $0.items[10] = Item("AXMenuBar", "", [11, 12])
            $0.items[11] = Item("AXMenuBarItem", "Arkiv", [13])
            $0.items[12] = Item("AXMenuBarItem", "Rediger", [14])
            $0.items[13] = Item("AXMenu", "", [15])
            $0.items[14] = Item("AXMenu", "", [16])
            $0.items[15] = Item("AXMenuItem", "Lukk")
            $0.items[16] = Item("AXMenuItem", "Lukk", x: 100)
        }
        let step = PlanStep(.menu(path: ["Rediger", "LUKK"]), expecting: .windowClosed)
        let p = try await rig.prepare(step)
        try expect(p.target?.frame.origin.x == 100 && rig.ax.world.attempts.isEmpty)
        try await expectError(.invalidCommand) {
            _ = try await rig.prepare(.init(.menu(path: ["Lukk"]), expecting: .windowClosed))
        }
        rig.ax.change { $0.items[12]?.label = "Arkiv" }
        try await expectError(.noMatch) { _ = try await rig.prepare(step) }
        try await expectError(.ambiguous) {
            _ = try await rig.prepare(.init(.menu(path: ["Arkiv", "Lukk"]), expecting: .windowClosed))
        }
        rig.ax.change { $0.items[12]?.label = "Rediger"; $0.items[14]?.hidden = true }
        try await expectError(.noMatch) { _ = try await rig.prepare(step) }
    }
    await suite.check("Replaced, moved or changed control and new focus") {
        for change in 0...8 {
            let rig = Rig()
            let p = try await rig.prepare()
            rig.ax.change {
                switch change {
                case 0: $0.items[2]?.label = "Send"
                case 1: $0.items[2]?.frame.origin.x += 1
                case 2: $0.items[2]?.role = "AXLink"
                case 3: $0.items[2]?.enabled = false
                case 4: $0.items[2]?.selected = true
                case 5: $0.focus = 3
                case 6: $0.items[1]?.frame.origin.y += 1
                case 7: $0.items[1]?.children = [3]
                default:
                    $0.items[1]?.children = [4, 3]
                    $0.items[4] = $0.items[2]
                    $0.focus = 4
                }
            }
            try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: nil) }
        }
    }
    await suite.check("Negative Quartz point, overlap, point outside and a forged action") {
        let rig = Rig()
        let p = try await rig.prepare()
        let point = CGPoint(x: -50, y: 45)
        try await rig.desktop.validate(p, at: point)
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: .zero) }
        rig.ax.change { $0.hit = 3 }
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: point) }
        let forged = PreparedAction(step: fieldStep, snapshot: p.snapshot, target: p.target)
        try await expectError(.staleTarget) { try await rig.desktop.validate(forged, at: nil) }
    }
    await suite.check("A label changed during the hit test is caught before delivery") {
        let rig = Rig()
        let p = try await rig.prepare()
        rig.ax.change { $0.changeLabelDuringHit = true }
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: CGPoint(x: -50, y: 45)) }
        try expect(rig.ax.world.attempts.isEmpty)
    }
    await suite.check("An expired card reference is not revived by a check") {
        let rig = Rig(lifetime: .milliseconds(80))
        let p = try await rig.prepare()
        try await Task.sleep(for: .milliseconds(50))
        try await rig.desktop.validate(p, at: nil)
        try await Task.sleep(for: .milliseconds(55))
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: nil) }
        try await Task.sleep(for: .milliseconds(400))
        try expect(try await rig.desktop.frontmost().windowID != p.snapshot.binding.windowID)
    }
}

@MainActor private func nativeChecks(_ suite: CheckSuite) async {
    await suite.check("Only one AXPress per claimed permit, claim is required") {
        let rig = Rig()
        let unclaimed = try await rig.permit(claim: false)
        try expect(await rig.desktop.performNative(unclaimed) == .result(.notSent(.approvalDenied)))
        try expect(unclaimed.dispatchNS == nil)
        let permit = try await rig.permit()
        try expect(await rig.desktop.performNative(permit) == .result(.sent))
        try expect(permit.dispatchNS != nil)
        try expect(await rig.desktop.performNative(permit) == .result(.notSent(.approvalDenied)))
        try expect(rig.ax.world.attempts == [.press])
        try expect(await rig.desktop.verify(permit.proposal) == .unknown)
    }
    await suite.check("Missing support must be proven without an attempt") {
        let rig = Rig()
        let permit = try await rig.permit()
        rig.ax.change { $0.supportFailure = .timeout }
        try expect(await rig.desktop.performNative(permit) == .result(.notSent(.timeout)))
        rig.ax.change { $0.supportFailure = nil; $0.supported = false }
        try expect(await rig.desktop.performNative(permit) == .unsupportedBeforeDispatch)
        rig.ax.change { $0.items[2]?.enabled = false }
        try expect(await rig.desktop.performNative(permit) == .result(.notSent(.staleTarget)))
        try expect(permit.dispatchNS == nil && rig.ax.world.attempts.isEmpty)
    }
    await suite.check("cannotComplete keeps its error code and never dispatches again") {
        let rig = Rig()
        rig.ax.change { $0.code = -25204 }
        let permit = try await rig.permit()
        try expect(await rig.desktop.performNative(permit) == .result(.uncertain(axCode: -25204)))
        try expect(permit.dispatchNS != nil && rig.ax.world.attempts == [.press])
        try expect(await rig.desktop.verify(permit.proposal) == .unknown)
        try expect(rig.ax.world.attempts.count == 1)
    }
    await suite.check("Stop right before the system call, also for focus") {
        let rig = Rig()
        let permit = try await rig.permit(fieldStep)
        rig.ax.change { $0.beforeSend = permit.stop }
        try expect(await rig.desktop.performNative(permit) == .result(.notSent(.cancelled)))
        try expect(permit.dispatchNS == nil && rig.ax.world.attempts.isEmpty)
        let focus = try await rig.permit(fieldStep)
        try expect(await rig.desktop.performNative(focus) == .result(.sent))
        try expect(rig.ax.world.attempts == [.focus])
        try expect(await rig.desktop.verify(focus.proposal) == .unknown)
        rig.ax.change { $0.focus = 3 }
        try expect(await rig.desktop.verify(focus.proposal) == .confirmed)
    }
    await suite.check("Task cancellation opens the wait and blocks a delayed start") {
        let rig = Rig()
        let permit = try await rig.permit()
        rig.ax.change { $0.stallBefore = true }
        let request = Task { await rig.desktop.performNative(permit) }
        let deadline = ContinuousClock.now + .milliseconds(160)
        while !rig.ax.world.entered && .now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        request.cancel()
        let verdict = await request.value
        rig.ax.release.signal()
        let joined = ContinuousClock.now + .seconds(1)
        while !rig.ax.finished.withLock({ $0 }) && .now < joined { try await Task.sleep(for: .milliseconds(1)) }
        try expect(verdict == .result(.notSent(.cancelled)) && rig.ax.finished.withLock { $0 })
        try expect(permit.dispatchNS == nil && rig.ax.world.attempts.isEmpty)
    }
    await suite.check("Hang before and after dispatch, busy queue and no late action") {
        for after in [false, true] {
            let rig = Rig(budget: 60)
            let permit = try await rig.permit()
            rig.ax.change { $0.stallBefore = !after; $0.stallAfter = after }
            let start = ContinuousClock.now
            let result = await rig.desktop.performNative(permit)
            let elapsed = start.duration(to: .now)
            let busy: Bool
            do { _ = try await rig.desktop.frontmost(); busy = false }
            catch { busy = error as? FreeglideError == .busy }
            rig.ax.release.signal()
            let deadline = ContinuousClock.now + .seconds(2)
            while !rig.ax.finished.withLock({ $0 }) && .now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            let joined = rig.ax.finished.withLock { $0 }
            try expect(joined && busy && elapsed < .milliseconds(500))
            try expect(result == (after ? .result(.uncertain(axCode: nil)) : .result(.notSent(.timeout))))
            try expect((permit.dispatchNS != nil) == after && rig.ax.world.attempts.count == (after ? 1 : 0))
        }
    }
}

@MainActor private func insertionChecks(_ suite: CheckSuite) async {
    await suite.check("Cumulative insertion replaces selected text with æøå and emoji") {
        let rig = Rig()
        rig.ax.change {
            $0.focus = 3
            $0.items[3]?.text = FieldContents("A–B", .init(location: 1, length: 1))
        }
        _ = try await rig.observe()
        try expect(rig.ax.world.valueReads == 0)
        let p = try await rig.prepare(writeStep)
        try await rig.desktop.validate(p, at: nil)
        try expect(await rig.desktop.verifyInsertion(p, prefix: "") == .failed(.verificationFailed))
        try expect(await rig.desktop.verifyInsertion(p, prefix: "X") == .failed(.verificationFailed))
        try expect(await rig.desktop.verifyInsertion(p, prefix: "Ø") == .unknown)
        for prefix in ["Ø", "Ø👩🏾‍💻", "Ø👩🏾‍💻Å"] {
            rig.ax.change {
                $0.items[3]?.text = FieldContents("A" + prefix + "B", .init(location: prefix.utf16.count + 1, length: 0))
            }
            try expect(await rig.desktop.verifyInsertion(p, prefix: prefix) == .confirmed)
            try await rig.desktop.validate(p, at: nil)
        }
        try expect(await rig.desktop.verify(p) == .confirmed)
        try expect(await rig.desktop.verifyInsertion(p, prefix: "Ø") == .failed(.verificationFailed))
    }
    await suite.check("Writing requires focus in an ordinary field, a valid selection and an unchanged prior value") {
        let rig = Rig()
        let named = PlanStep(.write(text: "a", field: .init(label: "Søk")), expecting: .textInserted)
        try await expectError(.staleTarget) { _ = try await rig.prepare(named) }
        try await expectError(.protectedField) { _ = try await rig.prepare(writeStep) }
        rig.ax.change { $0.focus = 3; $0.items[3]?.text = .init("a", .init(location: 3, length: 0)) }
        try await expectError(.staleTarget) { _ = try await rig.prepare(named) }
        rig.ax.change { $0.items[3]?.text = .init("a", .init(location: 1, length: 0)) }
        let p = try await rig.prepare(named)
        rig.ax.change { $0.items[3]?.text = .init("b", .init(location: 1, length: 0)) }
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: nil) }
        try expect(await rig.desktop.verifyInsertion(p, prefix: "a") == .failed(.verificationFailed))
        for value in ["", "hei\n"] {
            try await expectError(.invalidCommand) {
                _ = try await rig.prepare(.init(.write(text: value, field: nil), expecting: .textInserted))
            }
        }
    }
    await suite.check("Focus change and new password status between two chunks give zero new value reads") {
        for protect in [false, true] {
            let rig = Rig()
            rig.ax.change { $0.focus = 3 }
            let p = try await rig.prepare(writeStep)
            rig.ax.change { $0.items[3]?.text = .init("Ø", .init(location: 1, length: 0)) }
            try expect(await rig.desktop.verifyInsertion(p, prefix: "Ø") == .confirmed)
            let count = rig.ax.world.valueReads
            rig.ax.change {
                if protect { $0.items[3]?.subrole = "AXSecureTextField" } else { $0.focus = 2 }
            }
            try await expectError(protect ? .restricted : .staleTarget) { try await rig.desktop.validate(p, at: nil) }
            try expect(await rig.desktop.verifyInsertion(p, prefix: "Ø👩🏾‍💻") != .confirmed)
            try expect(await rig.desktop.verify(p) != .confirmed)
            try expect(rig.ax.world.valueReads == count)
        }
    }
}

@MainActor private func effectChecks(_ suite: CheckSuite) async {
    await suite.check("App launch is the only action without a target and requires a new process identity") {
        let rig = Rig()
        rig.ax.change { $0.focus = nil }
        let p = try await rig.prepare(.init(.openApp(bundleID: "test.new"), expecting: .frontmost(bundleID: "test.new")))
        try expect(p.target == nil)
        try await rig.desktop.validate(p, at: nil)
        try await expectError(.staleTarget) { try await rig.desktop.validate(p, at: .zero) }
        try expect(await rig.desktop.verify(p) == .unknown)
        rig.ax.change { $0.process = .init(44, 502, "test.wrong") }
        try expect(await rig.desktop.verify(p) == .unknown)
        rig.ax.change { $0.process = .init(45, 503, "test.new") }
        try expect(await rig.desktop.verify(p) == .confirmed)
        try await expectError(.noMatch) { _ = try await rig.prepare(.init(.shortcut(.space), expecting: .activationObserved)) }
    }
    await suite.check("Activation requires an observable effect on the same object") {
        let rig = Rig()
        rig.ax.change { $0.items[2]?.expanded = false }
        let p = try await rig.prepare()
        rig.ax.change { $0.items[3]?.selected = true; $0.focus = 3 }
        try expect(await rig.desktop.verify(p) == .unknown)
        rig.ax.change { $0.items[2]?.expanded = true }
        try expect(await rig.desktop.verify(p) == .confirmed)
        rig.ax.change { $0.items[2]?.label = "Send" }
        try expect(await rig.desktop.verify(p) == .unknown)
    }
    await suite.check("A checked box and a new tab must have changed") {
        let rig = Rig()
        rig.ax.change { $0.items[2]?.role = "AXCheckBox"; $0.items[2]?.number = 0 }
        let p = try await rig.prepare(.init(saveStep.action, expecting: .selected(true)))
        try expect(p.target?.isSelected == false && p.target?.role == .checkbox)
        try expect(await rig.desktop.verify(p) == .unknown)
        rig.ax.change { $0.items[2]?.number = 1 }
        try expect(await rig.desktop.verify(p) == .confirmed)
        rig.ax.change {
            $0.items[2]?.role = "AXTab"
            $0.items[3]?.role = "AXTab"
            $0.items[3]?.number = 0
        }
        let tab = try await rig.prepare(.init(.shortcut(.nextTab), expecting: .tabChanged))
        try expect(await rig.desktop.verify(tab) == .unknown)
        rig.ax.change { $0.items[2]?.number = 0; $0.items[3]?.number = 1 }
        try expect(await rig.desktop.verify(tab) == .confirmed)
    }
    await suite.check("Tab must move focus, checking a box must be necessary") {
        let rig = Rig()
        let tab = try await rig.prepare(.init(.shortcut(.tab), expecting: .focused))
        try expect(await rig.desktop.verify(tab) == .unknown)
        rig.ax.change { $0.focus = 3 }
        try expect(await rig.desktop.verify(tab) == .confirmed)
        rig.ax.change { $0.items[2]?.role = "AXCheckBox"; $0.items[2]?.number = 1 }
        try await expectError(.invalidPlan) {
            _ = try await rig.prepare(.init(saveStep.action, expecting: .selected(true)))
        }
        try expect(rig.ax.world.attempts.isEmpty)
    }
    await suite.check("Scroll area, wrong direction, right axis and ambiguous area") {
        let rig = Rig()
        rig.ax.change {
            $0.items[1]?.children = [4, 5]
            $0.items[4] = Item("AXScrollArea", "Liste", [2, 3, 6])
            $0.items[4]?.vertical = 6
            $0.items[5] = Item("AXScrollArea", "Liste")
            $0.items[6] = Item("AXScrollBar")
            $0.items[6]?.number = 0.5
        }
        let step = PlanStep(.scroll(.down, count: 2), expecting: .scrolled)
        let p = try await rig.prepare(step)
        try expect(p.target?.role == .scrollArea)
        try expect(await rig.desktop.verify(p) == .unknown)
        rig.ax.change { $0.items[6]?.number = 0.3 }
        try expect(await rig.desktop.verify(p) == .failed(.verificationFailed))
        rig.ax.change { $0.items[6]?.number = 0.7 }
        try expect(await rig.desktop.verify(p) == .confirmed)
        rig.ax.change { $0.focus = nil }
        try await expectError(.ambiguous) { _ = try await rig.prepare(step) }
        try await expectError(.invalidCommand) { _ = try await rig.prepare(.init(.scroll(.left, count: 0), expecting: .scrolled)) }
    }
    await suite.check("A new or vanished control must be unambiguous in the right window") {
        let rig = Rig()
        let query = ElementQuery(label: "Fullført")
        let p = try await rig.prepare(.init(saveStep.action, expecting: .appeared(query)))
        try expect(await rig.desktop.verify(p) == .unknown)
        rig.ax.change { $0.items[1]?.children.append(4); $0.items[4] = Item("AXButton", "Fullført") }
        try expect(await rig.desktop.verify(p) == .confirmed)
        let gone = try await rig.prepare(.init(saveStep.action, expecting: .disappeared(query)))
        try expect(await rig.desktop.verify(gone) == .unknown)
        rig.ax.change { $0.items[4]?.label = "Pågår" }
        try expect(await rig.desktop.verify(gone) == .unknown)
        rig.ax.change { $0.items[1]?.children = [2, 3] }
        try expect(await rig.desktop.verify(gone) == .confirmed)
        rig.ax.change { $0.window = 7 }
        try expect(await rig.desktop.verify(gone) == .unknown)
    }
    await suite.check("Document, navigation, zoom and closing require their own evidence") {
        let rig = Rig()
        rig.ax.change {
            $0.items[1]?.edited = true
            $0.items[1]?.document = 12
            $0.items[1]?.children.append(5)
            $0.items[5] = Item("AXSlider")
            $0.items[5]?.identifier = "zoomLevel"
            $0.items[5]?.number = 1
        }
        let document = try await rig.prepare(.init(saveStep.action, expecting: .documentChanged))
        try expect(await rig.desktop.verify(document) == .unknown)
        rig.ax.change { $0.items[1]?.edited = false }
        try expect(await rig.desktop.verify(document) == .confirmed)
        let back = try await rig.prepare(.init(.shortcut(.back), expecting: .navigationChanged))
        try expect(await rig.desktop.verify(back) == .unknown)
        rig.ax.change { $0.items[1]?.document = 13 }
        try expect(await rig.desktop.verify(back) == .confirmed)
        let zoom = try await rig.prepare(.init(.shortcut(.zoomIn), expecting: .zoomChanged))
        try expect(await rig.desktop.verify(zoom) == .unknown)
        rig.ax.change { $0.items[5]?.number = 1.2 }
        try expect(await rig.desktop.verify(zoom) == .confirmed)
        let close = try await rig.prepare(.init(.shortcut(.closeWindow), expecting: .windowClosed))
        rig.ax.change { $0.window = 8 }
        try expect(await rig.desktop.verify(close) == .unknown)
        rig.ax.change { $0.closed = true }
        try expect(await rig.desktop.verify(close) == .confirmed)
    }
    await suite.check("A bounded wait catches a delayed effect without a second press") {
        let rig = Rig(wait: .milliseconds(300))
        rig.ax.change { $0.items[2]?.expanded = false }
        let permit = try await rig.permit()
        try expect(await rig.desktop.performNative(permit) == .result(.sent))
        let change = Task {
            try await Task.sleep(for: .milliseconds(55))
            rig.ax.change { $0.items[2]?.expanded = true }
        }
        let result = await rig.desktop.verify(permit.proposal)
        try await change.value
        try expect(result == .confirmed && rig.ax.world.attempts == [.press])
    }
}

@MainActor private func timingChecks(_ suite: CheckSuite) async {
    await suite.check("Warm lookup, search and full observation with 100 synthetic controls") {
        let rig = Rig()
        rig.ax.change {
            for id in 4...101 {
                $0.items[1]?.children.append(id)
                $0.items[id] = Item("AXButton", "Knapp \(id)")
            }
        }
        _ = try await rig.observe()
        var lookup = [Double](), match = [Double](), snapshot = [Double]()
        let query = ElementQuery(label: "Lagre")
        for _ in 0..<50 {
            let start = DispatchTime.now().uptimeNanoseconds
            let binding = try await rig.desktop.frontmost()
            let middle = DispatchTime.now().uptimeNanoseconds
            let screen = try await rig.desktop.snapshot(for: binding)
            let end = DispatchTime.now().uptimeNanoseconds
            let found = rig.desktop.match(query, in: screen)
            let done = DispatchTime.now().uptimeNanoseconds
            guard case .unique = found, screen.elements.count == 100 else { throw FreeglideError.noMatch }
            lookup.append(Double(middle - start) / 1e6)
            snapshot.append(Double(end - middle) / 1e6)
            match.append(Double(done - end) / 1e6)
        }
        for (name, data) in [("Oppslag", lookup), ("Søk", match), ("Observasjon", snapshot)] {
            let sorted = data.sorted()
            print(String(format: "    %@, n=50, p50 %.3f ms, p95 %.3f ms", name, sorted[24], sorted[47]))
        }
    }
}
