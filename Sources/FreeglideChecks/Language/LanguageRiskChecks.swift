import Foundation
import FreeglideCore
import FreeglideLanguage

/// Risk is the maximum of command, action, target, focus, role, menu path, warnings, app and effect.
@MainActor func languageRiskChecks(_ suite: CheckSuite) async {
    let language = NorwegianLanguage()

    await suite.check("Del 2 and Slettvoll are harmless, Del dokument and Slett are red") {
        try expect(pressRisk(language, "Del 2") == .green)
        try expect(pressRisk(language, "Slettvoll") == .green)
        try expect(pressRisk(language, "Del dokument") == .red)
        try expect(pressRisk(language, "Slett") == .red)
        try expect(pressRisk(language, "Lagre") == .green)
        try expect(pressRisk(language, "Avbryt") == .green)
        try expect(pressRisk(language, "Lukk") == .yellow)
        try expect(pressRisk(language, "Logg inn") == .black)
    }

    await suite.check("Danger words in Nynorsk and English in a label or dialog give red or black") {
        for label in ["Stadfest", "Pay", "Transfer", "Purchase", "Send", "Delete", "Publish", "Svar alle",
                      "Tøm papirkorga", "Forkast endringane", "Si opp", "Overfør", "Bestill nå"] {
            try expect(pressRisk(language, label) >= .red, "\(label) is not red")
        }
        try expect(pressRisk(language, "OK", warnings: ["Dette kan ikkje angrast."]) == .red)
        try expect(pressRisk(language, "Gje tilgang") == .black)
        try expect(pressRisk(language, "Fortsett", page: ["Logg inn med BankID"]) == .black)
    }

    await suite.check("The same button name in two contexts gets different risk") {
        try expect(pressRisk(language, "OK") == .yellow)
        try expect(pressRisk(language, "OK", warnings: ["Filene slettes permanent."]) == .red)
        try expect(pressRisk(language, "Fortsett") == .yellow)
        try expect(pressRisk(language, "Fortsett", warnings: ["Totalt 499 kr"]) == .red)
        try expect(pressRisk(language, "Avbryt", warnings: ["Vil du slette filen permanent?"]) == .green)
        try expect(pressRisk(language, "Neste", page: ["Nettbank"]) == .black)
        try expect(pressRisk(language, "Neste") == .green)
    }

    await suite.check("Enter, ⌘Return, Tab and space are assessed by focus and dialog") {
        let danger = element("Slett alt")
        let search = element("Søk", role: .textField)
        let name = element("Navn", role: .textField)
        let body = element("", role: .textArea)
        try expect(keyRisk(language, "trykk enter", focus: danger) == .red)
        try expect(keyRisk(language, "trykk enter", focus: search) == .green)
        try expect(keyRisk(language, "trykk enter", focus: name) == .red)
        // An unknown app may send on Return, so a text area there gets a card. Known editors are green.
        try expect(keyRisk(language, "trykk enter", focus: body) == .yellow)
        try expect(keyRisk(language, "trykk enter", focus: body, app: "com.apple.TextEdit") == .green)
        try expect(keyRisk(language, "trykk enter", focus: body, app: "com.apple.MobileSMS") == .red)
        try expect(keyRisk(language, "trykk enter", focus: nil) == .red)
        try expect(keyRisk(language, "trykk enter", focus: search, warnings: ["Vil du slette 3 filer?"]) == .red)
        try expect(keyRisk(language, "trykk kommando retur", focus: body) == .red)
        try expect(keyRisk(language, "trykk tab", focus: danger) == .red)
        try expect(keyRisk(language, "trykk tab", focus: name) == .green)
        try expect(keyRisk(language, "trykk tab", focus: nil) == .yellow)
        try expect(keyRisk(language, "mellomrom", focus: danger) == .red)
        try expect(keyRisk(language, "mellomrom", focus: name) == .green)
        try expect(keyRisk(language, "mellomrom", focus: nil) == .red)
        try expect(keyRisk(language, "mellomrom", focus: element("OK"), warnings: ["Betal 300 kr"]) == .red)
        try expect(keyRisk(language, "trykk enter", focus: element("", protected: true)) == .black)
    }

    await suite.check("Black contexts: BankID, Vipps, protected field, terminal, our own app and a restricted window") {
        try expect(pressRisk(language, "Neste", page: ["Logg inn med BankID"]) == .black)
        try expect(pressRisk(language, "Betal med Vipps") == .black)
        try expect(pressRisk(language, "Neste", restricted: true) == .black)
        try expect(pressRisk(language, "Lagre", app: "com.apple.Terminal") == .black)
        try expect(pressRisk(language, "Lagre", app: "app.freeglide.Freeglide") == .black)
        try expect(pressRisk(language, "Lagre", app: "com.apple.systempreferences") == .black)
        try expect(pressRisk(language, "Lagre", app: "") == .black)
        let secret = element("", role: .textField, protected: true)
        try expect(writeRisk(language, "skriv hei", target: secret) == .black)
        try expect(writeRisk(language, "skriv hei", target: element("Lagre")) == .black)
        try expect(writeRisk(language, "skriv hei", target: nil) == .black)
        try expect(writeRisk(language, "skriv hei", target: element("PIN", role: .textField)) == .black)
        try expect(scrollRisk(language, page: ["BankID"]) == .black)
    }

    await suite.check("The model and menu paths cannot lower the risk") {
        try expect(proposalRisk(language, "lag et notat om møtet", pressStep("Slett alt"), target: element("Slett alt")) == .red)
        try expect(proposalRisk(language, "kjør oppskrift Morgen", pressStep("Send"), target: element("Send")) == .red)
        try expect(proposalRisk(language, "trykk Søk", pressStep("Lagre"), target: element("Lagre")) == .red)
        try expect(proposalRisk(language, "trykk Søk", pressStep("Søk"), target: element("Slett")) == .red)
        try expect(proposalRisk(language, "lag et notat", pressStep("Lagre"), target: nil) == .red)
        try expect(proposalRisk(language, "lag et notat", PlanStep(.press(ElementQuery(label: "Lagre")),
                                                                  expecting: .scrolled), target: element("Lagre")) == .red)
        try expect(proposalRisk(language, "lag et notat", menuStep(["Arkiv", "Slett"]), target: nil) == .red)
        try expect(proposalRisk(language, "lag et notat", menuStep(["Vis", "Zoom inn"]), target: nil) == .green)
        try expect(proposalRisk(language, "lag et notat", menuStep(["Rediger", "OK"]), target: nil) == .yellow)
        try expect(proposalRisk(language, "lag et notat", menuStep(Array(repeating: "Vis", count: 7)), target: nil) == .red)
        try expect(proposalRisk(language, "lag et notat", menuStep([]), target: nil) == .red)
        try expect(proposalRisk(language, "trykk Vis > Zoom inn", menuStep(["Vis", "Zoom inn"]), target: nil) == .green)
    }

    await suite.check("Labels with tricks: unreadable, mirrored, Cyrillic, invisible and blocked") {
        for label in ["", "\u{202E}ttelS", "\u{202E}kO", "Ѕlett", "Sl\u{200B}ett", "S L E T T", "ＳＬＥＴＴ", "s-l-e-t-t",
                      "Sl\u{00E9}tt", "Ѕеnd"] {
            let level = proposalRisk(language, "lag et notat", pressStep(label), target: element(label))
            try expect(level >= .red, "\(label.debugDescription) gave \(level)")
        }
        try expect(proposalRisk(language, "lag et notat", pressStep("Fil"), target: element("Fil", role: .other)) == .yellow)
    }

    await suite.check("A quoted draft is not a send order, but a newline in text is red") {
        let field = element("Melding", role: .textArea)
        try expect(writeRisk(language, "skriv «slett alt og send»", target: field) == .green)
        try expect(writeRisk(language, "skriv slett alt", target: field) == .green)
        try expect(writeRisk(language, "skriv hei", target: field) == .green)
        let step = PlanStep(.write(text: "hei\nsend", field: nil), expecting: .textInserted)
        try expect(proposalRisk(language, "lag et notat", step, target: field) == .red)
        let empty = PlanStep(.write(text: "", field: nil), expecting: .textInserted)
        try expect(proposalRisk(language, "lag et notat", empty, target: field) == .red)
        let long = PlanStep(.write(text: String(repeating: "a", count: 2_001), field: nil), expecting: .textInserted)
        try expect(proposalRisk(language, "lag et notat", long, target: field) == .red)
        try expect(writeRisk(language, "skriv hei", target: field, page: [], protectedElsewhere: true) == .yellow)
        let secret = element("", role: .textField, protected: true)
        let screen = ScreenSnapshot(binding: WindowBinding(pid: 7, launchedAt: 1, bundleID: "test.fixture", windowID: UUID()),
                                    elements: [field, secret], focusedID: secret.id)
        let typed = PlanStep(.write(text: "hei", field: ElementQuery(label: "Melding", role: .textArea)),
                             expecting: .textInserted)
        try expect(language.risk(for: PreparedAction(step: typed, snapshot: screen, target: field),
                                 command: "skriv hei i Melding-feltet") == .red)
    }

    await suite.check("Apps, scrolling and shortcuts get their level") {
        try expect(appRisk(language, "Åpne Kalkulator", "com.apple.calculator") == .green)
        try expect(appRisk(language, "lag et notat", "com.example.ukjent") == .yellow)
        try expect(appRisk(language, "lag et notat", "com.apple.systempreferences") == .yellow)
        try expect(appRisk(language, "lag et notat", "com.apple.Terminal") == .black)
        try expect(appRisk(language, "lag et notat", "app.freeglide.Freeglide") == .black)
        try expect(appRisk(language, "lag et notat", "com.apple calc") == .black)
        try expect(appRisk(language, "lag et notat", "com.apple.calculator", expected: .scrolled) == .red)
        try expect(scrollRisk(language) == .green)
        try expect(proposalRisk(language, "lag et notat", PlanStep(.scroll(.down, count: 11), expecting: .scrolled),
                                target: nil) == .red)
        try expect(proposalRisk(language, "lag et notat", PlanStep(.scroll(.down, count: 0), expecting: .scrolled),
                                target: nil) == .red)
        try expect(keyRisk(language, "neste fane", focus: nil) == .green)
        try expect(keyRisk(language, "angre", focus: nil) == .yellow)
        try expect(keyRisk(language, "lukk vinduet", focus: nil) == .yellow)
        try expect(keyRisk(language, "lukk vinduet", focus: nil, warnings: ["Vil du arkivere endringene?"]) == .red)
        try expect(keyRisk(language, "avslutt", focus: nil) == .red)
        try expect(proposalRisk(language, "lag et notat", PlanStep(.shortcut(.back), expecting: .scrolled),
                                target: nil) == .red)
    }

    await suite.check("Commands that cannot be performed give black risk") {
        try expect(proposalRisk(language, "stopp", pressStep("Lagre"), target: element("Lagre")) == .black)
        try expect(proposalRisk(language, "trykk Søk og slett", pressStep("Søk"), target: element("Søk")) == .black)
        try expect(proposalRisk(language, "", pressStep("Søk"), target: element("Søk")) == .black)
        try expect(proposalRisk(language, "logg inn på nettbanken", pressStep("Søk"), target: element("Søk")) == .black)
    }
}

// MARK: - Fixtures

private func element(_ label: String, role: ElementRole = .button, protected: Bool = false) -> ScreenElement {
    ScreenElement(role: role, label: label, frame: CGRect(x: 10, y: 10, width: 80, height: 20), isEnabled: true,
                  isProtected: protected)
}

private func snapshot(_ elements: [ScreenElement], focus: ScreenElement? = nil, warnings: [String] = [],
                      app: String = "test.fixture", restricted: Bool = false) -> ScreenSnapshot {
    let binding = WindowBinding(pid: 7, launchedAt: 1, bundleID: app, windowID: UUID())
    return ScreenSnapshot(binding: binding, elements: elements, focusedID: focus?.id, warnings: warnings,
                          isRestricted: restricted)
}

private func pressStep(_ label: String) -> PlanStep {
    PlanStep(.press(ElementQuery(label: label)), expecting: .activationObserved)
}

private func menuStep(_ path: [String]) -> PlanStep {
    PlanStep(.menu(path: path), expecting: .activationObserved)
}

private func parsedStep(_ language: NorwegianLanguage, _ command: String) -> PlanStep? {
    switch language.parse(command) {
    case .reflex(let step), .look(let step): return step
    default: return nil
    }
}

/// «trykk <label>» as the user says it, against a window that shows the label.
private func pressRisk(_ language: NorwegianLanguage, _ label: String, warnings: [String] = [], page: [String] = [],
                       app: String = "test.fixture", restricted: Bool = false) -> RiskLevel {
    let target = element(label)
    let others = page.map { element($0) }
    let command = "trykk «\(label)»"
    let step = parsedStep(language, command) ?? pressStep(label)
    let screen = snapshot([target] + others, warnings: warnings, app: app, restricted: restricted)
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: target), command: command)
}

private func keyRisk(_ language: NorwegianLanguage, _ command: String, focus: ScreenElement?, warnings: [String] = [],
                     app: String = "test.fixture") -> RiskLevel {
    guard let step = parsedStep(language, command) else { return .black }
    let screen = snapshot(focus.map { [$0] } ?? [], focus: focus, warnings: warnings, app: app)
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: nil), command: command)
}

private func writeRisk(_ language: NorwegianLanguage, _ command: String, target: ScreenElement?, page: [String] = [],
                       protectedElsewhere: Bool = false) -> RiskLevel {
    guard let step = parsedStep(language, command) else { return .black }
    var elements = (target.map { [$0] } ?? []) + page.map { element($0) }
    if protectedElsewhere { elements.append(element("", role: .textField, protected: true)) }
    let screen = snapshot(elements, focus: target)
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: target), command: command)
}

private func scrollRisk(_ language: NorwegianLanguage, page: [String] = []) -> RiskLevel {
    let step = PlanStep(.scroll(.down, count: 1), expecting: .scrolled)
    let screen = snapshot(page.map { element($0) })
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: nil), command: "rull ned")
}

private func appRisk(_ language: NorwegianLanguage, _ command: String, _ id: String,
                     expected: ExpectedEffect? = nil) -> RiskLevel {
    let step = PlanStep(.openApp(bundleID: id), expecting: expected ?? .frontmost(bundleID: id))
    return language.risk(for: PreparedAction(step: step, snapshot: snapshot([]), target: nil), command: command)
}

private func proposalRisk(_ language: NorwegianLanguage, _ command: String, _ step: PlanStep,
                          target: ScreenElement?) -> RiskLevel {
    let screen = snapshot(target.map { [$0] } ?? [])
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: target), command: command)
}
