import Foundation
import NaturalLanguage

/// Labels in languages the danger word lists do not cover.
///
/// The word lists know bokmål, nynorsk, Swedish, Danish and English, with a few German and French core words.
/// A button in Polish, Turkish or Dutch can delete, send or pay without a word the lists know, so a button
/// chosen by name with such a label gets at least a yellow card. Three signs count, in this order:
/// letters from another writing system, Latin letters with marks the covered languages do not use, and the
/// system's language recognizer when it is sure. A window whose own text is clearly in another language
/// also counts, unless the label itself leans towards a covered language.
///
/// This is partial. A short label written only with letters the covered languages share, such as
/// «Eliminar» or «Comprar», can pass when the recognizer is unsure and the window is mixed.
enum LabelLanguage {
    /// Languages the word lists cover. «no» is what the recognizer sometimes reports for Norwegian.
    private static let home: Set<String> = ["nb", "nn", "no", "sv", "da", "en"]

    /// Letters with marks that bokmål, nynorsk, Swedish, Danish or English use, as in «På», «Öppna»,
    /// «Fortsæt», «Café», «vêr», «fôr», «òg» and «à 10 kr».
    private static let homeMarkedLetters: Set<Character> = ["æ", "ø", "å", "ä", "ö", "é", "è", "ê", "ó", "ò", "ô", "à"]

    /// Covered labels the recognizer mistakes for another language with high confidence.
    private static let knownHarmless: Set<String> = ["fet", "forgot password"]

    /// How sure the recognizer must be before a label or a window counts as another language.
    static let sure = 0.9

    /// Fewest letters in a window before its language is judged at all.
    private static let fewestWindowLetters = 40

    /// Most characters of window text the recognizer reads.
    private static let longestWindowText = 4_000

    /// True when the label is in a language the word lists do not cover and is not known to be harmless.
    /// `window` is the text of the whole window, or nil when only the label is known.
    static func isForeign(_ label: String, window: String? = nil) -> Bool {
        let text = label.precomposedStringWithCompatibilityMapping
        var letters = 0
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter:
                letters += 1
                if scalar.isASCII { continue }
                // Another writing system, such as Cyrillic, Greek, Arabic, Hebrew, Chinese or Thai.
                guard Script.of(scalar) == Script.latin else { return true }
                // Latin with marks the covered languages do not use, as in «Usuń», «Zrušit» or «Ação».
                let lower = Character(String(scalar)).lowercased()
                guard lower.count == 1, let letter = lower.first, homeMarkedLetters.contains(letter) else {
                    return true
                }
            default:
                continue
            }
        }
        // Digits and signs alone, as on a calculator, carry no language.
        guard letters > 0 else { return false }
        if knownHarmless.contains(LanguageText.fold(label)) { return false }
        let guess = Guess(text)
        if guess.isSurelyForeign { return true }
        guard let window, guess.homeShare < 0.5 else { return false }
        return Guess(window: window)?.isSurelyForeign == true
    }

    /// The recognizer's view of one text.
    private struct Guess {
        /// Chance that the text is in one of the covered languages.
        let homeShare: Double
        /// The most likely language is not covered, and the recognizer is sure of it.
        let isSurelyForeign: Bool

        init(_ text: String) {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            let hypotheses = recognizer.languageHypotheses(withMaximum: 10)
            homeShare = hypotheses.filter { LabelLanguage.home.contains($0.key.rawValue) }.map(\.value)
                .reduce(0, +)
            if let top = hypotheses.max(by: { $0.value < $1.value }) {
                isSurelyForeign = !LabelLanguage.home.contains(top.key.rawValue) && top.value >= LabelLanguage.sure
                    && homeShare < 0.05
            } else {
                isSurelyForeign = false
            }
        }

        /// Nil when the window has too little text to judge.
        init?(window: String) {
            let text = String(window.prefix(LabelLanguage.longestWindowText))
            guard text.unicodeScalars.lazy.filter(\.properties.isAlphabetic).count
                    >= LabelLanguage.fewestWindowLetters else { return nil }
            self.init(text)
        }
    }
}
