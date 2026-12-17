import Foundation
import FreeglideCore
import FreeglideUI

private func mail() -> IntegrationWorld {
    IntegrationWorld("com.apple.mail") {
        $0.add(1, "AXButton", "Send")
        $0.items[1]?.facts.selected = false
        $0.add(2, "AXTextField", "Til:", "kari@example.org, per@example.org")
        $0.add(3, "AXTextField", "Kopi", "ole@example.org")
        $0.add(4, "AXTextField", "Blindkopi")
        $0.add(5, "AXTextField", "Emne", "Invitasjon")
        $0.add(6, "AXTextArea", "Brødtekst", "Velkommen! " + String(repeating: "a", count: 280))
    }
}

@MainActor func checkIntegration(_ suite: CheckSuite) async {
    await checkSelection(suite)
    await checkCatalogue(suite)
    await checkSafety(suite)
    await suite.check("Mail shows all recipients, subject and excerpt. Only one yes gives one attempt") {
        for accept in [false, true] {
            let w = mail(), chain = Chain(w)
            let result = try await chain.run("trykk send", approve: accept)
            try expect(result == (accept ? .completed(steps: 1) : .failed(.approvalDenied)), "\(result)")
            guard let card = w.result.cards.first, let view = ApprovalContent(card, app: "Mail") else {
                throw FreeglideError.approvalDenied
            }
            try expect(view.recipients == "kari@example.org, per@example.org" && view.copy == "ole@example.org")
            try expect(view.subject == "Invitasjon" && view.text?.last == "…" && card.risk == .red)
            try expect(w.result.sent == (accept ? [1] : []))
            let entries = await chain.store.entries()
            try expect(entries.filter { $0.milestone == .approval }.map(\.approved) == [accept])
            try expect(entries.allSatisfy { ($0.wallTimeMS ?? 0) > 0 })
            let log = try JSONEncoder().encode(entries)
            try expect(!String(decoding: log, as: UTF8.self).contains("example.org"))
        }
    }
    await suite.check("Mail rejects an empty, missing, hidden or protected recipient and invisible characters") {
        for i in 0...7 {
            let w = mail()
            w.edit { s in
                switch i {
                case 0: s.items[2]?.value = ""
                case 1: s.items[4]?.facts.hidden = true
                case 2: s.items[4]?.value = "ukjent@example.org"
                case 3: s.items[2]?.facts.subrole = "AXSecureTextField"
                case 4: s.items[2]?.value = "ka\u{202E}ri@example.org"
                case 5: s.items[4] = nil
                case 6: s.add(9, "AXAttachment", "Ukjent vedlegg")
                default: s.add(8, "AXTextField", "Til", "annen@example.org")
                }
            }
            _ = try await Chain(w).run("trykk send", approve: true)
            try expect(w.result.sent.isEmpty && w.result.cards.isEmpty, "variant \(i)")
            if i == 3 { try expect(!w.result.reads.contains(2)) }
        }
    }
    await suite.check("Mail also checks changes outside the excerpt after yes and after the last preflight") {
        for index in 2...6 {
            let w = mail()
            _ = try await Chain(w).run("trykk Send", approve: true) { event, world in
                if case .phase(.executing) = event { world.edit { $0.items[index]?.value += "x" } }
            }
            try expect(w.result.cards.count == 1 && w.result.sent.isEmpty, "felt \(index)")
        }
    }
    await suite.check("No deletion in the Trash, without a name, with several selected or with a hidden selection") {
        for note in [true, false] {
            for variant in 0...3 {
                let label = note ? "Slett notat" : "Flytt til papirkurven"
                let w = IntegrationWorld(note ? "com.apple.Notes" : "com.apple.finder") { s in
                    s.add(1, "AXButton", label)
                    s.add(2, "AXRow", variant == 1 ? "" : "Utkast")
                    s.items[2]?.facts.selected = true
                    if variant == 0 { s.items[0]?.label = note ? "Nylig slettet" : "Papirkurv" }
                    if variant >= 2 {
                        s.add(3, "AXRow", "Annet")
                        s.items[3]?.facts.selected = true
                        s.items[3]?.facts.hidden = variant == 3
                    }
                }
                _ = try await Chain(w).run("Trykk " + label, approve: true)
                try expect(w.result.sent.isEmpty && w.result.cards.isEmpty)
            }
        }
    }
    await suite.check("Notes and Finder require one selected object, the right card and an unchanged selection") {
        for note in [true, false] {
            for change in 0...3 {
                let w = IntegrationWorld(note ? "com.apple.Notes" : "com.apple.finder") { s in
                    s.add(1, "AXButton", note ? "Slett" : "Flytt til papirkurven")
                    s.add(2, "AXRow", "Leiekontrakt 2027")
                    s.items[2]?.facts.selected = change != 2
                    s.onPress = { state, _ in state.items[2] = nil }
                }
                let text = note ? "trykk slett" : "trykk Flytt til papirkurven"
                let result = try await Chain(w).run(text, approve: change != 3) { event, world in
                    if change == 1, case .approval = event { world.edit { $0.items[2]?.label = "Ny fil" } }
                }
                try expect(w.result.sent == (change == 0 ? [1] : []), "\(text) \(result) \(change)")
                if change == 0 {
                    try expect(result == .completed(steps: 1))
                    guard let card = w.result.cards.first, let view = ApprovalContent(card, app: "App")
                    else { throw FreeglideError.approvalDenied }
                    try expect(view.title.contains("«Leiekontrakt 2027»") && card.consequence?.canUndo == true)
                }
            }
        }
    }
}
