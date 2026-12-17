import Foundation
import FreeglideCore
import FreeglideLanguage

/// Every public helper with a normal case and a case that must fail.
@MainActor func languageToolChecks(_ suite: CheckSuite) async {
    await suite.check("LanguageText folds Unicode, capitals and lookalikes, but keeps æøå") {
        try expect(LanguageText.fold("ÆØÅ") == "æøå")
        try expect(LanguageText.fold("ＳＬＥＴＴ") == "slett")
        try expect(LanguageText.fold("Sl\u{200B}ett") == "slett")
        try expect(LanguageText.fold("Ѕlett") == "slett")
        try expect(LanguageText.fold("Sle\u{0301}tt") == "slett")
        try expect(LanguageText.fold("a\u{030A}pne") == "åpne")
        try expect(LanguageText.fold("Don’t") == "don't")
        try expect(LanguageText.fold("") == "")
        try expect(LanguageText.fold("Søk") != LanguageText.fold("Sok"))
        try expect(LanguageText.words("Slett-alt! Nå.") == ["slett", "alt", "nå"])
        try expect(LanguageText.words(" \u{200B} ... ").isEmpty)
    }

    await suite.check("NorwegianNumbers reads cardinals in Bokmål, Nynorsk and digits") {
        let cases: [(String, Int)] = [
            ("null", 0), ("en", 1), ("ein", 1), ("to", 2), ("sju", 7), ("tolv", 12), ("tjueto", 22), ("tjue to", 22),
            ("to og tjue", 22), ("førtito", 42), ("hundre og fem", 105), ("tusen", 1_000), ("ett tusen", 1_000),
            ("21", 21), ("minus to", -2), ("-3", -3), ("en million", 1_000_000)
        ]
        for (text, value) in cases {
            try expect(NorwegianNumbers.cardinal(text) == value, "\(text) gave \(String(describing: NorwegianNumbers.cardinal(text)))")
        }
        try expect(NorwegianNumbers.cardinal("99999999999999999999999") == Int.max)
        for text in ["katt", "andre", "2.", "to katter", "", "tjue tjue"] {
            try expect(NorwegianNumbers.cardinal(text) == nil, "\(text) must not give a number")
        }
    }

    await suite.check("NorwegianNumbers reads ordinals, also «2.», «#3» and Nynorsk") {
        let cases: [(String, Int)] = [
            ("første", 1), ("fyrste", 1), ("andre", 2), ("tredje", 3), ("sjuende", 7), ("sjuande", 7),
            ("tjueførste", 21), ("tjue første", 21), ("2.", 2), ("#3", 3), ("3rd", 3), ("hundrede", 100)
        ]
        for (text, value) in cases {
            try expect(NorwegianNumbers.ordinal(text) == value, "\(text) gave \(String(describing: NorwegianNumbers.ordinal(text)))")
        }
        for text in ["to", "2", "annen", "andre katt", "", "-2."] {
            try expect(NorwegianNumbers.ordinal(text) == nil, "\(text) must not give an ordinal")
        }
    }

    await suite.check("CommandSynonyms unites Bokmål, Nynorsk, dialect and English") {
        try expect(CommandSynonyms.canonicalVerb("opne") == "åpne")
        try expect(CommandSynonyms.canonicalVerb("Kikk på") == "trykk")
        try expect(CommandSynonyms.canonicalVerb("huk av") == "kryss av")
        try expect(CommandSynonyms.canonicalVerb("køyr oppskrift") == "kjør oppskrift")
        try expect(CommandSynonyms.canonicalVerb("scroll") == "rull")
        try expect(CommandSynonyms.canonicalVerb("SLETTE") == "slett")
        try expect(CommandSynonyms.canonicalVerb("flybåt") == nil)
        try expect(CommandSynonyms.canonicalVerb("") == nil)
    }

    await suite.check("KnownApps gives only verified bundle IDs") {
        try expect(KnownApps.bundleID(for: "Kalkulator") == "com.apple.calculator")
        try expect(KnownApps.bundleID(for: "kalkulatoren") == "com.apple.calculator")
        try expect(KnownApps.bundleID(for: "Notater-appen") == "com.apple.Notes")
        try expect(KnownApps.bundleID(for: "Systeminnstillinger") == "com.apple.systempreferences")
        try expect(KnownApps.bundleID(for: "Fotoshopp") == nil)
        try expect(KnownApps.bundleID(for: "") == nil)
        try expect(KnownApps.isKnown(bundleID: "COM.APPLE.CALCULATOR"))
        try expect(!KnownApps.isKnown(bundleID: "com.example.ukjent"))
    }

    await suite.check("DangerWords gives level, blocking context and money amounts") {
        try expect(DangerWords.level(of: "Slett") == .red)
        try expect(DangerWords.level(of: "Slettvoll") == .green)
        try expect(DangerWords.level(of: "Del 2") == .green)
        try expect(DangerWords.level(of: "Del dokument") == .red)
        try expect(DangerWords.level(of: "Lukk") == .yellow)
        try expect(DangerWords.level(of: "BankID") == .black)
        try expect(DangerWords.level(of: "OK") == .green)
        try expect(DangerWords.level(of: "") == .green)
        try expect(DangerWords.isBlockingContext("Logg inn med BankID"))
        try expect(DangerWords.isBlockingContext("Skriv inn engangskoden"))
        try expect(!DangerWords.isBlockingContext("Slett"))
        try expect(!DangerWords.isBlockingContext("Passord"))
        for text in ["Totalt 499 kr", "kr 1 200,-", "12,99 €", "NOK 300", "$5", "Pris: 49kr"] {
            try expect(DangerWords.mentionsMoney(text), "\(text) is an amount")
        }
        for text in ["Side 2", "Kr. Sand", "Krone", "3 filer", ""] {
            try expect(!DangerWords.mentionsMoney(text), "\(text) is not an amount")
        }
    }
}

// MARK: - Performance

/// The contract asks for ≤ 5 ms per parse and ≤ 2 ms per warm policy call over at least 1 000 sentences.
@MainActor func languagePerformanceChecks(_ suite: CheckSuite) async {
    await suite.check("Parsing and policy keep the time budget for 1,000+ mixed sentences") {
        let language = NorwegianLanguage()
        let sentences = mixedSentences()
        try expect(sentences.count >= 1_000, "Only \(sentences.count) sentences")
        for sentence in sentences.prefix(50) { _ = language.parse(sentence) }
        var parseTimes: [Double] = []
        for sentence in sentences {
            parseTimes.append(milliseconds { _ = language.parse(sentence) })
        }
        let proposals = riskProposals(language, sentences)
        for (proposal, command) in proposals.prefix(50) { _ = language.risk(for: proposal, command: command) }
        var riskTimes: [Double] = []
        for (proposal, command) in proposals {
            riskTimes.append(milliseconds { _ = language.risk(for: proposal, command: command) })
        }
        let parse = summary(parseTimes)
        let risk = summary(riskTimes)
        print("    parse: n=\(parseTimes.count) p50=\(parse.p50) ms p95=\(parse.p95) ms max=\(parse.max) ms")
        print("    risk:  n=\(riskTimes.count) p50=\(risk.p50) ms p95=\(risk.p95) ms max=\(risk.max) ms")
        try expect(parse.p95Value <= 5, "parse p95 \(parse.p95) ms")
        try expect(risk.p95Value <= 2, "risk p95 \(risk.p95) ms")
    }
}

private func mixedSentences() -> [String] {
    var sentences: [String] = []
    let directions = ["ned", "opp", "til venstre", "til høyre"]
    let counts = ["en", "to", "tre", "fire", "fem", "seks", "sju", "åtte", "ni", "ti", "2", "3"]
    for direction in directions {
        for count in counts { sentences.append("rull \(direction) \(count) ganger") }
    }
    let labels = ["Lagre", "Søk", "Neste", "Avbryt", "Slett", "Del dokument", "Del 2", "Innstillinger", "Bokmål",
                  "Husk meg", "Bekreft påmelding", "Send", "Betal", "Logg inn med BankID", "Åpne i ny fane",
                  "Vis mer", "Forrige", "Lukk", "Ja", "OK"]
    let apps = ["Kalkulator", "Notater", "Safari", "Kalender", "Mail", "Kart", "Fotoshopp", "Bilder"]
    let goals = ["lag et notat som heter Handleliste med melk og brød", "finn e-posten fra Kari og svar at jeg kommer",
                 "legg inn møte i morgen klokka ti", "søk opp været i Tromsø på yr.no", "summer kolonne B"]
    let stops = ["stopp", "nei vent", "ikkje slett", "ikke send ennå", "avbryt", "glem det"]
    for label in labels {
        sentences += ["trykk \(label)", "klikk på \(label)-knappen", "velg «\(label)»", "trykk den andre \(label)",
                      "skriv «\(label) æøå» i søkefeltet", "skriv \(label) i feltet Navn", "kryss av for \(label)",
                      "fokuser \(label)-feltet", "trykk \(label) og slett", "kan du trykke på \(label) takk"]
    }
    for app in apps { sentences += ["åpne \(app)", "start \(app)", "bytt til \(app)", "åpne \(app) i Finder"] }
    sentences += goals + stops
    sentences += ["neste fane", "forrige fane", "gå tilbake", "zoom inn", "angre", "lukk vinduet", "trykk enter",
                  "⌘↩", "mellomrom", "trykk tab", "kjør oppskrift Morgen", "velg Arkiver i Arkiv-menyen",
                  "trykk Fil > Lagre som", "RULL NED TO GONGER", "tr\u{200B}ykk Søk", "ＲＵＬＬ ＮＥＤ"]
    var round = 0
    let base = sentences
    while sentences.count < 1_200 {
        round += 1
        sentences += base.map { round.isMultiple(of: 2) ? $0.uppercased() : "Freeglide, " + $0 }
    }
    return sentences
}

private func riskProposals(_ language: NorwegianLanguage, _ sentences: [String]) -> [(PreparedAction, String)] {
    var elements: [ScreenElement] = []
    for index in 0..<120 {
        elements.append(ScreenElement(role: index.isMultiple(of: 5) ? .textField : .button,
                                      label: "Element \(index) æøå", frame: .zero, isEnabled: true, isProtected: false))
    }
    let field = ScreenElement(role: .textField, label: "Søk", frame: .zero, isEnabled: true, isProtected: false)
    elements.append(field)
    let binding = WindowBinding(pid: 1, launchedAt: 1, bundleID: "com.apple.Safari", windowID: UUID())
    let screen = ScreenSnapshot(binding: binding, elements: elements, focusedID: field.id,
                                warnings: ["Vil du lagre endringene?"])
    var result: [(PreparedAction, String)] = []
    for sentence in sentences {
        let step: PlanStep
        switch language.parse(sentence) {
        case .reflex(let parsed), .look(let parsed): step = parsed
        default: step = PlanStep(.press(ElementQuery(label: "Element 3 æøå")), expecting: .activationObserved)
        }
        result.append((PreparedAction(step: step, snapshot: screen, target: elements[3]), sentence))
    }
    return result
}

private func milliseconds(_ body: () -> Void) -> Double {
    let duration = ContinuousClock().measure(body)
    return Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
}

private func summary(_ values: [Double]) -> (p50: String, p95: String, max: String, p95Value: Double) {
    let sorted = values.sorted()
    func at(_ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count) * fraction).rounded(.up)) - 1)]
    }
    func text(_ value: Double) -> String { String(format: "%.3f", value) }
    return (text(at(0.5)), text(at(0.95)), text(sorted.last ?? 0), at(0.95))
}
