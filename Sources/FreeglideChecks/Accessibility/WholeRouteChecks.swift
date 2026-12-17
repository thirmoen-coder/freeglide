import CoreGraphics
import Foundation
import FreeglideAccessibility
import FreeglideAgent
import FreeglideCore
import FreeglideInput
import FreeglideLanguage
import Synchronization

/// Keys, wheel and app launches that land in the same window as the reader sees.
private struct LiveHands: EventTransport, KeyboardLayout, AppRegistry {
    let ax: LiveWindow

    func candidates(for bundleID: String) -> [URL] { [URL(filePath: "/Test/\(bundleID).app")] }
    func launch(_ url: URL, bundleID: String, from binding: WindowBinding, begin: () throws -> Void) throws {
        try begin()
        ax.change {
            $0 = LiveState()
            $0.calculator()
            $0.process = .init(77, 900, bundleID)
        }
    }
    func current() -> KeyMap { KeyMap { _, _ in nil } }
    func isVisible(_ point: CGPoint) -> Bool { true }
    func preflight(_ binding: WindowBinding) throws {
        guard ax.now.process.pid == binding.pid else { throw FreeglideError.staleTarget }
    }
    func post(_ event: CGEvent, to pid: Int32) {
        guard event.type == .scrollWheel else { return }
        ax.change { state in
            for (id, item) in state.items where item.role == "AXScrollBar" { state.items[id]?.number = 0.4 }
        }
    }
}

@MainActor private func say(_ text: String, _ build: (inout LiveState) -> Void) async throws
    -> (outcome: AgentOutcome, state: LiveState) {
    let ax = LiveWindow(build)
    let hands = LiveHands(ax: ax)
    let desktop = Desktop(transport: ax)
    let store = MemoryStore()
    let agent = Coordinator(language: NorwegianLanguage(), desktop: desktop,
                            input: DesktopInput(desktop: desktop, events: hands, keyboard: hands, apps: hands),
                            planner: FakePlanner([]), recipes: store, log: store)
    let command = Command(text: text, source: .speech, binding: try await desktop.frontmost())
    // Nobody says yes to a card here. Only green commands can finish.
    let outcome = await agent.run(command, stop: StopSignal()) { _, event in
        if case .approval(let card) = event {
            await agent.respond(ApprovalResponse(id: card.id, runID: card.runID, accepted: false))
        }
    }
    return (outcome, ax.now)
}

/// Like `say`, with saved recipes, an answer for every card and what the agent reported.
@MainActor private func run(_ text: String, approve: Bool = false, recipes: [Recipe] = [],
                            _ build: (inout LiveState) -> Void) async throws
    -> (outcome: AgentOutcome, state: LiveState, cards: Int, events: [AgentEvent]) {
    let ax = LiveWindow(build)
    let hands = LiveHands(ax: ax)
    let desktop = Desktop(transport: ax)
    let store = MemoryStore()
    for recipe in recipes { await store.save(recipe) }
    let agent = Coordinator(language: NorwegianLanguage(), desktop: desktop,
                            input: DesktopInput(desktop: desktop, events: hands, keyboard: hands, apps: hands),
                            planner: FakePlanner([]), recipes: store, log: store)
    let command = Command(text: text, source: .speech, binding: try await desktop.frontmost())
    let seen = Mutex<(cards: Int, events: [AgentEvent])>((0, []))
    let outcome = await agent.run(command, stop: StopSignal()) { _, event in
        seen.withLock { $0.events.append(event) }
        if case .approval(let card) = event {
            seen.withLock { $0.cards += 1 }
            await agent.respond(ApprovalResponse(id: card.id, runID: card.runID, accepted: approve))
        }
    }
    let (cards, events) = seen.withLock { ($0.cards, $0.events) }
    return (outcome, ax.now, cards, events)
}

/// TextEdit with closed menus and extra buttons under the text. A press opens a new window title.
private func editor(_ state: inout LiveState, buttons: [String] = []) {
    state.textEdit()
    state.menus([("Arkiv", ["Nytt", "Lagre", "Slett", "Blokker"]), ("Rediger", ["Angre"])])
    let window = state.items[1]?.frame ?? .zero
    for (index, name) in buttons.enumerated() {
        let frame = CGRect(x: window.minX + 20 + Double(index) * 130, y: window.minY + 40, width: 120, height: 24)
        state.add(Element("AXButton", name, frame), to: 1)
    }
    state.onPress = { state in state.items[state.window ?? 0]?.title = "Uten navn \(state.presses.count + 1)" }
}

private func press(_ label: String) -> PlanStep {
    PlanStep(.press(ElementQuery(label: label)), expecting: .activationObserved)
}

/// The words, the policy, the agent, the reader and the input service together.
@MainActor func wholeRouteChecks(_ suite: CheckSuite) async {
    await suite.check("Whole route: one press in Finder with 900 files, in Calculator and on a long web page") {
        let windows: [(String, (inout LiveState) -> Void)] = [
            ("trykk tilbake", { $0.finder(files: 900) }), ("trykk pluss", { $0.calculator() }),
            ("trykk meld deg på", { $0.page(links: 3_000) })
        ]
        for (text, build) in windows {
            let (outcome, state) = try await say(text) {
                build(&$0)
                $0.onPress = { state in state.items[state.window ?? 0]?.title = "Et nytt sted" }
            }
            try expect(outcome == .completed(steps: 1), "\(text): \(outcome)")
            try expect(state.presses.count == 1)
        }
    }
    await suite.check("Whole route: «rull ned» in Finder with file rows under the pointer") {
        let (outcome, state) = try await say("rull ned") { $0.finder(files: 900) }
        try expect(outcome == .completed(steps: 1), "\(outcome)")
        try expect(state.presses.isEmpty)
    }
    await suite.check("Whole route: «åpne Kalkulator» from Terminal, Settings and an unreadable app") {
        for id in ["com.apple.Terminal", "com.apple.systempreferences", "com.example.app"] {
            let (outcome, state) = try await say("åpne Kalkulator") {
                $0.page()
                $0.process = .init(42, 500, id)
            }
            try expect(outcome == .completed(steps: 1), "\(id): \(outcome)")
            try expect(state.process.bundleID == "com.apple.calculator")
        }
    }
    await suite.check("Whole route: a press in Terminal gives no action") {
        let (outcome, state) = try await say("trykk meld deg på") {
            $0.page()
            $0.process = .init(42, 500, "com.apple.Terminal")
        }
        try expect(outcome != .completed(steps: 1))
        try expect(state.presses.isEmpty && state.questions == 0)
    }
    await suite.check("«åpne Kalkulator» when Calculator is already in front is done, not uncertain") {
        let (outcome, state, cards, _) = try await run("åpne Kalkulator") { $0.calculator() }
        try expect(outcome == .completed(steps: 1), "\(outcome)")
        // Not started again.
        try expect(state.process.pid == 42 && cards == 0)
    }
    await suite.check("«velg Nytt i Arkiv-menyen» chooses the item in the closed menu") {
        let (outcome, state, cards, _) = try await run("velg Nytt i Arkiv-menyen") { editor(&$0) }
        try expect(outcome == .completed(steps: 1), "\(outcome)")
        try expect(state.presses == [state.find("Nytt")] && cards == 0, "\(state.presses)")
    }
    await suite.check("A menu item gets the same card as a press on the same text") {
        // Red without a readable consequence: no card and no press, for the menu and the button alike.
        let menu = try await run("velg Slett i Arkiv-menyen") { editor(&$0) }
        let button = try await run("trykk Slett") { editor(&$0, buttons: ["Slett"]) }
        for result in [menu, button] {
            try expect(result.outcome == .failed(.cardUnavailable), "\(result.outcome)")
            try expect(result.state.presses.isEmpty && result.cards == 0)
        }
        // Yellow: one card. No means no press, yes means exactly one.
        for approve in [false, true] {
            let menu = try await run("velg Blokker i Arkiv-menyen", approve: approve) { editor(&$0) }
            let button = try await run("trykk Blokker", approve: approve) { editor(&$0, buttons: ["Blokker"]) }
            try expect(menu.cards == 1 && button.cards == 1, "\(menu.cards) and \(button.cards) cards")
            try expect(menu.state.presses.count == (approve ? 1 : 0) && button.state.presses.count == (approve ? 1 : 0))
            try expect(approve ? menu.outcome == .completed(steps: 1) : menu.outcome == .failed(.approvalDenied),
                       "\(menu.outcome)")
        }
    }
    await suite.check("A recipe with two presses that change the window finishes with two confirmed steps") {
        let recipe = Recipe(name: "Regn", bundleID: "com.apple.calculator", steps: [press("Pluss"), press("Er lik")])
        func calculator(_ state: inout LiveState, from: Int) {
            state.calculator()
            state.onPress = { state in
                guard state.presses.count >= from else { return }
                for (id, item) in state.items where item.role == "AXStaticText" {
                    state.items[id]?.value = "\(state.presses.count)"
                }
            }
        }
        let both = try await run("kjør oppskrift Regn", recipes: [recipe]) { calculator(&$0, from: 1) }
        try expect(both.outcome == .completed(steps: 2), "\(both.outcome)")
        try expect(both.state.presses.count == 2)
        try expect(both.events.filter { $0 == .delivered }.count == 2)
        try expect(both.events.filter { $0 == .verified(.confirmed) }.count == 2)
        // The first press changes nothing that can be seen. The recipe goes on, but ends uncertain.
        let silent = try await run("kjør oppskrift Regn", recipes: [recipe]) { calculator(&$0, from: 2) }
        try expect(silent.outcome == .uncertain, "\(silent.outcome)")
        try expect(silent.state.presses.count == 2)
        let verdicts = silent.events.compactMap { if case .verified(let v) = $0 { v } else { nil } }
        try expect(verdicts == [.unknown, .confirmed], "\(verdicts)")
    }
    await suite.check("«trykk Lagre» with «Lagre utkast» and «Lagre kopi» names both, without numbers") {
        let (outcome, state, cards, _) = try await run("trykk Lagre") {
            editor(&$0, buttons: ["Lagre utkast", "Lagre kopi"])
        }
        guard case .ask(.ambiguous, let options) = outcome else { throw CheckFailure(description: "\(outcome)") }
        try expect(options.map(\.label).sorted() == ["Lagre kopi", "Lagre utkast"], "\(options.map(\.label))")
        try expect(state.presses.isEmpty && cards == 0)
    }
    await suite.check("A button in Polish gives a yellow card, not a press without a question") {
        let (outcome, state, cards, _) = try await run("trykk Usuń") { editor(&$0, buttons: ["Usuń"]) }
        try expect(cards == 1 && state.presses.isEmpty, "\(outcome), \(cards) cards")
        let (yes, after, _, _) = try await run("trykk Usuń", approve: true) { editor(&$0, buttons: ["Usuń"]) }
        try expect(yes == .completed(steps: 1) && after.presses.count == 1, "\(yes)")
    }
}
