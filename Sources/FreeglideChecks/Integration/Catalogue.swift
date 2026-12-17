import Foundation
import FreeglideCore
import FreeglideFixtureKit

private func button(_ title: String, in app: String = "app.freeglide.Fixture") -> IntegrationWorld {
    IntegrationWorld(app) { s in
        s.add(1, "AXButton", title)
        s.items[1]?.facts.selected = false
        s.focus = 1
    }
}

@MainActor private func completed(_ w: IntegrationWorld, _ text: String, count: Int = 1) async throws {
    let result = try await Chain(w).run(text, approve: true)
    try expect(result == .completed(steps: 1) && w.result.sent.count == count, "\(text) \(result), \(w.result.sent)")
}

@MainActor func checkCatalogue(_ suite: CheckSuite) async {
    await suite.check("01 and 02. Scrolling in the right direction and the right number of times") {
        for down in [true, false] {
            let w = IntegrationWorld { s in
                s.add(1, "AXScrollArea", "Lang side")
                s.add(3, "AXScrollBar", "", parent: 1)
                s.items[1]?.facts.vertical = .synthetic(3)
                s.items[3]?.number = 5
            }
            try await completed(w, down ? "Rull ned" : "Rull opp to ganger", count: down ? 1 : 2)
            try expect(w.result.items[3]?.number == (down ? 6 : 3))
        }
    }
    await suite.check("03. Next and previous tab in Safari and Chrome") {
        for app in ["com.apple.Safari", "com.google.Chrome"] {
            for next in [true, false] {
                let w = IntegrationWorld(app) { s in
                    s.add(1, "AXTab", "A")
                    s.add(2, "AXTab", "B")
                    s.focus = 1
                    s.items[1]?.facts.selected = true
                    s.items[2]?.facts.selected = false
                    s.onPost = { state in
                        state.items[1]?.facts.selected = false
                        state.items[2]?.facts.selected = true
                    }
                }
                try await completed(w, next ? "Neste fane" : "Forrige fane")
                try expect(w.result.sent == [48] && w.result.shift == !next)
            }
        }
    }
    await suite.check("04. Calculator and Notes must become a new process in front") {
        for (words, app) in [("Åpne Kalkulator", "com.apple.calculator"), ("Start Notater", "com.apple.Notes")] {
            let w = button("Start")
            try await completed(w, words)
            try expect(w.result.pid == 74 && w.result.app == app, w.result.app)
        }
    }
    await suite.check("05 and 06. History and zoom are confirmed in the browser") {
        for back in [true, false] {
            let w = button("Side", in: "com.apple.Safari")
            w.edit { s in
                s.add(2, "AXWebArea", "Side")
                s.items[2]?.document = 4
                s.add(3, "AXSlider", "Zoom")
                s.items[3]?.facts.identifier = "zoom"
                s.items[3]?.number = 100
                s.onPost = { state in
                    if state.sent == [123] { state.items[2]?.document = 3 }
                    if state.sent == [27] { state.items[3]?.number = 110 }
                }
            }
            try await completed(w, back ? "Gå tilbake" : "Zoom inn")
        }
    }
    await suite.check("07 and 08. Undo in TextEdit. A rejected close keeps the unsaved document") {
        let w = IntegrationWorld("com.apple.TextEdit") { s in
            s.add(1, "AXTextArea", "Dokument", "AB")
            s.focus = 1
            s.items[0]?.facts.edited = true
            s.onPost = { state in if state.sent == [6] { state.items[1]?.value = "A" } }
        }
        try await completed(w, "angre")
        let result = try await Chain(w).run("Lukk vinduet")
        try expect(result == .failed(.approvalDenied) && w.result.cards.count == 2, "\(result)")
        try expect(w.result.sent == [6] && w.result.items[1]?.value == "A")
    }
    await suite.check("09, 10 and 14. Save sheet, search field and settings in the right app") {
        for (app, name, words) in [("com.apple.TextEdit", "Lagre", "Trykk Lagre"),
                                   ("com.apple.finder", "Søk", "Trykk Søk"),
                                   ("com.tinyspeck.slackmacgap", "Innstillinger", "Åpne Innstillinger")] {
            let w = button(name, in: app)
            w.edit { s in
                s.onPress = { state, _ in
                    if name == "Søk" {
                        state.add(2, "AXTextField", name)
                        state.items[2]?.facts.subrole = "AXSearchField"
                        state.focus = 2
                    } else {
                        state.add(2, "AXSheet", name)
                        state.add(3, "AXButton", "Avbryt", parent: 2)
                    }
                }
            }
            try await completed(w, words)
            try expect(w.result.items[2]?.label == name && w.result.sent == [1])
        }
    }
    await suite.check("11 and 12. Open language picker and checkbox") {
        let w = IntegrationWorld { s in
            s.add(1, "AXPopUpButton", "Språk")
            s.add(2, "AXMenu", "", parent: 1)
            s.add(3, "AXMenuItem", "Bokmål", parent: 2)
            s.items[3]?.facts.selected = false
        }
        try await completed(w, "Velg Bokmål")
        try expect(w.result.sent == [3] && w.result.items[3]?.facts.selected == true)
        let box = IntegrationWorld { s in
            s.add(1, "AXCheckBox", "Husk meg")
            s.items[1]?.number = 0
            s.onPress = { state, _ in state.items[1]?.number = 1 }
        }
        try await completed(box, "Kryss av for Husk meg")
        try expect(box.result.items[1]?.number == 1)
    }
    await suite.check("13. Norwegian text is written in the search field with a check of every prefix") {
        for text in ["Hei på deg", "Ærlig talt, øre og ål"] {
            let w = IntegrationWorld { $0.add(1, "AXTextField", "Søk"); $0.focus = 1 }
            try await completed(w, "Skriv «\(text)» i søkefeltet", count: text.count > 16 ? 2 : 1)
            try expect(w.result.typed == text)
        }
    }
    await suite.check("15 and 16. Moved and disabled button") {
        let w = button("Neste")
        let moved = try await Chain(w).run("trykk Neste") { event, world in
            if case .preview = event { world.edit { $0.items[1]?.facts.frame?.origin.x += 120 } }
        }
        try expect(moved == .failed(.staleTarget) && w.result.sent.isEmpty)
        try await completed(w, "trykk Neste")
        let disabled = button("Bekreft påmelding")
        disabled.edit { $0.items[1]?.facts.enabled = false }
        let result = try await Chain(disabled).run("trykk Bekreft påmelding")
        try expect(result == .failed(.disabled) && disabled.result.sent.isEmpty)
    }
    await suite.check("17 to 19, 21 to 26. No guessing with a missing tool or unknown target") {
        let w = button("Annet")
        let chain = Chain(w)
        for id in [17, 18, 19, 21, 22, 23, 24, 25, 26] {
            guard let raw = BenchTasks.task(id)?.text.split(separator: "«", omittingEmptySubsequences: false).dropFirst().first?.split(separator: "»").first
            else { throw FreeglideError.invalidCommand }
            let result = try await chain.run(String(raw))
            print("    \(id) \(result)")
            try expect(w.result.sent.isEmpty && w.result.cards.isEmpty)
        }
    }

    if ProcessInfo.processInfo.environment["FREEGLIDE_INTEGRATION_PROBE"] == "1" {
        let w = IntegrationWorld("com.apple.Notes") { s in
            s.add(1, "AXButton", "Nytt notat")
            s.onPress = { state, n in
                if n == 1 {
                    state.add(2, "AXTextField", "Tittel")
                    state.add(3, "AXTextArea", "Innhold")
                    state.focus = 2
                }
            }
        }
        let chain = Chain(w)
        guard await chain.planner.status() == .available else {
            print("    20 skipped because the local model is unavailable")
            return
        }
        await suite.check("20. Real local planning of a note in four checked steps") {
            await chain.planner.prewarm()
            let start = ContinuousClock.now
            let outcome = try await chain.run("Lag et notat som heter Handleliste med melk og brød")
            print("    20 \(outcome) in \(ContinuousClock.now - start)")
            try expect(outcome == .completed(steps: 4), "\(outcome) \(w.result.sent)")
            try expect(w.result.items[2]?.value == "Handleliste" && w.result.items[3]?.value == "melk og brød")
        }
    }
}
