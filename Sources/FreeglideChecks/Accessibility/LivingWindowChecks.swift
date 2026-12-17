import ApplicationServices
import Foundation
import FreeglideAccessibility
import FreeglideCore

// MARK: Windows that change on their own, and what counts as an answer

@MainActor func liveChecks(_ suite: CheckSuite) async {
    await suite.check("A clock, an ad and a counter in the title do not stop the press") {
        let live = Live { $0.page(links: 30) }
        let proposal = try await live.prepare(tap("Meld deg på"))
        for tick in 2...4 {
            live.ax.change { state in
                state.items[1]?.title = "(\(tick)) Nyheter"
                for id in state.items.keys where state.items[id]?.value?.hasPrefix("12:00") == true {
                    state.items[id]?.value = "12:00:0\(tick)"
                }
                let groups = state.parents[state.find("Navn")] ?? 0
                let frame = CGRect(x: 700, y: 400, width: 200, height: 90)
                state.add(Element("AXLink", "Annonse \(tick)", frame), to: groups)
                state.remove(state.find("Sak \(tick + 20)"))
                state.items[state.find("Sak 9")]?.frame?.origin.y += 40
            }
            try await live.desktop.validate(proposal, at: nil)
            try await Task.sleep(for: .milliseconds(tick == 3 ? 520 : 5)) // Also after a full new reading.
        }
        try await live.desktop.validate(proposal, at: proposal.target?.middle)
    }
    await suite.check("A changed target, dialog, page, checkbox or new password field still stops the press") {
        let changes: [@Sendable (inout LiveState) -> Void] = [
            { $0.items[$0.find("Meld deg på")]?.title = "Meld deg av" },
            { $0.items[$0.find("Meld deg på")]?.frame?.origin.y += 30 },
            { $0.items[$0.find("Meld deg på")]?.enabled = false },
            { $0.remove($0.find("Meld deg på")) },
            { state in state.add(Element("AXButton", "Meld deg på", CGRect(x: 600, y: 300, width: 90, height: 24)),
                                 to: state.parents[state.find("Navn")]) },
            { state in state.items[state.focus ?? 0]?.document = 2 },
            { $0.items[1]?.title = "(2) Nettbutikk" },
            { $0.focus = $0.find("Navn") },
            { state in state.items[state.find("Vilkår")]?.number = 1 },
            { state in state.add(Element("AXTextField", "", CGRect(x: 600, y: 300, width: 90, height: 24),
                                         subrole: "AXSecureTextField"), to: state.parents[state.find("Navn")]) },
            { $0.sheet("Sikker?", "Kan ikke angres") }
        ]
        for (index, change) in changes.enumerated() {
            let live = Live { state in
                state.page(links: 10)
                var box = Element("AXCheckBox", "Vilkår", CGRect(x: 120, y: 500, width: 20, height: 20))
                box.number = 0
                state.add(box, to: state.parents[state.find("Navn")])
            }
            let proposal = try await live.prepare(tap("Meld deg på"))
            live.ax.change(change)
            // What sits elsewhere in the page is caught by the full reading, when the last one has aged.
            try await Task.sleep(for: .milliseconds(520))
            var stopped = false
            do { try await live.desktop.validate(proposal, at: nil) } catch { stopped = true }
            try expect(stopped, "Change \(index) was not caught")
        }
    }
    await suite.check("Long dictation and a late card answer do not lose the window, but the reference has a limit") {
        let live = Live(lifetime: .milliseconds(200)) { $0.page(links: 5) }
        let binding = try await live.desktop.frontmost()
        try await Task.sleep(for: .milliseconds(300)) // Speech lasts longer than one reference.
        let screen = try await live.desktop.snapshot(for: binding)
        try await Task.sleep(for: .milliseconds(120)) // Interpretation.
        let proposal = try await live.desktop.prepare(tap("Meld deg på"), in: screen)
        try await Task.sleep(for: .milliseconds(120)) // The card. It is older than the snapshot's lifetime now.
        try await live.desktop.validate(proposal, at: nil)
        try await Task.sleep(for: .milliseconds(120))
        try await expectError(.staleTarget) { try await live.desktop.validate(proposal, at: nil) }
        try await Task.sleep(for: .milliseconds(1_100))
        try await expectError(.staleTarget) { _ = try await live.desktop.snapshot(for: binding) }
    }
    await suite.check("A press that opens a dialog and answers too late is delivered and never sent again") {
        @Sendable func dialog(_ state: inout LiveState) { state.sheet("Eksporter", "Velg format") }
        let live = Live { $0.page(links: 10); $0.code = -25204; $0.onPress = dialog }
        let pressed = try await live.press(tap("Meld deg på"))
        try expect(pressed.result == .result(.sent))
        try expect(await live.desktop.verify(pressed.proposal) == .confirmed)
        try expect(live.ax.now.presses.count == 1)
        for code in [Int32(-25204), -25200] {
            let silent = Live { $0.page(links: 10); $0.code = code }
            let unsure = try await silent.press(tap("Meld deg på"))
            try expect(unsure.result == .result(.uncertain(axCode: code)) && silent.ax.now.presses.count == 1)
            try expect(await silent.desktop.verify(unsure.proposal) == .unknown)
        }
        // A slow app is read again after the card, and works on the press for half a second.
        let slow = Live { state in
            state.page(links: 5_000)
            state.delay = 150
            state.code = -25204
            state.pressTime = 500_000
            state.onPress = dialog
        }
        let proposal = try await slow.prepare(tap("Meld deg på"))
        try await Task.sleep(for: .milliseconds(520))
        let permit = try ExecutionPermit(runID: UUID(), proposal: proposal, risk: .green, stop: StopSignal())
        try permit.claim()
        try expect(await slow.desktop.performNative(permit) == .result(.sent))
        // Another error is never read as delivered, whatever the window shows.
        let failed = Live { $0.page(links: 10); $0.code = -25200; $0.onPress = dialog }
        try expect(try await failed.press(tap("Meld deg på")).result == .result(.uncertain(axCode: -25200)))
    }
    await suite.check("A delivered press that changes the button or window, or opens a new window, is confirmed") {
        let answers: [@Sendable (inout LiveState) -> Void] = [
            { state in state.remove(state.find("Meld deg på")) },
            { state in state.add(Element("AXButton", "Angre", CGRect(x: 600, y: 300, width: 90, height: 24)),
                                 to: state.parents[state.find("Navn")]) },
            { state in state.items[state.find("Meld deg på")]?.enabled = false },
            { state in state.items[1]?.title = "Takk" },
            { state in state.items[state.focus ?? 0]?.document = 2 },
            { state in state.window = state.add(Element("AXWindow", "Ny side", LiveState.frame)) }
        ]
        for (index, answer) in answers.enumerated() {
            let live = Live { $0.page(links: 10); $0.onPress = answer }
            let pressed = try await live.press(tap("Meld deg på"))
            try expect(await live.desktop.verify(pressed.proposal) == .confirmed, "Answer \(index)")
        }
        let calculator = Live { state in
            state.calculator()
            state.onPress = { state in
                for (id, item) in state.items where item.role == "AXStaticText" { state.items[id]?.value = "1" }
            }
        }
        let pressed = try await calculator.press(tap("1"))
        try expect(await calculator.desktop.verify(pressed.proposal) == .confirmed)
    }
    await suite.check("No change, only a clock, a move or another app is not confirmation") {
        let silence: [@Sendable (inout LiveState) -> Void] = [
            { _ in },
            { $0.items[1]?.title = "(5) Nyheter" },
            { state in state.items[state.find("Sak 2")]?.frame?.origin.y += 50 },
            { $0.focus = $0.find("Navn") },
            { $0.process = .init(99, 900, "com.example.other") }
        ]
        for (index, change) in silence.enumerated() {
            let live = Live { $0.page(links: 10); $0.onPress = change }
            let pressed = try await live.press(tap("Meld deg på"))
            try expect(await live.desktop.verify(pressed.proposal) != .confirmed, "Change \(index)")
        }
        // The clock has already shown that it changes by itself.
        @Sendable func tick(_ state: inout LiveState) {
            for id in state.items.keys where state.items[id]?.value?.hasPrefix("12:") == true {
                state.items[id]?.value = "12:\(state.questions)"
            }
        }
        let live = Live { $0.page(links: 10); $0.onPress = tick }
        let proposal = try await live.prepare(tap("Meld deg på"))
        live.ax.change(tick)
        let permit = try ExecutionPermit(runID: UUID(), proposal: proposal, risk: .green, stop: StopSignal())
        try permit.claim()
        try expect(await live.desktop.performNative(permit) == .result(.sent))
        try expect(await live.desktop.verify(proposal) == .unknown)
        // A window that changed without any press proves nothing either.
        let unsent = Live { $0.page(links: 10) }
        let idle = try await unsent.prepare(tap("Meld deg på"))
        unsent.ax.change { $0.remove($0.find("Sak 3")) }
        try expect(await unsent.desktop.verify(idle) == .unknown)
    }
}

// MARK: Sending and deleting

@MainActor func consequenceChecks(_ suite: CheckSuite) async {
    func operation(_ live: Live) async throws -> Consequence.Operation? {
        try await live.prepare(tap("Send")).consequence?.operation
    }
    let expected = Consequence.Operation.sendMail(to: ["kari@example.com", "ola@example.com"], cc: [],
                                                  subject: "Møte", content: "Vi ses klokka ti.")
    await suite.check("A realistic Mail window with tokens, web view and hidden Bcc gives a full card") {
        let live = Live { $0.mail() }
        let proposal = try await live.prepare(tap("Send"))
        try expect(proposal.consequence?.operation == expected)
        try await live.desktop.validate(proposal, at: nil)
        live.ax.change { state in
            let token = state.items.keys.first { state.items[$0]?.value == "ola@example.com" } ?? 0
            state.items[token]?.value = "alle@example.com"
        }
        try await expectError(.staleTarget) { try await live.desktop.validate(proposal, at: nil) }
        // An open and empty field is as good as the menu.
        let visible = Live { state in
            state.mail()
            state.items[state.find("Blindkopiadressefelt")]?.mark = "✓"
            state.add(Element("AXTextField", "Blindkopi:", CGRect(x: 180, y: 180, width: 900, height: 24)), to: 1)
        }
        try expect(try await operation(visible) == expected)
    }
    await suite.check("Hidden Bcc, attachment, image or unread parts never give a card") {
        let doubts: [@Sendable (inout LiveState) -> Void] = [
            { $0.items[$0.find("Blindkopiadressefelt")]?.mark = "✓" }, // On, but not found in the window.
            { $0.bar = nil },
            { $0.items[$0.find("Blindkopiadressefelt")]?.title = "Noe annet" },
            { state in
                var field = Element("AXTextField", "Blindkopi:", CGRect(x: 180, y: 180, width: 900, height: 24))
                field.value = "skjult@example.com"
                state.add(field, to: 1)
            },
            { state in
                state.add(Element("AXImage", "", CGRect(x: 120, y: 300, width: 80, height: 80)), to: state.focus)
            },
            { state in state.items[state.focus ?? 0]?.value = "Se vedlegg \u{FFFC}" },
            { state in state.items[state.find("Til:")]?.value = "\u{FFFC}\u{FFFC}\u{FFFC}" },
            { state in state.items[state.find("Fra:")]?.failure = .unavailable },
            { state in
                state.add(Element("AXTextField", "Svar til:", CGRect(x: 180, y: 180, width: 90, height: 24)), to: 1)
            },
            { state in state.add(Element("AXTextArea", "", CGRect(x: 180, y: 600, width: 90, height: 24)),
                                 to: state.parents[state.focus ?? 0]) }
        ]
        for (index, doubt) in doubts.enumerated() {
            let live = Live { $0.mail(); doubt(&$0) }
            var stopped = false
            do { _ = try await live.prepare(tap("Send")) } catch { stopped = true }
            try expect(stopped && live.ax.now.presses.isEmpty, "Doubt \(index)")
        }
    }
    await suite.check("Deleting in Finder from a closed menu: one selected file on the card, several or unread ones stop") {
        func build(_ state: inout LiveState) {
            state.finder(files: 300)
            state.menus([("Arkiv", ["Nytt Finder-vindu", "Flytt til papirkurven"])])
        }
        let step = choose("Arkiv", "Flytt til papirkurven")
        let live = Live(build)
        let proposal = try await live.prepare(step)
        try expect(proposal.consequence?.operation == .trashFile("Fil 3.txt"))
        try await live.desktop.validate(proposal, at: nil)
        live.ax.change { $0.items[$0.find("Fil 4.txt")]?.selected = true }
        try await expectError(.ambiguous) { try await live.desktop.validate(proposal, at: nil) }
        try await expectError(.ambiguous) { _ = try await live.prepare(step) }
        // Selected, but scrolled out of view. It is read all the same.
        live.ax.change { state in
            state.items[state.find("Fil 4.txt")]?.selected = false
            state.items[state.find("Fil 250.txt")]?.selected = true
        }
        try await expectError(.ambiguous) { _ = try await live.prepare(step) }
        let unread = Live { build(&$0); $0.items[$0.find("Fil 5.txt")]?.failure = .unavailable }
        try await expectError(.ambiguous) { _ = try await unread.prepare(step) }
    }
}
