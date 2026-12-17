import ApplicationServices
import Foundation
import FreeglideAccessibility
import FreeglideCore
import FreeglideLanguage

/// The app's own reader against windows with the faults of real ones.
@MainActor struct Live {
    let ax: LiveWindow
    let desktop: Desktop

    init(wait: Duration = .milliseconds(150), lifetime: Duration = .seconds(25),
         _ build: (inout LiveState) -> Void) {
        ax = LiveWindow(build)
        desktop = Desktop(transport: ax, budgetMS: 1_400, lifetime: lifetime, observationTime: wait)
    }

    func observe(_ step: PlanStep? = nil) async throws -> ScreenSnapshot {
        try await desktop.snapshot(for: desktop.frontmost(), toward: step)
    }

    func prepare(_ step: PlanStep) async throws -> PreparedAction {
        try await desktop.prepare(step, in: observe(step))
    }

    /// The whole route to the press, without the approval card.
    func press(_ step: PlanStep) async throws -> (result: PressResult, proposal: PreparedAction) {
        let proposal = try await prepare(step)
        let permit = try ExecutionPermit(runID: UUID(), proposal: proposal, risk: .green, stop: StopSignal())
        try permit.claim()
        return (await desktop.performNative(permit), proposal)
    }

    /// The risk when the user says this, judged by the same policy as in the app.
    func risk(_ proposal: PreparedAction, _ said: String = "trykk meld deg på") -> RiskLevel? {
        let language = NorwegianLanguage()
        switch language.parse(said, in: proposal.snapshot) {
        case .reflex(let step), .look(let step):
            return language.risk(for: PreparedAction(step: step, snapshot: proposal.snapshot,
                                                     target: proposal.target), command: said)
        default: return nil
        }
    }
}

func tap(_ label: String) -> PlanStep { PlanStep(.press(.init(label: label)), expecting: .activationObserved) }
func choose(_ path: String...) -> PlanStep { PlanStep(.menu(path: path), expecting: .activationObserved) }
func open(_ id: String) -> PlanStep { PlanStep(.openApp(bundleID: id), expecting: .frontmost(bundleID: id)) }
let scrollDown = PlanStep(.scroll(.down, count: 1), expecting: .scrolled)
let enterKey = PlanStep(.shortcut(.enter), expecting: .activationObserved)
let dictate = PlanStep(.write(text: "Blåbær", field: nil), expecting: .textInserted)

extension ScreenElement {
    var middle: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

@MainActor func realWindowChecks(_ suite: CheckSuite) async {
    await faultChecks(suite)
    await sizeChecks(suite)
    await fieldChecks(suite)
    await reachChecks(suite)
    await liveChecks(suite)
    await consequenceChecks(suite)
    await wholeRouteChecks(suite)
}

// MARK: One bad element never rejects the window

@MainActor private func faultChecks(_ suite: CheckSuite) async {
    await suite.check("Finder, Calculator and TextEdit are read even when attributes answer -25200") {
        let finder = Live { $0.finder() }
        try await finder.desktop.validate(finder.prepare(tap("Tilbake")), at: nil)
        let calculator = Live { $0.calculator() }
        try await calculator.desktop.validate(calculator.prepare(tap("Pluss")), at: nil)
        let editor = Live { $0.textEdit() }
        let scroll = try await editor.prepare(scrollDown)
        try await editor.desktop.validate(scroll, at: scroll.target?.middle)
        let write = try await editor.prepare(dictate)
        try await editor.desktop.validate(write, at: nil)
    }
    await suite.check("An error on one attribute only affects its own element") {
        for name in AXAttributes.structural + [kAXTitleAttribute, kAXChildrenAttribute] {
            for code in [AXError.failure, .notImplemented, .illegalArgument] {
                let live = Live { state in
                    state.page(links: 20)
                    state.items[state.find("Sak 5")]?.errors = [name: code]
                }
                try await live.desktop.validate(live.prepare(tap("Meld deg på")), at: nil)
                try await live.desktop.validate(live.prepare(tap("Sak 6")), at: nil)
            }
        }
        for failure in [FreeglideError.unavailable, .staleTarget, .unsupported] {
            let live = Live { state in
                state.page(links: 20)
                state.items[state.find("Sak 5")]?.failure = failure
            }
            _ = try await live.prepare(tap("Meld deg på"))
            try expect(!(try await live.observe().elements.contains { $0.label == "Sak 5" }))
        }
    }
    await suite.check("Unreadable content gives a question, an unknown field kind is still blocked") {
        let live = Live { state in
            state.page(links: 20)
            state.items[state.find("Sak 5")]?.failure = .unavailable
        }
        let proposal = try await live.prepare(tap("Meld deg på"))
        try expect(proposal.snapshot.elements.contains { $0.isProtected && $0.role == .other })
        try expect(live.risk(proposal) == .yellow)
        live.ax.change { state in
            state.items[state.find("Sak 5")]?.failure = nil
            state.focus = state.find("Navn")
            state.items[state.find("Navn")]?.errors = [kAXSubroleAttribute: .failure]
        }
        try expect(try await live.observe().isRestricted)
        try await expectError(.restricted) { _ = try await live.prepare(dictate) }
        try expect(live.ax.now.valuesRead.isEmpty)
    }
    await suite.check("Missing permission and an app that has stopped still abort") {
        for error in [FreeglideError.permissionDenied, .timeout] {
            let live = Live { state in
                state.page(links: 20)
                for (id, item) in state.items where item.role == "AXLink" { state.items[id]?.failure = error }
            }
            try await expectError(error) { _ = try await live.observe() }
        }
    }
    await suite.check("An app that was asleep and answers late once is still read in full") {
        let live = Live { state in
            state.calculator()
            for name in ["1", "Pluss"] { state.items[state.find(name)]?.naps = 1 }
        }
        let proposal = try await live.prepare(tap("Pluss"))
        try expect(!proposal.snapshot.elements.contains(where: \.isProtected) && live.risk(proposal, "trykk pluss") == .green)
    }
    await suite.check("Focus that settles while reading does not stop the first command") {
        let live = Live { state in
            state.calculator()
            state.focus = state.find("2")
            state.restless = [state.find("3")]
        }
        try await live.desktop.validate(live.prepare(tap("Pluss")), at: nil)
        // Only once. A focus that keeps moving, or another window, is a window that changed.
        let moving = Live { state in
            state.calculator()
            state.restless = (0..<80).map { 2 + $0 % 13 }
        }
        try await expectError(.staleTarget) { _ = try await moving.observe() }
    }
    await suite.check("Zero width, negative and infinite frames are skipped, their children are kept") {
        let frames = [CGRect(x: 300, y: 130, width: 0, height: 650), CGRect(x: 0, y: 0, width: 500, height: 0),
                      CGRect(x: CGFloat.nan, y: 0, width: 5, height: 5), CGRect(x: 0, y: 0, width: 1e12, height: 5),
                      CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 5)]
        for frame in frames {
            let live = Live { state in
                state.finder()
                state.items[state.parents[state.find("Tilbake")] ?? 0]?.frame = frame
                state.add(Element("AXButton", "Uten flate", frame), to: 1)
            }
            let proposal = try await live.prepare(tap("Tilbake"))
            try await live.desktop.validate(proposal, at: proposal.target?.middle)
            try await expectError(.unsupported) { _ = try await live.prepare(tap("Uten flate")) }
        }
    }
}

// MARK: Large windows

@MainActor private func sizeChecks(_ suite: CheckSuite) async {
    await suite.check("Finder with 900 files, a Slack-like tree of depth 70 and a long web page") {
        let finder = Live { $0.finder(files: 900) }
        let back = try await finder.prepare(tap("Tilbake"))
        try await finder.desktop.validate(back, at: nil)
        try expect(finder.ax.now.items.count > 8_000)
        // Rows out of view are known to exist. They are not reported as unknown content.
        try expect(!back.snapshot.elements.contains(where: \.isProtected) && finder.risk(back, "trykk tilbake") == .green)
        let chat = Live { $0.page(links: 600, nesting: 70, app: "com.tinyspeck.slackmacgap") }
        let first = try await chat.prepare(tap("Sak 3"))
        try await chat.desktop.validate(first, at: first.target?.middle)
        let page = Live { $0.page(links: 1_000); $0.items[$0.find("Sak 900")]?.title = "Personvern" }
        let scroll = try await page.prepare(scrollDown)
        try await page.desktop.validate(scroll, at: scroll.target?.middle)
        // Below the fold: a warning sign for the risk, never a target by name.
        try await expectError(.noMatch) { _ = try await page.prepare(tap("Personvern")) }
        try expect(try await page.observe().elements.contains { $0.label == "Personvern" && $0.role == .other })
    }
    await suite.check("A slow app with 15,000 elements is read within the deadline, visible parts first") {
        let live = Live { $0.page(links: 5_000); $0.delay = 90 }
        let clock = ContinuousClock()
        var proposal: PreparedAction?
        let time = try await clock.measure { proposal = try await live.prepare(tap("Meld deg på")) }
        try expect(time < .seconds(2), "Took \(time)")
        try expect(proposal?.snapshot.elements.contains(where: \.isProtected) == false)
        print(String(format: "    Treg nettside, %d elementer, %.0f ms", live.ax.now.items.count, time / .milliseconds(1)))
    }
    await suite.check("When it cannot read everything visible, the app asks first") {
        let live = Live { state in
            state.page(links: 2)
            for index in 0..<9_000 {
                let frame = CGRect(x: 120 + index % 90 * 10, y: 300 + index / 90 * 4, width: 9, height: 3)
                state.add(Element("AXButton", "Rute \(index)", frame), to: 1)
            }
            state.delay = 90
        }
        let proposal = try await live.prepare(tap("Meld deg på"))
        try expect(proposal.snapshot.elements.contains { $0.isProtected } && live.risk(proposal) == .yellow)
        let screen = try await live.observe(open("com.apple.calculator"))
        try expect(screen.elements.isEmpty)
    }
    await suite.check("Focus and dialog are read first, also when the rest of the window is too large") {
        let live = Live { state in
            state.page(links: 9_000)
            state.focus = state.find("Sak 8990")
            state.sheet("Arkivere?", "Dette flytter saken.")
            let button = Element("AXButton", "Arkiver", CGRect(x: 320, y: 300, width: 80, height: 24))
            state.add(button, to: state.find("Arkivere?"))
            state.delay = 90
        }
        let proposal = try await live.prepare(tap("Arkiver"))
        try expect(proposal.snapshot.warnings.contains("Dette flytter saken."))
        try expect(proposal.snapshot.focusedID != nil)
        try await expectError(.restricted) { _ = try await live.prepare(tap("Sak 1")) }
    }
    await suite.check("A web view that builds its tree after the first request is waited for") {
        let live = Live { state in
            state.page(links: 20)
            let web = state.focus ?? 0
            state.lazy[web] = state.items[web]?.children
            state.items[web]?.children = []
            state.focus = nil
        }
        _ = try await live.prepare(tap("Meld deg på"))
        // A pane that simply is empty costs a short wait once, and never a timeout.
        let empty = Live { state in
            state.page(links: 2)
            let web = state.focus ?? 0
            state.items[web]?.children = []
        }
        let clock = ContinuousClock()
        try expect(try await clock.measure { _ = try await empty.observe() } < .milliseconds(600))
        try expect(try await clock.measure { _ = try await empty.observe() } < .milliseconds(100))
    }
}

// MARK: Fields and focus

@MainActor private func fieldChecks(_ suite: CheckSuite) async {
    await suite.check("An ordinary field without a subrole (-25212) can be written to, password fields and secure input are blocked") {
        let live = Live { $0.page(links: 5); $0.focus = $0.find("Navn") }
        let proposal = try await live.prepare(dictate)
        try await live.desktop.validate(proposal, at: nil)
        try expect(live.risk(proposal, "skriv blåbær") == .green)
        let reads = live.ax.now.valuesRead.count
        live.ax.change { $0.secureInput = true }
        try await expectError(.restricted) { try await live.desktop.validate(proposal, at: nil) }
        try expect(try await live.observe().isRestricted)
        live.ax.change { $0.secureInput = false; $0.items[$0.find("Navn")]?.subrole = "AXSecureTextField" }
        try expect(try await live.observe().isRestricted)
        try expect(live.ax.now.valuesRead.count == reads)
    }
    await suite.check("A search field with suggestions has focus: presses ask, text and keys stop, nothing is read") {
        let live = Live { state in
            state.page(links: 5)
            var box = Element("AXComboBox", "Søk", CGRect(x: 500, y: 300, width: 300, height: 24))
            box.value = "hemmelig"
            state.focus = state.add(box, to: state.parents[state.find("Navn")])
        }
        let proposal = try await live.prepare(tap("Meld deg på"))
        try await live.desktop.validate(proposal, at: nil)
        try expect(live.risk(proposal) == .yellow)
        for step in [dictate, enterKey] {
            try await expectError(.protectedField) { _ = try await live.prepare(step) }
        }
        let box = live.ax.now.focus ?? 0
        try expect(live.ax.now.valuesRead.isEmpty && !live.ax.now.labelsRead.contains(box))
        live.ax.change { $0.secureInput = true }
        try expect(try await live.observe().isRestricted)
    }
    await suite.check("Focus outside the tree does not stop buttons, but stops keys, text and hidden passwords") {
        let live = Live { $0.calculator() }
        try await live.desktop.validate(live.prepare(tap("Er lik")), at: nil)
        for step in [dictate, enterKey] {
            try await expectError(.noMatch) { _ = try await live.prepare(step) }
        }
        live.ax.change { state in
            state.focus = state.add(Element("AXTextField", "", CGRect(x: 0, y: 0, width: 50, height: 20),
                                            subrole: "AXSecureTextField"))
        }
        try expect(try await live.observe().isRestricted)
    }
}

// MARK: Menus, apps and points

@MainActor private func reachChecks(_ suite: CheckSuite) async {
    await suite.check("A menu choice in a closed menu is found without opening it") {
        func build(_ state: inout LiveState) {
            state.textEdit()
            state.menus([("Arkiv", ["Nytt", "Lagre", "Eksporter"]), ("Rediger", ["Angre"])])
        }
        let live = Live(build)
        let save = choose("Arkiv", "Lagre")
        let proposal = try await live.prepare(save)
        try expect(proposal.target?.menuPath == ["Arkiv", "Lagre"] && proposal.target?.role == .menuItem)
        try await live.desktop.validate(proposal, at: nil)
        let item = live.ax.now.find("Lagre")
        live.ax.change { $0.items[item]?.enabled = false }
        try await expectError(.staleTarget) { try await live.desktop.validate(proposal, at: nil) }
        try await expectError(.disabled) { _ = try await live.prepare(save) }
        live.ax.change { $0.items[item]?.enabled = true }
        try expect(try await live.press(save).result == .result(.sent))
        try expect(live.ax.now.presses == [item])
        // Only the named path is looked up, and only for a menu command.
        try expect(!live.ax.now.labelsRead.contains(live.ax.now.find("Angre")))
        for step in [choose("Rediger", "Lagre"), choose("Arkiv", "Angre"), choose("Arkiv", "Send")] {
            try await expectError(.noMatch) { _ = try await live.prepare(step) }
        }
        try expect(!(try await live.observe().elements.contains { $0.role == .menuItem }))
        live.ax.change { state in
            let menu = state.parents[item] ?? 0
            state.add(Element("AXMenuItem", "Lagre", .zero), to: menu)
        }
        try await expectError(.ambiguous) { _ = try await live.prepare(save) }
    }
    await suite.check("An app already in front is confirmed as opened") {
        let live = Live { $0.calculator() }
        let proposal = try await live.prepare(open("com.apple.calculator"))
        try await live.desktop.validate(proposal, at: nil)
        try expect(await live.desktop.verify(proposal) == .confirmed)
        live.ax.change { $0.window = nil }
        try expect(await live.desktop.verify(proposal) == .unknown)
        live.ax.change { $0.window = 1 }
        try expect(await live.desktop.verify(proposal) == .confirmed)
    }
    await suite.check("From Terminal, Settings and the desktop another app can be opened, nothing is read") {
        for id in ["com.apple.Terminal", "com.apple.systempreferences"] {
            let live = Live { $0.page(); $0.process = .init(42, 500, id) }
            let proposal = try await live.prepare(open("com.apple.Safari"))
            try await live.desktop.validate(proposal, at: nil)
            for step in [tap("Meld deg på"), scrollDown, dictate, enterKey, choose("Arkiv", "Lagre")] {
                try await expectError(.restricted) { _ = try await live.prepare(step) }
            }
            try expect(live.ax.now.questions == 0)
            live.ax.change { $0.process = .init(50, 900, "com.apple.Safari") }
            let again = try await live.prepare(open("com.apple.Safari"))
            try expect(await live.desktop.verify(again) == .confirmed)
        }
        // Finder answers with the desktop, and other apps with nothing, when no window is open.
        for build in [{ (state: inout LiveState) in state.finder(); state.items[1]?.role = "AXScrollArea" },
                      { (state: inout LiveState) in state.calculator(); state.window = nil }] {
            let live = Live(build)
            try await live.desktop.validate(live.prepare(open("com.apple.Safari")), at: nil)
            try await expectError(.noMatch) { _ = try await live.prepare(tap("Tilbake")) }
        }
    }
    await suite.check("Scrolling accepts a row, text and group inside the area, but not what lies on top") {
        for build in [{ (state: inout LiveState) in state.finder() }, { (state: inout LiveState) in state.page() },
                      { (state: inout LiveState) in state.textEdit() }] {
            let live = Live(build)
            let proposal = try await live.prepare(scrollDown)
            guard let point = proposal.target?.middle, let frame = proposal.target?.frame else {
                throw FreeglideError.noMatch
            }
            try await live.desktop.validate(proposal, at: point)
            live.ax.change { $0.cover = CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10) }
            try await expectError(.staleTarget) { try await live.desktop.validate(proposal, at: point) }
            let free = CGPoint(x: frame.midX, y: frame.minY + frame.height / 4)
            try await live.desktop.validate(proposal, at: free)
            // A popover in the same app takes the wheel instead.
            live.ax.change { state in
                state.cover = nil
                state.add(Element("AXPopover", "", frame), to: 1)
            }
            try await expectError(.staleTarget) { try await live.desktop.validate(proposal, at: point) }
        }
        let nested = Live { state in
            state.page()
            let web = state.focus ?? 0
            state.add(Element("AXScrollArea", "", CGRect(x: 400, y: 300, width: 400, height: 300)), to: web)
        }
        let proposal = try await nested.prepare(scrollDown)
        try await expectError(.staleTarget) { try await nested.desktop.validate(proposal, at: proposal.target?.middle) }
    }
    await suite.check("A click accepts the text on the button, but not another button inside it") {
        let live = Live { state in
            state.page()
            let button = state.find("Meld deg på")
            state.add(Element("AXStaticText", "", state.items[button]?.frame), to: button)
        }
        let proposal = try await live.prepare(tap("Meld deg på"))
        try await live.desktop.validate(proposal, at: proposal.target?.middle)
        live.ax.change { state in
            let button = state.find("Meld deg på")
            state.add(Element("AXButton", "Lukk", state.items[button]?.frame), to: button)
        }
        try await expectError(.staleTarget) {
            try await live.desktop.validate(proposal, at: proposal.target?.middle)
        }
    }
    await suite.check("Scrolling without a scroll bar is confirmed when the content moved the right way") {
        let live = Live { state in
            state.page(app: "com.microsoft.edgemac")
            for id in state.items.keys { state.items[id]?.vertical = nil }
        }
        let proposal = try await live.prepare(scrollDown)
        func move(_ distance: Double) {
            live.ax.change { state in
                for (id, item) in state.items where ["AXGroup", "AXLink", "AXStaticText"].contains(item.role) {
                    if state.parents[state.parents[id] ?? 0] != 1 { state.items[id]?.frame?.origin.y -= distance }
                }
            }
        }
        try expect(await live.desktop.verify(proposal) == .unknown)
        move(40)
        try expect(await live.desktop.verify(proposal) == .confirmed)
        move(-80)
        try expect(await live.desktop.verify(proposal) == .failed(.verificationFailed))
    }
}
