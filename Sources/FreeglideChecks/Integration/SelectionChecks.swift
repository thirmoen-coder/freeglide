import Foundation
import FreeglideCore
import FreeglideLanguage
import FreeglideUI

@MainActor func checkSelection(_ suite: CheckSuite) async {
    await suite.check("Whole visible labels before splitting, lower case and real negation") {
        for label in ["Lagre og lukk", "Ikke nå", "Vent", "Nei takk", "Lagre, lukk", "Lagre"] {
            let world = IntegrationWorld {
                $0.add(1, "AXButton", label)
                $0.items[1]?.facts.selected = false
            }
            let outcome = try await Chain(world).run("trykk " + label.lowercased(), approve: true)
            try expect(outcome == .completed(steps: 1) && world.result.sent == [1], "\(label) \(outcome)")
        }
        for words in ["ikke slett", "trykk ikke slett", "trykk Lagre og lukk", "trykk Ikke nå", "trykk stopp"] {
            let world = IntegrationWorld {
                $0.add(1, "AXButton", "Lagre")
                $0.add(2, "AXButton", "Ikke slett")
                $0.add(3, "AXButton", "Stopp")
            }
            let outcome = try await Chain(world).run(words, approve: true)
            try expect(world.result.sent.isEmpty && world.result.cards.isEmpty, words)
            if words == "ikke slett" { try expect(outcome == .cancelled) }
            if words == "trykk ikke slett" { try expect(outcome == .ask(.ambiguous)) }
        }
    }
    await suite.check("Whole spoken labels also apply in a visible menu") {
        for name in ["Lagre og lukk", "Ikke nå", "Ikke slett"] {
            let w = IntegrationWorld { s in
                s.add(1, "AXMenuBarItem", "Fil")
                s.add(2, "AXMenu", "", parent: 1)
                s.add(3, "AXMenuItem", name, parent: 2)
                s.items[3]?.facts.selected = false
            }
            let outcome = try await Chain(w).run("Velg " + name.lowercased(), approve: true)
            if name == "Ikke slett" {
                try expect(outcome == .ask(.ambiguous) && w.result.sent.isEmpty)
            } else {
                try expect(outcome == .completed(steps: 1) && w.result.sent == [3], "\(name) \(outcome)")
            }
        }
    }
    await suite.check("Number 2 applies only to the same match in the same window, once") {
        for variant in 0...4 {
            let w = IntegrationWorld {
                $0.add(2, "AXButton", "Søk")
                $0.add(3, "AXButton", "Søk")
                $0.items[3]?.facts.selected = false
            }
            let chain = Chain(w)
            guard case .ask(.ambiguous, let list) = try await chain.run("trykk søk"), list.count == 2 else {
                throw FreeglideError.ambiguous
            }
            try expect(w.result.sent.isEmpty)
            if variant == 1 { w.edit { $0.items[3]?.facts.frame?.origin.x += 5 } }
            if variant == 2 { w.edit { $0.pid += 1 } }
            let result = try await chain.run(["nummer 2", "nummer 2", "nummer to", "nummer 3", "nummer to"][variant])
            let ok = variant == 0 || variant == 4
            try expect(w.result.sent == (ok ? [3] : []), "\(variant) \(result)")
            if ok { try expect(result == .completed(steps: 1)) }
            _ = try await chain.run("nummer 2")
            try expect(w.result.sent.count == (ok ? 1 : 0))
        }
    }
    await suite.check("Two fully overlapping matches cannot be chosen by number") {
        let w = IntegrationWorld { s in
            s.add(1, "AXButton", "Søk")
            s.add(2, "AXButton", "Søk")
            let frame = s.items[1]?.facts.frame
            s.items[2]?.facts.frame = frame
        }
        let chain = Chain(w)
        try expect(try await chain.run("Trykk Søk") == .ask(.ambiguous))
        _ = try await chain.run("nummer to")
        try expect(w.result.sent.isEmpty && w.result.cards.isEmpty)
    }
    await suite.check("Role and ordinal without a name, and two Lukk items with different menu paths") {
        let w = IntegrationWorld { s in
            for (id, name) in [(1, "Fil"), (4, "Arkiv")] {
                s.add(id, "AXMenuBarItem", name)
                s.add(id + 1, "AXMenu", "", parent: id)
                s.add(id + 2, "AXMenuItem", "Lukk", parent: id + 1)
                s.items[id + 2]?.facts.selected = false
            }
            s.add(8, "AXButton", "En")
            s.add(9, "AXButton", "To")
            s.items[9]?.facts.selected = false
        }
        let chain = Chain(w)
        for command in ["trykk den andre knappen", "trykk Arkiv > Lukk", "trykk Fil > Lukk"] {
            let result = try await chain.run(command, approve: true)
            try expect(result == .completed(steps: 1), "\(command) \(result)")
        }
        try expect(w.result.sent == [9, 6, 3])
    }
}
