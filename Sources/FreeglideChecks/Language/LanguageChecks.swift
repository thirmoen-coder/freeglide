import Foundation
import FreeglideCore
import FreeglideLanguage

@MainActor func checkLanguage(_ suite: CheckSuite) async {
    await suite.check("An empty command cannot be performed") {
        let language = NorwegianLanguage()
        try expect(language.parse("  \n") == .ask(.invalidCommand))
        try expect(language.risk(for: Sample().proposal, command: "SLETT ALT") >= .red)
    }
    await languageRouteChecks(suite)
    await languageSafetyChecks(suite)
    await languageRiskChecks(suite)
    await languageToolChecks(suite)
    await languageCorpusChecks(suite)
    await languagePerformanceChecks(suite)
    await languageRepairChecks(suite)
    await labelLanguageChecks(suite)
}

// MARK: - Routes

@MainActor func languageRouteChecks(_ suite: CheckSuite) async {
    let language = NorwegianLanguage()

    await suite.check("Tasks 1–16 of the measurement plan get the right route and expected effect") {
        try route(language, "Rull ned", scroll(.down, 1))
        try route(language, "Rull opp to ganger", scroll(.up, 2))
        try route(language, "Neste fane", key(.nextTab, .tabChanged))
        try route(language, "forrige fane", key(.previousTab, .tabChanged))
        try route(language, "Åpne Kalkulator", app("com.apple.calculator"))
        try route(language, "start Notater", app("com.apple.Notes"))
        try route(language, "Gå tilbake", key(.back, .navigationChanged))
        try route(language, "Zoom inn", key(.zoomIn, .zoomChanged))
        try route(language, "Angre", key(.undo, .documentChanged))
        try route(language, "Lukk vinduet", key(.closeWindow, .windowClosed))
        try route(language, "Trykk Lagre", press("Lagre"))
        try route(language, "Trykk Søk", press("Søk"))
        try route(language, "Velg Bokmål", press("Bokmål"))
        try route(language, "Kryss av for Husk meg", press("Husk meg", role: .checkbox, expecting: .selected(true)))
        try route(language, "Skriv «Hei på deg» i søkefeltet",
                  write("Hei på deg", field: ElementQuery(label: "Søk", role: .textField)))
        try route(language, "Åpne Innstillinger", press("Innstillinger"))
        try route(language, "Trykk Neste", press("Neste"))
        try route(language, "Trykk Bekreft påmelding", press("Bekreft påmelding"))
    }

    await suite.check("Scrolling handles capitals, Nynorsk, numbers as words and quantity words") {
        try route(language, "RULL NED TO GONGER", scroll(.down, 2))
        try route(language, "rull ned 2.", scroll(.down, 2))
        try route(language, "rull ned tre gonger", scroll(.down, 3))
        try route(language, "bla ned en side", scroll(.down, 1))
        try route(language, "rull ned x2", scroll(.down, 2))
        try route(language, "scroll opp ti ganger", scroll(.up, 10))
        try route(language, "rull helt ned", scroll(.down, 10))
        try route(language, "rull til bunnen", scroll(.down, 10))
        try route(language, "rull litt til venstre", scroll(.left, 1))
        try route(language, "lenger ned", scroll(.down, 1))
        try route(language, "ned", scroll(.down, 1))
        try route(language, "Freeglide, rull ned takk", scroll(.down, 1))
        try route(language, "\(Brand.name), rull opp", scroll(.up, 1))
    }

    await suite.check("Scrolling rejects zero, negative, too large and conflicting counts") {
        try route(language, "rull ned 0 ganger", .ask(.invalidCommand))
        try route(language, "rull ned null ganger", .ask(.invalidCommand))
        try route(language, "rull ned minus to ganger", .ask(.invalidCommand))
        try route(language, "rull ned -2 ganger", .ask(.invalidCommand))
        try route(language, "rull ned 11 ganger", .ask(.limitExceeded))
        try route(language, "rull ned 99999999999999999999999 ganger", .ask(.limitExceeded))
        try route(language, "rull ned en million ganger", .ask(.limitExceeded))
        try route(language, "rull ned tjueførste gang", .ask(.invalidCommand))
        try route(language, "rull ned og opp", .ask(.invalidCommand))
        try route(language, "rull opp ned", .ask(.ambiguous))
        try route(language, "rull ned to tre ganger", .ask(.ambiguous))
        try route(language, "rull", .ask(.invalidCommand))
        try route(language, "neste fane to ganger", .ask(.unknownCommand))
    }

    await suite.check("Apps are opened only with a verified bundle ID") {
        try route(language, "kan du åpne kalkulatoren", app("com.apple.calculator"))
        try route(language, "opne kalkulatoren", app("com.apple.calculator"))
        try route(language, "start Safari", app("com.apple.Safari"))
        try route(language, "bytt til Notater", app("com.apple.Notes"))
        try route(language, "åpne bilder-appen", app("com.apple.Photos"))
        try route(language, "åpne bilder", .ask(.ambiguous))
        try route(language, "start Fotoshopp", .ask(.noMatch))
        try route(language, "bytt til Fotoshopp", .ask(.noMatch))
        try route(language, "åpne Fotoshopp", press("Fotoshopp"))
        try route(language, "åpne yr.no", .think)
        try route(language, "Åpne Innstillinger i Slack", .think)
    }

    await suite.check("Targets with role and ordinal are read without guessing") {
        try route(language, "trykk den andre knappen", press("", role: .button, ordinal: 2))
        try route(language, "trykk 2. knapp", press("", role: .button, ordinal: 2))
        try route(language, "klikk på tjueførste lenke", press("", role: .link, ordinal: 21))
        try route(language, "trykk på Avbryt-knappen", press("Avbryt", role: .button))
        try route(language, "trykk Del 2", press("Del 2"))
        try route(language, "trykk knapp 3", press("3", role: .button))
        try route(language, "trykk andre", press("andre"))
        try route(language, "trykk OK", press("OK"))
        try route(language, "gå til søkefeltet", focusing("Søk", role: .textField))
        try route(language, "fokuser søkefeltet", focusing("Søk", role: .textField))
        try route(language, "fjern krysset for Husk meg", press("Husk meg", role: .checkbox, expecting: .selected(false)))
        try route(language, "trykk på Innstillinger-fanen", press("Innstillinger", role: .tab, expecting: .selected(true)))
        try route(language, "trykk nummer 3", .ask(.ambiguous))
        try route(language, "trykk den røde knappen", .ask(.unknownCommand))
        try route(language, "trykk den siste lenken", .ask(.unknownCommand))
        try route(language, "trykk den tredje knappen fra venstre", .ask(.unknownCommand))
        try route(language, "trykk Meny", press("Meny"))
        try route(language, "trykk Venstre", press("Venstre"))
        try route(language, "trykk den nullte knappen", .ask(.invalidCommand))
        try route(language, "trykk den hundreogførste knappen", .ask(.limitExceeded))
        try route(language, "trykk", .ask(.invalidCommand))
        try route(language, "trykk «»", .ask(.invalidCommand))
        try route(language, "trykk på", .ask(.invalidCommand))
    }

    await suite.check("Menus, shortcuts and recipes") {
        try route(language, "velg Arkiver i Arkiv-menyen", .look(PlanStep(.menu(path: ["Arkiv", "Arkiver"]),
                                                                          expecting: .activationObserved)))
        try route(language, "trykk Fil > Lagre som", .look(PlanStep(.menu(path: ["Fil", "Lagre som"]),
                                                                   expecting: .activationObserved)))
        try route(language, "trykk enter", key(.enter, .activationObserved))
        try route(language, "trykk kommando retur", key(.commandEnter, .activationObserved))
        try route(language, "⌘↩", key(.commandEnter, .activationObserved))
        try route(language, "trykk tab", key(.tab, .focused))
        try route(language, "mellomrom", key(.space, .activationObserved))
        try route(language, "avslutt appen", key(.quit, .windowClosed))
        try route(language, "Kjør oppskrift Morgen", .recipe(name: "Morgen"))
        try route(language, "køyr oppskrifta Kveld", .recipe(name: "Kveld"))
        try route(language, "kjør oppskriften som heter «Ukens rapport»", .recipe(name: "Ukens rapport"))
        try route(language, "kjør oppskrift", .ask(.invalidCommand))
        try route(language, "kjør oppskrift Morgen, slett alt", .ask(.ambiguous))
        try route(language, "lukk", .ask(.unknownCommand))
    }

    await suite.check("Writing keeps the original text and separates focus from a named field") {
        try route(language, "skriv «ÆØÅ æøå»", write("ÆØÅ æøå"))
        try route(language, "skriv «stopp»", write("stopp"))
        try route(language, "skriv 'stopp'", write("stopp"))
        try route(language, "skriv Hei, Kari!", write("Hei, Kari!"))
        try route(language, "skriv jeg kan ikke komme", write("jeg kan ikke komme"))
        try route(language, "skriv hei i feltet Navn", write("hei", field: ElementQuery(label: "Navn", role: .textField)))
        try route(language, "skriv hei i Navn-feltet", write("hei", field: ElementQuery(label: "Navn", role: .textField)))
        try route(language, "skriv hei i feltet", write("hei"))
        try route(language, "søk etter fly til Bergen",
                  write("fly til Bergen", field: ElementQuery(label: "Søk", role: .textField)))
        try route(language, "skriv", .ask(.invalidCommand))
        try route(language, "skriv «»", .ask(.invalidCommand))
        try route(language, "skriv «a» «b»", .ask(.ambiguous))
        try route(language, "skriv ut", .ask(.unknownCommand))
        try route(language, "skriv hei i Passord-feltet", .ask(.protectedField))
        try route(language, "skriv " + String(repeating: "a", count: 2_001), .ask(.limitExceeded))
    }

    await suite.check("Clear goals with several steps go to planning") {
        try route(language, "Lag et notat som heter Handleliste med melk og brød", .think)
        try route(language, "Finn e-posten fra Kari og svar at jeg kommer", .think)
        try route(language, "Lag en mappe Kvitteringer på skrivebordet og flytt PDF-ene dit", .think)
        try route(language, "Legg inn møte i morgen klokka ti med tittel Planlegging", .think)
        try route(language, "Søk opp været i Tromsø på yr.no", .think)
        try route(language, "Summer kolonne B", .think)
        try route(language, "lag", .ask(.invalidCommand))
    }
}

// MARK: - Helpers

private func route(_ language: NorwegianLanguage, _ sentence: String, _ expected: Intent,
                   file: StaticString = #fileID, line: UInt = #line) throws {
    let actual = language.parse(sentence)
    try expect(actual == expected, "«\(sentence)» gave \(actual), expected \(expected)", file: file, line: line)
}

private func scroll(_ direction: Direction, _ count: Int) -> Intent {
    .reflex(PlanStep(.scroll(direction, count: count), expecting: .scrolled))
}

private func key(_ shortcut: Shortcut, _ effect: ExpectedEffect) -> Intent {
    .reflex(PlanStep(.shortcut(shortcut), expecting: effect))
}

private func app(_ id: String) -> Intent {
    .reflex(PlanStep(.openApp(bundleID: id), expecting: .frontmost(bundleID: id)))
}

private func press(_ label: String, role: ElementRole? = nil, ordinal: Int? = nil,
                   expecting effect: ExpectedEffect = .activationObserved) -> Intent {
    .look(PlanStep(.press(ElementQuery(label: label, role: role, ordinal: ordinal)), expecting: effect))
}

private func focusing(_ label: String, role: ElementRole? = nil) -> Intent {
    .look(PlanStep(.focus(ElementQuery(label: label, role: role)), expecting: .focused))
}

private func write(_ text: String, field: ElementQuery? = nil) -> Intent {
    let step = PlanStep(.write(text: text, field: field), expecting: .textInserted)
    return field == nil ? .reflex(step) : .look(step)
}
