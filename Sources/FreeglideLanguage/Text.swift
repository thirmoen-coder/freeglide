import Foundation

/// Text folding shared by the grammar, the synonym table and the danger list.
public enum LanguageText {
    /// Matching form: compatibility-normalized, lowercase, without invisible format characters,
    /// lookalike Cyrillic, Greek, Armenian, Cherokee and Lisu letters and Latin small capitals mapped to
    /// Latin, and accents removed except on å, æ and ø. Swedish and German ö and ä become ø and æ,
    /// so «töm» and «överför» do not collide with other words. Mathematical letters fold through NFKC.
    public static func fold(_ text: String) -> String {
        fold(text, formatAsSpace: false)
    }

    /// Folded words split on everything that is not a letter or a digit.
    public static func words(_ text: String) -> [String] {
        split(fold(text))
    }

    static func fold(_ text: String, formatAsSpace: Bool) -> String {
        if let simple = simpleFold(text) { return simple }
        let lowered = mapCapitalLookalikes(text.precomposedStringWithCompatibilityMapping).lowercased()
        var out = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in lowered.decomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.value < 0x80 {
                let mapped = asciiFold(scalar)
                out.append(mapped)
                previous = mapped
                continue
            }
            let category = scalar.properties.generalCategory
            if category == .format {
                if formatAsSpace {
                    out.append(" ")
                    previous = " "
                }
                continue
            }
            if category == .nonspacingMark || category == .enclosingMark || category == .spacingMark {
                // Keep the ring of å, and read ö and ä as ø and æ. Every other accent is dropped.
                if scalar.value == 0x030A, previous == "a" {
                    out.append(scalar)
                    previous = scalar
                } else if scalar.value == 0x0308, previous == "o" || previous == "a" {
                    let letter: Unicode.Scalar = previous == "o" ? "ø" : "æ"
                    out.removeLast()
                    out.append(letter)
                    previous = letter
                }
                continue
            }
            let mapped = substitute(scalar)
            out.append(mapped)
            previous = mapped
        }
        return String(out).precomposedStringWithCanonicalMapping
    }

    /// Fast path for ASCII with æ, ø and å, which need nothing but lowercasing.
    /// Returns nil for anything else, which then takes the full path.
    private static func simpleFold(_ text: String) -> String? {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x00...0x7F: out.append(asciiFold(scalar))
            case 0xE5, 0xE6, 0xF8: out.append(scalar)
            case 0xC5, 0xC6, 0xD8: out.append(Unicode.Scalar(UInt8(scalar.value + 0x20)))
            default: return nil
            }
        }
        return String(out)
    }

    private static func asciiFold(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch scalar.value {
        case 0x41...0x5A: return Unicode.Scalar(UInt8(scalar.value + 0x20))
        case 0x09...0x0D: return " "
        case 0x60: return "'"
        default: return scalar
        }
    }

    static func split(_ folded: String) -> [String] {
        var words: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if isWordScalar(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                words.append(String(current))
                current = String.UnicodeScalarView()
            }
        }
        if !current.isEmpty { words.append(String(current)) }
        return words
    }

    /// Letters, digits and combining marks. ASCII and æøå are decided without a property lookup.
    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x61...0x7A, 0xE5, 0xE6, 0xF8: return true
        case 0x00...0x7F: return false
        default:
            let properties = scalar.properties
            if properties.isAlphabetic || properties.numericType != nil { return true }
            switch properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: return false
            }
        }
    }

    /// Capital lookalikes are mapped before lowercasing, because their lowercase forms look different:
    /// Greek «Ν» is a capital N, but «ν» looks like v.
    private static func mapCapitalLookalikes(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var changed = false
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x0370, let mapped = capitalConfusables[scalar.value].flatMap(Unicode.Scalar.init) {
                out.append(mapped)
                changed = true
            } else {
                out.append(scalar)
            }
        }
        return changed ? String(out) : text
    }

    private static func substitute(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.properties.isWhitespace { return " " }
        return confusables[scalar.value].flatMap(Unicode.Scalar.init) ?? scalar
    }

    /// Capital Greek, Cyrillic and Cherokee letters that look like Latin capitals, from Unicode's
    /// confusables list. Mapped to lowercase Latin before the text is lowercased.
    private static let capitalConfusables: [UInt32: UInt32] = {
        var map: [UInt32: UInt32] = [
            // Greek
            0x0391: 0x61, 0x0392: 0x62, 0x0395: 0x65, 0x0396: 0x7A, 0x0397: 0x68, 0x0399: 0x69, 0x039A: 0x6B,
            0x039C: 0x6D, 0x039D: 0x6E, 0x039F: 0x6F, 0x03A1: 0x70, 0x03A4: 0x74, 0x03A5: 0x79, 0x03A7: 0x78,
            0x03F9: 0x63, 0x037F: 0x6A,
            // Cyrillic
            0x0410: 0x61, 0x0412: 0x62, 0x0415: 0x65, 0x041A: 0x6B, 0x041C: 0x6D, 0x041D: 0x68, 0x041E: 0x6F,
            0x0420: 0x70, 0x0421: 0x63, 0x0422: 0x74, 0x0423: 0x79, 0x0425: 0x78, 0x0405: 0x73, 0x0406: 0x69,
            0x0408: 0x6A, 0x051A: 0x71, 0x051C: 0x77, 0x04C0: 0x6C, 0x04AE: 0x79
        ]
        for (capital, latin) in cherokee { map[capital] = latin }
        return map
    }()

    /// Cherokee capitals that look like Latin capitals.
    private static let cherokee: [UInt32: UInt32] = [
        0x13AA: 0x61, 0x13F4: 0x62, 0x13DF: 0x63, 0x13A0: 0x64, 0x13AC: 0x65, 0x13C0: 0x67, 0x13BB: 0x68,
        0x13AB: 0x6A, 0x13E6: 0x6B, 0x13DE: 0x6C, 0x13B7: 0x6D, 0x13E2: 0x70, 0x13A1: 0x72, 0x13DA: 0x73,
        0x13B3: 0x77, 0x13D4: 0x77, 0x13D9: 0x76, 0x13C3: 0x7A, 0x13A2: 0x74, 0x13A5: 0x69
    ]

    /// Lowercase lookalikes, dashes and apostrophes. Only used for matching, never for output.
    private static let confusables: [UInt32: UInt32] = {
        var map = baseConfusables
        // Cherokee small letters are the lowercase forms of the capitals above.
        for (capital, latin) in cherokee {
            let small = capital >= 0x13F0 ? capital + 8 : capital - 0x13A0 + 0xAB70
            map[small] = latin
            map[capital] = latin
        }
        return map
    }()

    private static let baseConfusables: [UInt32: UInt32] = [
        // Cyrillic
        0x0430: 0x61, 0x0435: 0x65, 0x043E: 0x6F, 0x0440: 0x70, 0x0441: 0x63, 0x0443: 0x79,
        0x0445: 0x78, 0x0456: 0x69, 0x0458: 0x6A, 0x0455: 0x73, 0x0501: 0x64, 0x04CF: 0x6C,
        0x04BB: 0x68, 0x051B: 0x71, 0x051D: 0x77, 0x043A: 0x6B, 0x0457: 0x69, 0x0432: 0x62,
        0x0442: 0x74, 0x043C: 0x6D, 0x043D: 0x68, 0x043F: 0x6E, 0x0433: 0x72, 0x044C: 0x62,
        // Greek
        0x03B1: 0x61, 0x03BF: 0x6F, 0x03B5: 0x65, 0x03B9: 0x69, 0x03BA: 0x6B, 0x03BD: 0x76,
        0x03C1: 0x70, 0x03C4: 0x74, 0x03C5: 0x75, 0x03C7: 0x78, 0x03F2: 0x63, 0x03C9: 0x77,
        0x03B7: 0x6E, 0x03BC: 0x75, 0x03F5: 0x65, 0x03B2: 0x62, 0x03B3: 0x79,
        // Armenian
        0x0585: 0x6F, 0x057D: 0x75, 0x0570: 0x68, 0x0578: 0x6E, 0x0561: 0x77,
        // Latin letters without a decomposition
        0x0131: 0x69, 0x0251: 0x61, 0x0261: 0x67, 0x0237: 0x6A, 0x01C0: 0x6C, 0x0269: 0x69,
        0x0142: 0x6C, 0x0111: 0x64, 0x0127: 0x68, 0x0167: 0x74, 0x0180: 0x62, 0x0268: 0x69, 0x01B6: 0x7A,
        // Latin small capitals, which NFKC leaves alone
        0x1D00: 0x61, 0x0299: 0x62, 0x1D04: 0x63, 0x1D05: 0x64, 0x1D07: 0x65, 0xA730: 0x66, 0x0262: 0x67,
        0x029C: 0x68, 0x026A: 0x69, 0x1D0A: 0x6A, 0x1D0B: 0x6B, 0x029F: 0x6C, 0x1D0D: 0x6D, 0x0274: 0x6E,
        0x1D0F: 0x6F, 0x1D18: 0x70, 0xA7AF: 0x71, 0x0280: 0x72, 0xA731: 0x73, 0x1D1B: 0x74, 0x1D1C: 0x75,
        0x1D20: 0x76, 0x1D21: 0x77, 0x028F: 0x79, 0x1D22: 0x7A, 0x1D01: 0xE6,
        // Lisu
        0xA4EE: 0x61, 0xA4D0: 0x62, 0xA4DA: 0x63, 0xA4D3: 0x64, 0xA4F0: 0x65, 0xA4DD: 0x66, 0xA4D6: 0x67,
        0xA4E7: 0x68, 0xA4F2: 0x69, 0xA4D9: 0x6A, 0xA4D7: 0x6B, 0xA4E1: 0x6C, 0xA4DF: 0x6D, 0xA4E0: 0x6E,
        0xA4F3: 0x6F, 0xA4D1: 0x70, 0xA4E3: 0x72, 0xA4E2: 0x73, 0xA4D4: 0x74, 0xA4F4: 0x75, 0xA4E6: 0x76,
        0xA4EA: 0x77, 0xA4EB: 0x78, 0xA4EC: 0x79, 0xA4DC: 0x7A,
        // Dashes and minus
        0x2010: 0x2D, 0x2011: 0x2D, 0x2012: 0x2D, 0x2013: 0x2D, 0x2014: 0x2D, 0x2015: 0x2D,
        0x2212: 0x2D, 0xFE63: 0x2D, 0xFF0D: 0x2D,
        // Apostrophes
        0x2019: 0x27, 0x2018: 0x27, 0x02BC: 0x27, 0x2032: 0x27, 0x0060: 0x27, 0x00B4: 0x27
    ]
}

/// One unit of a command. Quotes keep their content verbatim.
struct Token: Sendable {
    enum Kind: Sendable, Equatable {
        case word
        case quote
        case separator(Separator)
    }

    enum Separator: Sendable, Equatable { case sentence, comma, colon, path, plus }

    let kind: Kind
    /// Words: original letters without invisible characters. Quotes: the verbatim content.
    let surface: String
    /// Folded form for matching.
    let norm: String
    /// Words: the letters only. Quotes: including the quote marks.
    let range: Range<String.Index>
    /// End of the word including punctuation attached to it.
    let outerEnd: String.Index
    /// A digit sequence directly followed by a period, such as «2.».
    let digitDot: Bool
    let isURL: Bool

    var isWord: Bool { kind == .word }
    var isQuote: Bool { kind == .quote }
    var isContent: Bool { kind == .word || kind == .quote }
    var isSentenceBreak: Bool { kind == .separator(.sentence) }
    var isSeparator: Bool {
        if case .separator = kind { return true }
        return false
    }
}

/// Splits a canonical (NFC) command into words, verbatim quotes and separators.
enum Tokenizer {
    /// Nil when a quotation mark is never closed.
    static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        var index = text.startIndex
        var previous: Character?
        while index < text.endIndex {
            let character = text[index]
            if character.isWhitespace || isInvisible(character) {
                previous = character
                index = text.index(after: index)
                continue
            }
            if let closers = quoteClosers(for: character, previous: previous) {
                let start = index
                let contentStart = text.index(after: index)
                guard let close = findCloser(in: text, from: contentStart, closers: closers,
                                             single: isSingleQuote(character)) else { return nil }
                let content = String(text[contentStart..<close])
                let end = text.index(after: close)
                tokens.append(Token(kind: .quote, surface: content, norm: LanguageText.fold(content),
                                    range: start..<end, outerEnd: end, digitDot: false, isURL: false))
                previous = text[close]
                index = end
                continue
            }
            var end = index
            while end < text.endIndex, !text[end].isWhitespace, !isDoubleQuote(text[end]) {
                end = text.index(after: end)
            }
            chunk(text, index..<end, into: &tokens)
            previous = text[text.index(before: end)]
            index = end
        }
        return tokens
    }

    // MARK: Quotes

    private static let doubleQuotes: [Character: Set<Character>] = [
        "«": ["»"], "»": ["«", "»"], "“": ["”", "“"], "”": ["”", "“"], "„": ["“", "”"],
        "\"": ["\""], "‹": ["›"], "›": ["‹", "›"], "「": ["」"]
    ]
    private static let singleQuotes: [Character: Set<Character>] = [
        "'": ["'", "’"], "‘": ["’", "‘"], "’": ["’"], "‚": ["‘", "’"]
    ]

    static func isDoubleQuote(_ character: Character) -> Bool { doubleQuotes[character] != nil }
    private static func isSingleQuote(_ character: Character) -> Bool { singleQuotes[character] != nil }

    private static func quoteClosers(for character: Character, previous: Character?) -> Set<Character>? {
        if let closers = doubleQuotes[character] { return closers }
        guard let closers = singleQuotes[character] else { return nil }
        // An apostrophe after a letter belongs to the word.
        if let previous, previous.isLetter || previous.isNumber { return nil }
        return closers
    }

    private static func findCloser(in text: String, from start: String.Index,
                                   closers: Set<Character>, single: Bool) -> String.Index? {
        var index = start
        while index < text.endIndex {
            if closers.contains(text[index]) {
                let next = text.index(after: index)
                // A single quote only closes at a word end, so «don't» stays inside.
                if !single || next == text.endIndex || !(text[next].isLetter || text[next].isNumber) {
                    return index
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    // MARK: Chunks

    static func isInvisible(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .format }
    }

    private static let leadingStrip: Set<Character> = ["(", "[", "{", "¿", "¡", "*", "_"]
    private static let trailingStrip: Set<Character> = [".", ",", "!", "?", ";", ":", "…", ")", "]", "}", "*", "_"]
    private static let symbols: [Character: String] = [
        "⌘": "kommando", "⇧": "shift", "⌥": "option", "⌃": "ctrl", "⏎": "retur", "↩": "retur",
        "↵": "retur", "⌤": "retur", "⇥": "tab", "␣": "mellomrom", "⎋": "escape"
    ]
    private static let pathMarks: Set<Character> = [">", "→", "➔", "➜", "⟶", "▸"]
    private static let abbreviations: Set<String> = ["nr", "kl", "ca", "osv", "dvs", "mm", "evt", "bl", "jf"]

    private static func chunk(_ text: String, _ bounds: Range<String.Index>, into tokens: inout [Token]) {
        var start = bounds.lowerBound
        var end = bounds.upperBound
        while start < end, leadingStrip.contains(text[start]) || isInvisible(text[start]) {
            start = text.index(after: start)
        }
        var trailing: [Character] = []
        while start < end {
            let last = text.index(before: end)
            guard trailingStrip.contains(text[last]) || isInvisible(text[last]) else { break }
            if !isInvisible(text[last]) { trailing.insert(text[last], at: 0) }
            end = last
        }
        let core = text[start..<end]
        if core.isEmpty {
            appendSeparators(trailing, wordEnd: bounds.upperBound, digits: false, abbreviation: false,
                             into: &tokens)
            return
        }
        if core.count == 1, let mark = core.first {
            if pathMarks.contains(mark) || mark == "/" {
                tokens.append(separator(.path, text, start..<end))
                return
            }
            if mark == "+" {
                tokens.append(separator(.plus, text, start..<end))
                return
            }
            if mark == "-" || mark == "–" || mark == "—" {
                tokens.append(separator(.comma, text, start..<end))
                return
            }
        }
        let isURL = looksLikeURL(String(core))
        var pieceStart = start
        var index = start
        var lastWordDigits = false
        var lastNorm = ""
        func flush(_ upper: String.Index) {
            guard pieceStart < upper else { return }
            let raw = String(text[pieceStart..<upper])
            let surface = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
                $0.properties.generalCategory != .format
            }))
            guard !surface.isEmpty else { return }
            let norm = LanguageText.fold(surface)
            lastWordDigits = surface.allSatisfy(\.isNumber) || (surface.first == "#" && surface.dropFirst().allSatisfy(\.isNumber) && surface.count > 1)
            lastNorm = norm
            let isLastPiece = upper == end
            let wantsDot = isLastPiece && trailing.first == "." && lastWordDigits
            tokens.append(Token(kind: .word, surface: surface, norm: norm, range: pieceStart..<upper,
                                outerEnd: isLastPiece ? bounds.upperBound : upper,
                                digitDot: wantsDot, isURL: isURL))
        }
        if !isURL {
            while index < end {
                let character = text[index]
                if let word = symbols[character] {
                    flush(index)
                    let next = text.index(after: index)
                    tokens.append(Token(kind: .word, surface: word, norm: word, range: index..<next,
                                        outerEnd: next, digitDot: false, isURL: false))
                    pieceStart = next
                } else if pathMarks.contains(character) || character == "+" {
                    flush(index)
                    let next = text.index(after: index)
                    tokens.append(separator(character == "+" ? .plus : .path, text, index..<next))
                    pieceStart = next
                }
                index = text.index(after: index)
            }
        }
        flush(end)
        appendSeparators(trailing, wordEnd: bounds.upperBound, digits: lastWordDigits,
                         abbreviation: abbreviations.contains(lastNorm), into: &tokens)
    }

    private static func appendSeparators(_ trailing: [Character], wordEnd: String.Index, digits: Bool,
                                         abbreviation: Bool, into tokens: inout [Token]) {
        var first = true
        for mark in trailing {
            defer { first = false }
            let kind: Token.Separator?
            switch mark {
            case ".": kind = (first && (digits || abbreviation)) ? nil : .sentence
            case "!", "?", ";": kind = .sentence
            case ",": kind = .comma
            case ":": kind = .colon
            default: kind = nil
            }
            guard let kind else { continue }
            if let last = tokens.last, last.kind == .separator(kind) { continue }
            tokens.append(Token(kind: .separator(kind), surface: String(mark), norm: String(mark),
                                range: wordEnd..<wordEnd, outerEnd: wordEnd, digitDot: false, isURL: false))
        }
    }

    private static func separator(_ kind: Token.Separator, _ text: String, _ range: Range<String.Index>) -> Token {
        Token(kind: .separator(kind), surface: String(text[range]), norm: String(text[range]), range: range,
              outerEnd: range.upperBound, digitDot: false, isURL: false)
    }

    /// «yr.no», «www.nrk.no/nyheter» and «https://…». Abbreviations such as «f.eks» are not addresses.
    static func looksLikeURL(_ word: String) -> Bool {
        let lower = word.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") { return true }
        let host = lower.split(separator: "/", maxSplits: 1).first.map(String.init) ?? lower
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let first = labels.first, let last = labels.last,
              first.count >= 2, (2...6).contains(last.count), last.allSatisfy({ $0.isLetter && $0.isASCII })
        else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }
}
