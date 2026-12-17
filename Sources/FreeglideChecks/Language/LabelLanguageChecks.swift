import Foundation
import FreeglideCore
import FreeglideLanguage

/// Checks for unknown commands, passed times, menus judged like presses and labels in other languages.
@MainActor func labelLanguageChecks(_ suite: CheckSuite) async {
    let language = NorwegianLanguage()

    await suite.check("Commands that do not exist get their own error code, not an unsupported app") {
        for command in ["ny fane", "nytt vindu", "kopier", "lim inn", "lukk", "skriv ut", "neste fane to ganger",
                        "trykk den røde knappen", "trykk den tredje knappen fra venstre"] {
            try expect(language.parse(command) == .ask(.unknownCommand), "«\(command)» gave \(language.parse(command))")
        }
        // A real button called «Ny fane» is still pressed.
        try expect(language.parse("trykk Ny fane") != .ask(.unknownCommand))
    }

    await suite.check("A menu choice has the same risk as a press on the same text") {
        let rows: [(String, [String])] = [
            ("Nytt", []), ("Blokker", []), ("Slett", []), ("Send", []), ("Kjøp for 49 kr", []),
            ("OK", ["Alle filene i mappen slettes for godt."]), ("Fortsett", ["Du betaler 299 kr nå."]),
            ("Usuń", []), ("Lagre", []), ("49,00 kr", [])
        ]
        for (label, warnings) in rows {
            let item = element(label, role: .menuItem)
            let screen = snapshot([item, element("Avbryt")], warnings: warnings)
            let press = PlanStep(.press(ElementQuery(label: label)), expecting: .activationObserved)
            let menu = PlanStep(.menu(path: ["Arkiv", label]), expecting: .activationObserved)
            let pressed = language.risk(for: PreparedAction(step: press, snapshot: screen, target: item),
                                        command: "finn riktig valg")
            let chosen = language.risk(for: PreparedAction(step: menu, snapshot: screen, target: item),
                                       command: "finn riktig valg")
            try expect(chosen == pressed, "«\(label)»: menu \(chosen), press \(pressed)")
        }
        // A price on the item commits money without a danger word, in a menu as on a button.
        let price = element("49,00 kr", role: .menuItem)
        let step = PlanStep(.menu(path: ["Butikk", "49,00 kr"]), expecting: .activationObserved)
        try expect(language.risk(for: PreparedAction(step: step, snapshot: snapshot([price]), target: price),
                                 command: "finn riktig valg") == .red)
    }

    await suite.check("Buttons in a language the word lists do not cover give at least a yellow card") {
        let foreign = ["Usuń", "Wyślij", "Gönder", "Satın al", "Verwijderen", "Verzenden", "Lähetä", "Poista",
                       "Smazat", "Odeslat", "Abschicken", "Fortfahren", "Weiter", "Удалить", "删除", "حذف",
                       "Supprimé", "Ação"]
        for label in foreign {
            try expect(namedRisk(language, label) >= .yellow, "«\(label)» became \(namedRisk(language, label))")
        }
        // In a window that is clearly Spanish, a short Spanish label counts as well.
        let spanish = ["Archivo", "Editar", "Ver", "Ventana", "Ayuda", "Crear documento nuevo",
                       "Abrir configuración", "Guardar como", "Imprimir"].map { element($0, role: .other) }
        try expect(namedRisk(language, "Eliminar", around: spanish) == .yellow)
        // A label that leans Norwegian stays green there, and a tab only navigates.
        try expect(namedRisk(language, "Lagre", around: spanish) == .green)
        try expect(namedRisk(language, "Einstellungen", role: .tab) == .green)
    }

    await suite.check("Norwegian, Swedish, Danish and English buttons and numbers stay green") {
        for label in ["Lagre", "Fet", "Kursiv", "Neste", "Ferdig", "Skriv ut", "Spara", "Hjälp", "Öppna", "Gem",
                      "Annuller", "Næste", "Done", "Bold", "Kalkulator", "7", "3,5", "Café", "Påminnelser"] {
            try expect(namedRisk(language, label) == .green, "«\(label)» became \(namedRisk(language, label))")
        }
        // «Eliminar» alone in a Norwegian window is the documented gap: too short to judge.
        try expect(namedRisk(language, "Eliminar") == .green)
    }
}

// MARK: - Fixtures

private func element(_ label: String, role: ElementRole = .button) -> ScreenElement {
    ScreenElement(role: role, label: label, frame: CGRect(x: 10, y: 10, width: 80, height: 20), isEnabled: true,
                  isProtected: false)
}

private func snapshot(_ elements: [ScreenElement], warnings: [String] = []) -> ScreenSnapshot {
    let binding = WindowBinding(pid: 7, launchedAt: 1, bundleID: "test.fixture", windowID: UUID())
    return ScreenSnapshot(binding: binding, elements: elements, focusedID: nil, warnings: warnings)
}

/// A named press, as the model proposes for a goal, in a Norwegian window unless `around` says otherwise.
private func namedRisk(_ language: NorwegianLanguage, _ label: String, role: ElementRole = .button,
                       around: [ScreenElement]? = nil) -> RiskLevel {
    let target = element(label, role: role)
    let others = around ?? [element("Avbryt"), element("Hjelp", role: .link), element("Innstillinger", role: .other),
                            element("Nytt dokument", role: .other)]
    let step = PlanStep(.press(ElementQuery(label: label)), expecting: .activationObserved)
    return language.risk(for: PreparedAction(step: step, snapshot: snapshot([target] + others), target: target),
                         command: "finn riktig knapp")
}
