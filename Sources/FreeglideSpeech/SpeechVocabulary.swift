import Foundation

/// Small, local subset of FreeglideLanguage/Vocabulary.swift. Speech depends on Core
/// only. The shared test runner checks this list against the public lookup functions.
package enum SpeechVocabulary {
    package static let apps = ["Finder", "Notater", "Mail", "Safari", "Slack", "TextEdit", "Kalkulator", "Kalender"]
    package static let commands = ["bytt til", "start", "åpne", "lukk", "velg", "trykk",
                                   "klikk", "kryss av for", "søk etter", "skriv"]
    static let prompt = "Norske kommandoer. Rull, gå, " + commands.joined(separator: ", ")
        + ", angre, zoom. Apper: " + apps.joined(separator: ", ") + ". Stopp, ikke, nei, avbryt."

    // No dangerous verbs, user content, screen text, or history from earlier utterances.
    static let openings = ["Trykk", "Klikk", "Lukk", "Kryss av for", "Bytt til", "Zoom", "Ikke", "Ikkje", "Nei", "Stopp", "Avbryt"]

    /// Match only a whole, short phrase with a known role for each word. Never
    /// reconstruct an utterance by dropping words, punctuation, or a negation.
    package static func corrected(_ text: String) -> String {
        guard text.utf8.count <= 80 else { return text }
        let end = text.last.map { ".!".contains($0) } == true ? text.index(before: text.endIndex) : text.endIndex
        let tokens = text[..<end].split(separator: " ", omittingEmptySubsequences: false)
        guard (2...4).contains(tokens.count), tokens.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isLetter) })
        else { return text }
        let words = tokens.map { $0.lowercased() }
        let launch = ["åpne", "start"].contains(words[0]) ? 1 : (words.starts(with: ["bytt", "til"]) ? 2 : 0)
        if launch > 0 {
            let name = words.dropFirst(launch)
            if name.elementsEqual(["tekst", "edit"]) || name.elementsEqual(["text", "edit"]) {
                return String(text[..<tokens[launch].startIndex]) + "TextEdit" + text[end...]
            }
            // These are ordinary Norwegian words, potentially the actual object
            // instead of the app. Do not reinterpret "åpne notatet" as a launch.
            guard name.count == 1, !["notatet", "finner", "fiender", "kalendere"].contains(words[launch]),
                  let match = uniqueNeighbor(words[launch], in: apps, app: true) else { return text }
            return String(text[..<tokens[launch].startIndex]) + match + text[end...]
        }
        // Do not infer a click on arbitrary labels or any action in dictated text.
        guard words.count == 2, ["søk", "neste", "forrige", "avbryt"].contains(words[1]),
              let verb = uniqueNeighbor(words[0], in: ["trykk", "klikk"]) else { return text }
        return (tokens[0].first?.isUppercase == true ? verb.capitalized : verb) + text[tokens[0].endIndex...]
    }

    package static func uniqueNeighbor(_ word: String, in choices: [String], app: Bool = false) -> String? {
        // Norwegian spelling of the "ck" sound. Still require at most one edit,
        // including for e.g. Feinder → Finder. Never fuzzy-match short names like Mail.
        func key(_ value: String) -> String {
            let lower = value.lowercased()
            return app ? lower.replacingOccurrences(of: "ck", with: "kk") : lower
        }
        let input = key(word)
        guard input.count >= 5 else { return nil }
        var match: String?
        for choice in choices {
            let target = key(choice)
            guard choice.lowercased() != word.lowercased() else { return nil }
            guard target.count >= 5, abs(target.count - input.count) <= 1 else { continue }
            let prefix = zip(input, target).prefix(while: ==).count
            let left = input.dropFirst(prefix), right = target.dropFirst(prefix)
            // Skip one insertion, deletion or substitution at the first difference.
            let skipLeft = left.count >= right.count ? 1 : 0
            let skipRight = right.count >= left.count ? 1 : 0
            guard left.dropFirst(skipLeft) == right.dropFirst(skipRight) else { continue }
            guard match == nil else { return nil }
            match = choice
        }
        guard let match, match.count >= 7 || input.first == key(match).first else { return nil }
        return match
    }
}
