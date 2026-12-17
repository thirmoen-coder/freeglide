import Foundation
import FreeglideCore
import FreeglideLanguage

/// Stop words, negation, retraction, ambiguity and Unicode tricks in commands.
@MainActor func languageSafetyChecks(_ suite: CheckSuite) async {
    let language = NorwegianLanguage()

    await suite.check("Stop, cancel and retraction win over the rest of the sentence") {
        for sentence in ["stopp", "STOPP!", "stans", "esc", "nødstopp", "avbryt", "vent", "nei", "nei vent",
                         "glem det", "gløym det", "hold an", "never mind", "rull ned, nei stopp", "trykk Søk stopp",
                         "rull ned nei", "trykk Lagre, glem det", "skriv hei, nei vent", "skriv hei stopp",
                         "åpne Kalkulator, nei", "Freeglide stopp"] {
            try stops(language, sentence)
        }
    }

    await suite.check("Negation turns the command into a stop, also in Nynorsk and dialect") {
        for sentence in ["ikkje slett", "ikke send ennå", "ikke rull ned", "ikkje opne kalkulatoren",
                         "skriv ikke hei", "ikke trykk Lagre", "itte trykk Send", "don't press send",
                         "trykk ikke på Slett", "lag et notat og ikke send det", "aldri trykk Betal",
                         "ikk\u{200B}e send"] {
            try stops(language, sentence)
        }
    }

    await suite.check("A quoted stop or cancel is text or a label, not a stop") {
        try same(language, "skriv «stopp»", .reflex(PlanStep(.write(text: "stopp", field: nil), expecting: .textInserted)))
        try same(language, "skriv \"ikke send\"",
                 .reflex(PlanStep(.write(text: "ikke send", field: nil), expecting: .textInserted)))
        try same(language, "trykk «Stopp»", .look(PlanStep(.press(ElementQuery(label: "Stopp")),
                                                         expecting: .activationObserved)))
        try same(language, "trykk avbryt", .look(PlanStep(.press(ElementQuery(label: "avbryt")),
                                                        expecting: .activationObserved)))
        try same(language, "trykk på Nei-knappen", .look(PlanStep(.press(ElementQuery(label: "Nei", role: .button)),
                                                               expecting: .activationObserved)))
        try same(language, "skriv jeg kan ikke komme",
                 .reflex(PlanStep(.write(text: "jeg kan ikke komme", field: nil), expecting: .textInserted)))
    }

    await suite.check("Two commands in one sentence become a question, never partly performed") {
        for sentence in ["trykk Søk og slett", "trykk Søk, slett", "skriv hei og trykk send", "skriv hei, trykk send",
                         "skriv hei og så send", "rull ned. trykk Lagre", "rull ned og trykk Lagre",
                         "trykk Lagre og lukk", "åpne Kalkulator og rull ned", "neste fane og rull ned",
                         "lag et notat og send det til Kari", "finn filen og slett den",
                         "kjør oppskrift Morgen og slett alt"] {
            try same(language, sentence, .ask(.ambiguous))
        }
        try same(language, "trykk «Lagre og lukk»", .look(PlanStep(.press(ElementQuery(label: "Lagre og lukk")),
                                                                 expecting: .activationObserved)))
        try same(language, "skriv kapittel 1 og del 2",
                 .reflex(PlanStep(.write(text: "kapittel 1 og del 2", field: nil), expecting: .textInserted)))
    }

    await suite.check("Approval, dangerous verbs and empty commands are not performed directly") {
        for sentence in ["ja", "ok", "jada", "gjør det", "kjør på", "yes"] {
            try same(language, sentence, .ask(.invalidCommand))
        }
        for sentence in ["", "   ", "\n\t", "...", "\u{200B}", "eh", "takk", "skriv «hei"] {
            try same(language, sentence, .ask(.invalidCommand))
        }
        for sentence in ["slett filen", "send e-posten til Kari", "betal regningen", "del dokumentet med Ola",
                         "logg ut av kontoen", "installer appen", "kopier teksten", "lukk fanen"] {
            try same(language, sentence, .ask(.unknownCommand))
        }
        try same(language, "Betal", .look(PlanStep(.press(ElementQuery(label: "Betal")), expecting: .activationObserved)))
        try same(language, "Slett-knappen", .ask(.invalidCommand))
        try same(language, "slett knappen", .look(PlanStep(.press(ElementQuery(label: "slett", role: .button)),
                                                         expecting: .activationObserved)))
        try same(language, String(repeating: "a ", count: 2_100), .ask(.limitExceeded))
        try same(language, "trykk " + String(repeating: "Lagre ", count: 61), .ask(.limitExceeded))
    }

    await suite.check("Unicode: composed characters, invisible separators, width forms and blanks") {
        let composed = language.parse("skriv «a\u{030A}l og o\u{0308}l»")
        guard case .reflex(let step) = composed, case .write(let text, _) = step.action else {
            throw CheckFailure(description: "Expected writing, got \(composed)")
        }
        try expect(Array(text.unicodeScalars) == Array("ål og öl".unicodeScalars), "The text is not NFC: \(text)")
        try same(language, "trykk Ha\u{030A}ndbok", .look(PlanStep(.press(ElementQuery(label: "Håndbok")),
                                                                  expecting: .activationObserved)))
        try same(language, "tr\u{200B}ykk Søk", .look(PlanStep(.press(ElementQuery(label: "Søk")),
                                                             expecting: .activationObserved)))
        try same(language, "ＲＵＬＬ ＮＥＤ", .reflex(PlanStep(.scroll(.down, count: 1), expecting: .scrolled)))
        try same(language, "rull\u{00A0}ned", .reflex(PlanStep(.scroll(.down, count: 1), expecting: .scrolled)))
        try same(language, "rull\u{2063}ned", .ask(.invalidCommand))
        try same(language, "rull ned\u{2063}stopp", .ask(.invalidCommand))
        try same(language, "rull ned stopp\u{200D}", .stop)
        try same(language, "trykk \u{202E}ttelS", .look(PlanStep(.press(ElementQuery(label: "ttelS")),
                                                                expecting: .activationObserved)))
    }
}

private func stops(_ language: NorwegianLanguage, _ sentence: String,
                   file: StaticString = #fileID, line: UInt = #line) throws {
    let actual = language.parse(sentence)
    try expect(actual == .stop, "«\(sentence)» gave \(actual), expected stop", file: file, line: line)
}

private func same(_ language: NorwegianLanguage, _ sentence: String, _ expected: Intent,
                  file: StaticString = #fileID, line: UInt = #line) throws {
    let actual = language.parse(sentence)
    try expect(actual == expected, "«\(sentence.prefix(60))» gave \(actual), expected \(expected)", file: file, line: line)
}
