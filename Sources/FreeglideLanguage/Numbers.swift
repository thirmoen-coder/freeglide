import Foundation

/// Norwegian numbers in bokmål, nynorsk, common spoken forms and digits.
/// Values saturate at `Int.max` instead of overflowing.
public enum NorwegianNumbers {
    /// The whole phrase as a cardinal, such as «tjueto», «tjue to», «hundre og fem», «21» or «minus to».
    public static func cardinal(_ text: String) -> Int? {
        guard let tokens = Tokenizer.tokenize(text.precomposedStringWithCanonicalMapping)?.filter(\.isWord),
              !tokens.isEmpty, let match = read(tokens, at: 0), match.length == tokens.count, !match.isOrdinal
        else { return nil }
        return match.value
    }

    /// The whole phrase as a one-based ordinal, such as «andre», «2.», «tjueførste», «fyrste» or «#3».
    public static func ordinal(_ text: String) -> Int? {
        guard let tokens = Tokenizer.tokenize(text.precomposedStringWithCanonicalMapping)?.filter(\.isWord),
              !tokens.isEmpty, let match = read(tokens, at: 0), match.length == tokens.count, match.isOrdinal
        else { return nil }
        return match.value
    }

    struct Match: Sendable, Equatable {
        /// Negative for «minus to» and «-2».
        let value: Int
        let isOrdinal: Bool
        /// Number of word tokens consumed.
        let length: Int
    }

    /// Longest valid number that starts at `index`. Separators end a number.
    static func read(_ tokens: [Token], at index: Int) -> Match? {
        guard index < tokens.count, tokens[index].isWord else { return nil }
        if tokens[index].norm == "minus", let rest = read(tokens, at: index + 1), !rest.isOrdinal, rest.value >= 0 {
            return Match(value: -rest.value, isOrdinal: false, length: rest.length + 1)
        }
        if let digits = readDigits(tokens[index]) { return digits }
        var morphemes: [Morpheme] = []
        var best: Match?
        var cursor = index
        while cursor < tokens.count, tokens[cursor].isWord {
            let norm = tokens[cursor].norm
            guard let parts = norm == "og" ? [.og] : segment(norm) else { break }
            morphemes += parts
            if let value = evaluate(morphemes) {
                best = Match(value: value.value, isOrdinal: value.ordinal, length: cursor - index + 1)
            }
            if endsWithOrdinal(morphemes) { break }
            cursor += 1
        }
        return best
    }

    private static func endsWithOrdinal(_ morphemes: [Morpheme]) -> Bool {
        if case .ordinal = morphemes.last { return true }
        return false
    }

    private static func readDigits(_ token: Token) -> Match? {
        var text = Substring(token.norm)
        var negative = false
        var ordinal = token.digitDot
        if text.first == "#" {
            ordinal = true
            text = text.dropFirst()
        } else if text.first == "-" || text.first == "+" {
            negative = text.first == "-"
            text = text.dropFirst()
        }
        for suffix in ["st", "nd", "rd", "th"] where text.hasSuffix(suffix) && text.count > suffix.count {
            ordinal = true
            text = text.dropLast(suffix.count)
            break
        }
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let trimmed = text.drop { $0 == "0" }
        let value = trimmed.count > 18 ? Int.max : (Int(trimmed) ?? 0)
        if negative && ordinal { return nil }
        return Match(value: negative ? -value : value, isOrdinal: ordinal, length: 1)
    }

    // MARK: Morphemes

    enum Kind: Sendable, Equatable { case unit, teen, ten, hundred, scale }

    enum Morpheme: Sendable, Equatable {
        case cardinal(Int, Kind)
        case ordinal(Int, Kind)
        case og
    }

    private static let cardinals: [String: (Int, Kind)] = {
        var table: [String: (Int, Kind)] = [:]
        let units: [(Int, [String])] = [
            (0, ["null", "zero"]), (1, ["en", "ein", "ett", "eitt", "ei", "eit", "one"]),
            (2, ["to", "two"]), (3, ["tre", "three"]), (4, ["fire", "four"]), (5, ["fem", "five"]),
            (6, ["seks", "six"]), (7, ["sju", "syv", "seven"]), (8, ["åtte", "eight"]), (9, ["ni", "nine"])
        ]
        let teens: [(Int, [String])] = [
            (10, ["ti", "ten"]), (11, ["elleve", "elve", "eleven"]), (12, ["tolv", "twelve"]),
            (13, ["tretten"]), (14, ["fjorten"]), (15, ["femten"]), (16, ["seksten"]), (17, ["sytten", "søtten"]),
            (18, ["atten"]), (19, ["nitten"])
        ]
        let tens: [(Int, [String])] = [
            (20, ["tjue", "tyve", "twenty"]), (30, ["tretti", "tredve", "thirty"]), (40, ["førti"]),
            (50, ["femti"]), (60, ["seksti"]), (70, ["sytti", "søtti"]), (80, ["åtti"]), (90, ["nitti"])
        ]
        for (value, words) in units { for word in words { table[word] = (value, .unit) } }
        for (value, words) in teens { for word in words { table[word] = (value, .teen) } }
        for (value, words) in tens { for word in words { table[word] = (value, .ten) } }
        for word in ["hundre", "hundred"] { table[word] = (100, .hundred) }
        for word in ["tusen", "thousand"] { table[word] = (1_000, .scale) }
        for word in ["million", "millioner", "millionar"] { table[word] = (1_000_000, .scale) }
        for word in ["milliard", "milliarder", "milliardar"] { table[word] = (1_000_000_000, .scale) }
        return table
    }()

    private static let ordinals: [String: (Int, Kind)] = {
        var table: [String: (Int, Kind)] = [:]
        let entries: [(Int, Kind, [String])] = [
            (0, .unit, ["nullte", "zeroth"]), (1, .unit, ["første", "fyrste", "first"]),
            (2, .unit, ["andre", "second"]),
            (3, .unit, ["tredje", "third"]), (4, .unit, ["fjerde", "fourth"]), (5, .unit, ["femte", "fifth"]),
            (6, .unit, ["sjette", "sixth"]), (7, .unit, ["sjuende", "syvende", "sjuande", "seventh"]),
            (8, .unit, ["åttende", "åttande", "eighth"]), (9, .unit, ["niende", "niande", "ninth"]),
            (10, .teen, ["tiende", "tiande", "tenth"]), (11, .teen, ["ellevte"]), (12, .teen, ["tolvte"]),
            (13, .teen, ["trettende", "trettande"]), (14, .teen, ["fjortende", "fjortande"]),
            (15, .teen, ["femtende", "femtande"]), (16, .teen, ["sekstende", "sekstande"]),
            (17, .teen, ["syttende", "syttande"]), (18, .teen, ["attende", "attande"]),
            (19, .teen, ["nittende", "nittande"]), (20, .ten, ["tjuende", "tjuande", "tyvende"]),
            (30, .ten, ["trettiende", "trettiande", "tredevte"]), (40, .ten, ["førtiende", "førtiande"]),
            (50, .ten, ["femtiende", "femtiande"]), (60, .ten, ["sekstiende", "sekstiande"]),
            (70, .ten, ["syttiende", "syttiande"]), (80, .ten, ["åttiende", "åttiande"]),
            (90, .ten, ["nittiende", "nittiande"]), (100, .hundred, ["hundrede"]), (1_000, .scale, ["tusende"])
        ]
        for (value, kind, words) in entries { for word in words { table[word] = (value, kind) } }
        return table
    }()

    private static let pieces: [String] = {
        (Array(cardinals.keys) + Array(ordinals.keys) + ["og"]).sorted { $0.count > $1.count }
    }()

    /// Splits a written-together number such as «tjueførste» or «hundreogto». Nil if any part is unknown.
    static func segment(_ word: String) -> [Morpheme]? {
        guard !word.isEmpty, word.count <= 40 else { return nil }
        if let whole = morpheme(word) { return [whole] }
        var result: [Morpheme]?
        func search(_ rest: Substring, _ acc: [Morpheme]) {
            guard result == nil else { return }
            if rest.isEmpty {
                if evaluate(acc) != nil { result = acc }
                return
            }
            for piece in pieces where rest.hasPrefix(piece) {
                guard let part = morpheme(piece) else { continue }
                if part == .og, acc.isEmpty { continue }
                search(rest.dropFirst(piece.count), acc + [part])
                if result != nil { return }
            }
        }
        search(Substring(word), [])
        return result
    }

    private static func morpheme(_ word: String) -> Morpheme? {
        if word == "og" { return .og }
        if let (value, kind) = cardinals[word] { return .cardinal(value, kind) }
        if let (value, kind) = ordinals[word] { return .ordinal(value, kind) }
        return nil
    }

    private enum Last: Equatable { case none, unit, teen, ten, hundred, scale, og }

    /// Value of a morpheme sequence. Nil for invalid orders such as «to tre» or a trailing «og».
    static func evaluate(_ morphemes: [Morpheme]) -> (value: Int, ordinal: Bool)? {
        guard !morphemes.isEmpty else { return nil }
        var total = 0
        var group = 0
        var last = Last.none
        var beforeOg = Last.none
        func open(_ allowed: Set<String>) -> Bool {
            switch last {
            case .none: return allowed.contains("none")
            case .unit: return allowed.contains("unit")
            case .teen: return allowed.contains("teen")
            case .ten: return allowed.contains("ten")
            case .hundred: return allowed.contains("hundred")
            case .scale: return allowed.contains("scale")
            case .og:
                return (beforeOg == .hundred || beforeOg == .scale) ? allowed.contains("og-big")
                    : allowed.contains("og-unit")
            }
        }
        for (position, morpheme) in morphemes.enumerated() {
            let isLast = position == morphemes.count - 1
            switch morpheme {
            case .og:
                guard !isLast, last == .unit || last == .hundred || last == .scale else { return nil }
                beforeOg = last
                last = .og
            case .cardinal(let value, let kind), .ordinal(let value, let kind):
                if case .ordinal = morpheme, !isLast { return nil }
                switch kind {
                case .unit:
                    guard open(["none", "ten", "hundred", "scale", "og-big"]) else { return nil }
                    group = add(group, value)
                    last = .unit
                case .teen:
                    guard open(["none", "hundred", "scale", "og-big"]) else { return nil }
                    group = add(group, value)
                    last = .teen
                case .ten:
                    guard open(["none", "hundred", "scale", "og-big", "og-unit"]) else { return nil }
                    group = add(group, value)
                    last = .ten
                case .hundred:
                    guard open(["none", "unit"]) else { return nil }
                    group = multiply(group == 0 ? 1 : group, value)
                    last = .hundred
                case .scale:
                    guard open(["none", "unit", "teen", "ten", "hundred"]) else { return nil }
                    total = add(total, multiply(group == 0 ? 1 : group, value))
                    group = 0
                    last = .scale
                }
            }
        }
        let ordinal: Bool
        if case .ordinal = morphemes.last { ordinal = true } else { ordinal = false }
        return (add(total, group), ordinal)
    }

    private static func add(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int.max : sum
    }

    private static func multiply(_ a: Int, _ b: Int) -> Int {
        let (product, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? Int.max : product
    }
}
