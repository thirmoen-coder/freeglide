import Foundation
import FreeglideCore

/// Result of reading one command. `data` marks text that is content, not instructions.
struct Analysis: Sendable {
    let intent: Intent
    /// The command in canonical (NFC) form.
    let text: String
    /// Write payloads and quoted drafts inside a goal.
    let data: [Range<String.Index>]

    /// The command with its data removed, for judging what the user asked for.
    var intentText: String {
        guard !data.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for range in data.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= cursor {
            result += text[cursor..<range.lowerBound]
            result += " "
            cursor = range.upperBound
        }
        result += text[cursor...]
        return result
    }
}

enum Grammar {
    static let maxScalars = 4_000
    static let maxCommandWords = 60
    static let maxGoalWords = 40
    static let maxWriteCharacters = 2_000
    static let maxLabelCharacters = 200
    static let maxRecipeCharacters = 100
    static let maxMenuDepth = 6
    static let maxOrdinal = 100
    static let maxRepeat = 10

    static func analyze(_ raw: String) -> Analysis {
        let text = raw.precomposedStringWithCanonicalMapping
        var parser = Parser(text: text)
        let intent = parser.run(scalars: raw.unicodeScalars.count)
        return Analysis(intent: intent, text: text, data: parser.data)
    }
}

private typealias VerbMatch = (verb: Vocabulary.Verb, length: Int)

private struct Parser {
    let text: String
    var data: [Range<String.Index>] = []

    init(text: String) { self.text = text }

    mutating func run(scalars: Int) -> Intent {
        guard scalars <= Grammar.maxScalars else { return .ask(.limitExceeded) }
        guard let all = Tokenizer.tokenize(text) else { return .ask(.invalidCommand) }
        var tokens = Self.trim(all)
        guard tokens.contains(where: \.isContent) else { return .ask(.invalidCommand) }
        // «Stopp» always stops. Inflected forms such as «stopper» only stop outside dictated text.
        if tokens.contains(where: { $0.isWord && Vocabulary.isImperativeStop($0.norm) }) { return .stop }
        let inflectedStops = Self.inflectedStopCount(tokens)
        tokens = Self.trim(Self.stripLeading(tokens))
        guard tokens.contains(where: \.isContent) else { return .ask(.invalidCommand) }

        let verb = Vocabulary.verb(in: tokens)
        var write: Result<WriteGrammar.Parts, FreeglideError>?
        if let verb, verb.verb.kind == .write || verb.verb.kind == .search {
            write = WriteGrammar.split(tokens, text: text, after: verb.length, search: verb.verb.kind == .search)
        }
        var payload: Range<Int>?
        if case .success(let parts)? = write { payload = parts.payloadTokens }
        if inflectedStops > 0 {
            // «Skriv møtet stopper klokka ti» writes the sentence. Anywhere else, or when the text could not
            // be read as a write, the word stops as before.
            guard verb?.verb.kind == .write, let payload, Self.inflectedStopCount(tokens) == inflectedStops,
                  tokens.indices.allSatisfy({ !Self.isInflectedStop(tokens[$0]) || payload.contains($0) })
            else { return .stop }
        }
        if let stop = Self.withdrawal(tokens, payload: payload, verb: verb) { return stop }
        if let write, let verb {
            switch write {
            case .failure(let error): return .ask(error)
            case .success(let parts):
                data.append(parts.dataRange)
                return WriteGrammar.intent(parts, search: verb.verb.kind == .search)
            }
        }

        let core = Self.trim(Self.stripTrailing(tokens, keep: (verb?.length ?? 0) + 1))
        guard core.contains(where: \.isContent) else { return .ask(.invalidCommand) }
        if core.filter(\.isWord).count > Grammar.maxCommandWords { return .ask(.limitExceeded) }
        if Self.isNewTabOrWindow(core) { return .ask(.unknownCommand) }
        if let shortcut = Self.shortcut(core) {
            return .reflex(PlanStep(.shortcut(shortcut), expecting: Vocabulary.effect(of: shortcut)))
        }
        if Self.startsWithShortcutAndCount(core) { return .ask(.unknownCommand) }
        guard let found = Vocabulary.verb(in: core) else {
            if let scroll = ScrollGrammar.parse(core, from: 0, implicit: true) { return scroll }
            return Self.startsShortcut(core, at: 0) ? .ask(.ambiguous) : .ask(.invalidCommand)
        }
        if found.verb.kind == .recipe { return recipe(core, after: found.length) }
        if let compound = compound(core, verb: found) { return compound }
        switch found.verb.kind {
        case .scroll: return ScrollGrammar.parse(core, from: found.length, implicit: false) ?? .ask(.invalidCommand)
        case .open, .launch, .switchTo, .goTo: return open(core, verb: found)
        case .press, .select, .check, .uncheck: return press(core, verb: found)
        case .focus: return focus(core, verb: found)
        case .goal: return think(core, verb: found)
        case .danger, .unsupported: return Self.bareButton(core, verb: found) ?? .ask(.unknownCommand)
        case .close, .quit: return .ask(.unknownCommand)
        case .approval, .write, .search, .recipe: return .ask(.invalidCommand)
        }
    }

    private static func isInflectedStop(_ token: Token) -> Bool {
        token.isWord && Vocabulary.inflectedStops.contains(token.norm)
    }

    private static func inflectedStopCount(_ tokens: [Token]) -> Int {
        tokens.reduce(0) { $0 + (isInflectedStop($1) ? 1 : 0) }
    }

    /// «Ny fane» and «åpne nytt vindu» need a key the app does not send yet. Saying so is better than
    /// pressing a tab that happens to be called «Ny».
    static func isNewTabOrWindow(_ tokens: [Token]) -> Bool {
        guard tokens.allSatisfy({ $0.isWord || $0.isSeparator }) else { return false }
        var words = tokens.filter(\.isWord).map(\.norm)
        if let first = words.first, Vocabulary.newTabVerbs.contains(first) { words.removeFirst() }
        if let first = words.first, ["en", "ei", "et", "ein", "eit", "a"].contains(first) { words.removeFirst() }
        return Vocabulary.newTabPhrases.contains(words.joined(separator: " "))
    }

    /// «Betal», «Slett» or «Lagre» alone name the button the user sees. Its risk decides what happens.
    static func bareButton(_ tokens: [Token], verb: VerbMatch) -> Intent? {
        let pressable = verb.verb.kind == .danger || ["lagre", "arkiver", "save"].contains(tokens[0].norm)
        guard pressable else { return nil }
        var rest = tokens[verb.length...].filter(\.isContent)
        var role: ElementRole?
        if let last = rest.last, last.isWord, Vocabulary.roleNouns[last.norm] == .button {
            role = .button
            rest.removeLast()
        }
        guard rest.isEmpty else { return nil }
        let label = tokens[..<verb.length].map(\.surface).joined(separator: " ")
        return .look(PlanStep(.press(ElementQuery(label: label, role: role)), expecting: .activationObserved))
    }

    // MARK: Stop and withdrawal

    /// Negation, «nei», «vent» and soft stop words withdraw the command. Data in a write payload is exempt,
    /// except a negation right after the verb and explicit retraction phrases.
    static func withdrawal(_ tokens: [Token], payload: Range<Int>?, verb: VerbMatch?) -> Intent? {
        let exempt = softPressLabel(tokens, verb: verb)
        let isGoal = verb?.verb.kind == .goal
        for (index, token) in tokens.enumerated() where token.isWord {
            if let payload, payload.contains(index) { continue }
            if index == exempt { continue }
            if Vocabulary.negations.contains(token.norm) {
                // A goal may describe its object with a negation, as in «finn e-poster som ikke er lest».
                if isGoal, let verb, index > verb.length { continue }
                return .stop
            }
            if Vocabulary.retractions.contains(token.norm) || Vocabulary.softStops.contains(token.norm) {
                return .stop
            }
        }
        for phrase in Vocabulary.retractionPhrases {
            for start in tokens.indices where matches(tokens, at: start, phrase) { return .stop }
        }
        if let payload, let first = payload.first, tokens[first].isWord,
           Vocabulary.negations.contains(tokens[first].norm) {
            return .stop
        }
        return nil
    }

    /// Index of «Avbryt» or «Nei» when the whole command is «trykk Avbryt» or «trykk på Nei-knappen».
    private static func softPressLabel(_ tokens: [Token], verb: VerbMatch?) -> Int? {
        guard let verb, verb.verb.kind == .press || verb.verb.kind == .select else { return nil }
        var indices = tokens.indices.dropFirst(verb.length).filter { tokens[$0].isContent }
        if let first = indices.first, ["på", "on"].contains(tokens[first].norm) { indices.removeFirst() }
        while let last = indices.last, indices.count > 1,
              Vocabulary.roleNouns[tokens[last].norm] == .button
                || Vocabulary.trailingFillers.contains([tokens[last].norm]) {
            indices.removeLast()
        }
        guard indices.count == 1, let only = indices.first, tokens[only].isWord else { return nil }
        let norm = tokens[only].norm
        return Vocabulary.softStops.contains(norm) || norm == "nei" ? only : nil
    }

    // MARK: Fillers and separators

    static func trim(_ tokens: [Token]) -> [Token] {
        guard let first = tokens.firstIndex(where: { !$0.isSeparator }),
              let last = tokens.lastIndex(where: { !$0.isSeparator }) else { return [] }
        return Array(tokens[first...last])
    }

    static func stripLeading(_ tokens: [Token]) -> [Token] {
        var start = 0
        outer: while start < tokens.count {
            if tokens[start].isSeparator {
                start += 1
                continue
            }
            for phrase in Vocabulary.leadingFillers where !phrase.isEmpty && matches(tokens, at: start, phrase) {
                start += phrase.count
                continue outer
            }
            break
        }
        return Array(tokens[start...])
    }

    /// Drops «takk», «nå» and similar at the end, but never the first `keep` tokens,
    /// so «trykk OK» keeps its label.
    static func stripTrailing(_ tokens: [Token], keep: Int = 0) -> [Token] {
        var end = tokens.count
        outer: while end > 0 {
            if tokens[end - 1].isSeparator {
                end -= 1
                continue
            }
            for phrase in Vocabulary.trailingFillers
            where end - phrase.count >= keep && matches(tokens, at: end - phrase.count, phrase) {
                end -= phrase.count
                continue outer
            }
            break
        }
        return Array(tokens[..<end])
    }

    static func matches(_ tokens: [Token], at start: Int, _ phrase: [String]) -> Bool {
        guard start >= 0, start + phrase.count <= tokens.count else { return false }
        for (offset, word) in phrase.enumerated() {
            let token = tokens[start + offset]
            guard token.isWord, token.norm == word else { return false }
        }
        return true
    }

    // MARK: Shortcuts

    private static func shortcutKey(_ tokens: ArraySlice<Token>) -> String? {
        guard tokens.allSatisfy({ $0.isWord || $0.kind == .separator(.plus) || $0.kind == .separator(.comma) })
        else { return nil }
        let words = tokens.filter(\.isWord).map(\.norm)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static func shortcut(_ tokens: [Token]) -> Shortcut? {
        shortcutKey(tokens[...]).flatMap { Vocabulary.shortcuts[$0] }
    }

    static func startsShortcut(_ tokens: [Token], at index: Int) -> Bool {
        let upper = min(tokens.count, index + Vocabulary.longestShortcut)
        guard index < upper else { return false }
        for end in stride(from: upper, to: index, by: -1) {
            if let key = shortcutKey(tokens[index..<end]), Vocabulary.shortcuts[key] != nil { return true }
        }
        return false
    }

    /// «neste fane to ganger» or «trykk tab tre ganger»: repetition of a shortcut is not supported.
    static func startsWithShortcutAndCount(_ tokens: [Token]) -> Bool {
        for length in 1...max(1, min(Vocabulary.longestShortcut, tokens.count - 1)) {
            guard length < tokens.count, let key = shortcutKey(tokens[..<length]),
                  Vocabulary.shortcuts[key] != nil else { continue }
            if let number = NorwegianNumbers.read(tokens, at: length) {
                let next = length + number.length
                if next == tokens.count { return true }
                if next + 1 == tokens.count, Vocabulary.repetitionWords.contains(tokens[next].norm) { return true }
            }
            if length + 1 == tokens.count, ScrollGrammar.times(tokens[length].norm) != nil { return true }
        }
        return false
    }

    // MARK: Compound commands

    /// Two commands in one utterance. A goal can still go to planning if the wording is safe.
    mutating func compound(_ tokens: [Token], verb: VerbMatch) -> Intent? {
        var kinds: [VerbKind] = [verb.verb.kind]
        var isCompound = false
        var index = verb.length
        while index < tokens.count {
            let token = tokens[index]
            if token.isSentenceBreak, index + 1 < tokens.count, tokens[index + 1].isContent {
                isCompound = true
                if let next = Vocabulary.verb(in: tokens, at: index + 1) { kinds.append(next.verb.kind) }
            } else if token.kind == .separator(.comma) || token.kind == .separator(.colon), index + 1 < tokens.count,
                      let next = Vocabulary.verb(in: tokens, at: index + 1), next.verb.kind != .approval {
                // «trykk Søk, slett» is two commands.
                isCompound = true
                kinds.append(next.verb.kind)
            } else if token.isWord, Vocabulary.conjunctions.contains(token.norm) {
                var next = index + 1
                if next < tokens.count, tokens[next].isWord, tokens[next].norm == "så" { next += 1 }
                if next < tokens.count, let found = Vocabulary.verb(in: tokens, at: next) {
                    isCompound = true
                    kinds.append(found.verb.kind)
                } else if next < tokens.count, Self.startsShortcut(tokens, at: next) {
                    isCompound = true
                }
            }
            index += 1
        }
        guard isCompound else { return nil }
        return kinds.contains(.goal) ? think(tokens, verb: verb) : .ask(.ambiguous)
    }

    // MARK: Planning

    /// Only a clearly bounded goal with safe wording goes to the model.
    mutating func think(_ tokens: [Token], verb: VerbMatch) -> Intent {
        let words = tokens.filter(\.isWord)
        guard words.count > verb.length else { return .ask(.invalidCommand) }
        guard words.count <= Grammar.maxGoalWords else { return .ask(.limitExceeded) }
        let wording = words.map(\.surface).joined(separator: " ")
        guard DangerScan(wording).level < .red else { return .ask(.ambiguous) }
        for token in tokens where token.isQuote { data.append(token.range) }
        return .think
    }

    // MARK: Recipes

    mutating func recipe(_ tokens: [Token], after start: Int) -> Intent {
        var index = start
        while index < tokens.count, tokens[index].isSeparator { index += 1 }
        for phrase in Vocabulary.nameIntroducers where Self.matches(tokens, at: index, phrase) {
            index += phrase.count
            break
        }
        let rest = Self.trim(Array(tokens[index...]))
        guard !rest.isEmpty else { return .ask(.invalidCommand) }
        let name: String
        if rest.count == 1, let only = rest.first, only.isQuote {
            name = only.surface.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        } else {
            guard rest.allSatisfy({ $0.isWord || $0.kind == .separator(.comma) }) else { return .ask(.ambiguous) }
            for (offset, token) in rest.enumerated()
            where Vocabulary.conjunctions.contains(token.norm) || token.kind == .separator(.comma) {
                if offset + 1 < rest.count, Vocabulary.verb(in: rest, at: offset + 1) != nil { return .ask(.ambiguous) }
            }
            guard let first = rest.first, let last = rest.last else { return .ask(.invalidCommand) }
            name = text[first.range.lowerBound..<last.range.upperBound]
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard !name.isEmpty else { return .ask(.invalidCommand) }
        guard name.count <= Grammar.maxRecipeCharacters else { return .ask(.limitExceeded) }
        return .recipe(name: name)
    }

    // MARK: Opening

    mutating func open(_ tokens: [Token], verb: VerbMatch) -> Intent {
        var rest = Array(tokens[verb.length...]).filter { !$0.isSeparator || $0.kind == .separator(.path) }
        while let first = rest.first, first.isWord, Vocabulary.appWords.contains(first.norm) { rest.removeFirst() }
        var explicitApp = false
        while rest.count > 1, let last = rest.last, last.isWord, Vocabulary.appWords.contains(last.norm) {
            rest.removeLast()
            explicitApp = true
        }
        guard !rest.isEmpty else { return .ask(.invalidCommand) }
        let name: String
        if rest.count == 1, let only = rest.first, only.isQuote {
            name = only.surface
        } else if rest.allSatisfy(\.isWord) {
            name = rest.map(\.surface).joined(separator: " ")
        } else {
            name = ""
        }
        if !name.isEmpty, let id = KnownApps.bundleID(for: name) {
            let key = Vocabulary.key(name)
            if verb.verb.kind == .open, !explicitApp, KnownApps.folderNames.contains(key) { return .ask(.ambiguous) }
            return .reflex(PlanStep(.openApp(bundleID: id), expecting: .frontmost(bundleID: id)))
        }
        if rest.contains(where: \.isURL) || Self.endsWithAppContext(rest) { return think(tokens, verb: verb) }
        if verb.verb.kind == .launch || verb.verb.kind == .switchTo { return .ask(.noMatch) }
        let target = TargetGrammar.stripContainers(rest)
        if TargetGrammar.hasMenuMarker(target), let menu = TargetGrammar.menu(target) { return menu }
        switch TargetGrammar.parse(target) {
        case .failure(let error): return .ask(error)
        case .success(let found):
            let query = ElementQuery(label: found.label, role: found.role, ordinal: found.ordinal)
            if verb.verb.kind == .goTo, found.role == .textField || found.role == .textArea {
                return .look(PlanStep(.focus(query), expecting: .focused))
            }
            return .look(PlanStep(.press(query), expecting: TargetGrammar.pressEffect(found.role)))
        }
    }

    /// «… i Slack»: the command names another app than the one in front.
    static func endsWithAppContext(_ tokens: [Token]) -> Bool {
        guard tokens.count >= 3 else { return false }
        for length in 1...min(3, tokens.count - 2) {
            let marker = tokens.count - length - 1
            guard tokens[marker].isWord, ["i", "in", "på"].contains(tokens[marker].norm) else { continue }
            let nameTokens = tokens[(marker + 1)...]
            guard nameTokens.allSatisfy(\.isWord) else { continue }
            if KnownApps.bundleID(for: nameTokens.map(\.surface).joined(separator: " ")) != nil { return true }
        }
        return false
    }

    // MARK: Pressing and focusing

    mutating func press(_ tokens: [Token], verb: VerbMatch) -> Intent {
        let rest = TargetGrammar.stripContainers(
            Array(tokens[verb.length...]).filter { !$0.isSeparator || $0.kind == .separator(.path) })
        guard !rest.isEmpty else { return .ask(.invalidCommand) }
        if TargetGrammar.hasMenuMarker(rest), let menu = TargetGrammar.menu(rest) { return menu }
        switch TargetGrammar.parse(rest) {
        case .failure(let error): return .ask(error)
        case .success(let found):
            let role: ElementRole?
            let effect: ExpectedEffect
            switch verb.verb.kind {
            case .check:
                role = found.role ?? .checkbox
                effect = .selected(true)
            case .uncheck:
                role = found.role ?? .checkbox
                effect = .selected(false)
            default:
                role = found.role
                effect = TargetGrammar.pressEffect(found.role)
            }
            let query = ElementQuery(label: found.label, role: role, ordinal: found.ordinal)
            return .look(PlanStep(.press(query), expecting: effect))
        }
    }

    mutating func focus(_ tokens: [Token], verb: VerbMatch) -> Intent {
        let rest = TargetGrammar.stripContainers(Array(tokens[verb.length...]).filter { !$0.isSeparator })
        guard !rest.isEmpty else { return .ask(.invalidCommand) }
        switch TargetGrammar.parse(rest) {
        case .failure(let error): return .ask(error)
        case .success(let found):
            let query = ElementQuery(label: found.label, role: found.role, ordinal: found.ordinal)
            return .look(PlanStep(.focus(query), expecting: .focused))
        }
    }
}

// MARK: - Scrolling

enum ScrollGrammar {
    /// Explicit («rull ned to ganger») or implicit («lenger ned»). Implicit returns nil when unsure.
    static func parse(_ tokens: [Token], from start: Int, implicit: Bool) -> Intent? {
        func fail(_ error: FreeglideError) -> Intent? { implicit ? nil : .ask(error) }
        var index = start
        if implicit, index < tokens.count, tokens[index].norm == "gå" { index += 1 }
        var direction: Direction?
        var count: Int?
        var amount: Int?
        var impliesDown = false
        var content = 0
        func set(_ value: Direction) -> Bool {
            if let direction, direction != value { return false }
            direction = value
            return true
        }
        while index < tokens.count {
            let token = tokens[index]
            if token.isSeparator {
                index += 1
                continue
            }
            guard token.isWord else { return fail(.invalidCommand) }
            content += 1
            let norm = token.norm
            if let value = Vocabulary.directions[norm] {
                guard set(value) else { return fail(.ambiguous) }
                index += 1
                continue
            }
            if let end = Vocabulary.scrollEnds[norm] {
                guard set(end.0) else { return fail(.ambiguous) }
                amount = max(amount ?? 0, end.1)
                index += 1
                continue
            }
            if let value = Vocabulary.amounts[norm] {
                amount = max(amount ?? 0, value.count)
                impliesDown = impliesDown || value.impliesDown
                index += 1
                continue
            }
            if let value = times(norm) {
                guard count == nil else { return fail(.ambiguous) }
                count = value
                index += 1
                continue
            }
            if let number = NorwegianNumbers.read(tokens, at: index) {
                let next = index + number.length
                let repeated = next < tokens.count && tokens[next].isWord
                    && Vocabulary.repetitionWords.contains(tokens[next].norm)
                if number.length == 1, Vocabulary.articles.contains(norm), !repeated {
                    index += 1
                    continue
                }
                if number.isOrdinal, !token.digitDot { return fail(.invalidCommand) }
                guard count == nil else { return fail(.ambiguous) }
                count = number.value
                index = next + (repeated ? 1 : 0)
                continue
            }
            if Vocabulary.repetitionWords.contains(norm) || Vocabulary.scrollFillers.contains(norm) {
                index += 1
                continue
            }
            return fail(.invalidCommand)
        }
        if implicit, direction == nil || content < 1 { return nil }
        guard let resolved = direction ?? (impliesDown ? .down : nil) else { return fail(.invalidCommand) }
        let steps = count ?? amount ?? 1
        guard steps >= 1 else { return fail(.invalidCommand) }
        guard steps <= Grammar.maxRepeat else { return fail(.limitExceeded) }
        return .reflex(PlanStep(.scroll(resolved, count: steps), expecting: .scrolled))
    }

    /// «x2», «2x» or «×2».
    static func times(_ norm: String) -> Int? {
        for mark in ["x", "×"] {
            if norm.hasPrefix(mark), let value = Int(norm.dropFirst(mark.count)) { return value }
            if norm.hasSuffix(mark), let value = Int(norm.dropLast(mark.count)) { return value }
        }
        return nil
    }
}

// MARK: - Targets and menus

enum TargetGrammar {
    struct Target: Sendable, Equatable {
        let label: String
        let role: ElementRole?
        let ordinal: Int?
    }

    static func pressEffect(_ role: ElementRole?) -> ExpectedEffect {
        switch role {
        case .tab: return .selected(true)
        case .textField, .textArea: return .focused
        default: return .activationObserved
        }
    }

    static func stripContainers(_ input: [Token]) -> [Token] {
        var tokens = input
        var changed = true
        while changed {
            changed = false
            for phrase in Vocabulary.containerContexts
            where tokens.count > phrase.count && Parser.matches(tokens, at: tokens.count - phrase.count, phrase) {
                tokens.removeLast(phrase.count)
                changed = true
            }
        }
        return tokens
    }

    static func parse(_ input: [Token]) -> Result<Target, FreeglideError> {
        var tokens = input.filter { !$0.isSeparator }
        var hadDeterminer = false
        while let first = tokens.first, first.isWord {
            if Vocabulary.prepositions.contains(first.norm) || first.norm == "inn" {
                tokens.removeFirst()
            } else if Vocabulary.determiners.contains(first.norm) {
                hadDeterminer = true
                tokens.removeFirst()
            } else if Vocabulary.articles.contains(first.norm), tokens.count > 1 {
                tokens.removeFirst()
            } else {
                break
            }
        }
        guard !tokens.isEmpty else { return .failure(.invalidCommand) }
        var role: ElementRole?
        var ordinal: Int?
        var quote: String?
        var parts: [String] = []
        var index = 0
        func setRole(_ value: ElementRole) -> Bool {
            if let role, role != value { return false }
            role = value
            return true
        }
        func nextIsRole(_ position: Int) -> Bool {
            position + 1 < tokens.count && tokens[position + 1].isWord
                && (Vocabulary.roleNouns[tokens[position + 1].norm] != nil || compoundRole(tokens[position + 1]) != nil)
        }
        while index < tokens.count {
            let token = tokens[index]
            if token.isQuote {
                guard quote == nil else { return .failure(.ambiguous) }
                quote = token.surface
                index += 1
                continue
            }
            let norm = token.norm
            if Vocabulary.ordinalMarkers.contains(norm), let number = NorwegianNumbers.read(tokens, at: index + 1) {
                guard ordinal == nil else { return .failure(.ambiguous) }
                ordinal = number.value
                index += 1 + number.length
                continue
            }
            if let number = NorwegianNumbers.read(tokens, at: index), number.isOrdinal,
               index + number.length < tokens.count || hadDeterminer || norm.hasPrefix("#") {
                guard ordinal == nil else { return .failure(.ambiguous) }
                ordinal = number.value
                index += number.length
                continue
            }
            if let value = Vocabulary.roleNouns[norm] {
                guard setRole(value) else { return .failure(.ambiguous) }
                index += 1
                continue
            }
            if let found = compoundRole(token) {
                guard setRole(found.role) else { return .failure(.ambiguous) }
                parts.append(found.stem)
                index += 1
                continue
            }
            let qualified = hadDeterminer || role != nil || nextIsRole(index)
            if qualified, Vocabulary.colors.contains(norm) || Vocabulary.spatial.contains(norm)
                || Vocabulary.lastWords.contains(norm) || norm == "nest" {
                return .failure(.unknownCommand)
            }
            parts.append(token.surface)
            index += 1
        }
        if quote != nil, !parts.isEmpty { return .failure(.ambiguous) }
        let label = (quote ?? parts.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
        if let ordinal {
            guard ordinal >= 1 else { return .failure(.invalidCommand) }
            guard ordinal <= Grammar.maxOrdinal else { return .failure(.limitExceeded) }
        }
        if label.isEmpty {
            // «nummer 3» without a role could mean a label or a position.
            guard ordinal == nil || role != nil else { return .failure(.ambiguous) }
            guard role != nil, ordinal != nil else { return .failure(.invalidCommand) }
        } else if label.count > Grammar.maxLabelCharacters {
            return .failure(.limitExceeded)
        }
        return .success(Target(label: label, role: role, ordinal: ordinal))
    }

    /// «Lagre-knappen» → («Lagre», button). «søkefeltet» → («Søk», textField).
    static func compoundRole(_ token: Token) -> (stem: String, role: ElementRole)? {
        guard token.isWord else { return nil }
        let surface = token.surface
        if let dash = surface.lastIndex(of: "-"), dash != surface.startIndex {
            let suffix = LanguageText.fold(String(surface[surface.index(after: dash)...]))
            if let role = Vocabulary.roleNouns[suffix] { return (stem(String(surface[..<dash])), role) }
        }
        for (suffix, role) in Vocabulary.roleSuffixes where surface.count > suffix.count + 1 {
            let tail = String(surface.suffix(suffix.count))
            guard LanguageText.fold(tail) == suffix else { continue }
            return (stem(String(surface.dropLast(suffix.count))), role)
        }
        return nil
    }

    private static func stem(_ surface: String) -> String {
        let trimmed = surface.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return Vocabulary.stems[LanguageText.fold(trimmed)] ?? trimmed
    }

    // MARK: Menus

    private static let containerMenus: Set<String> = ["nedtrekks", "hurtig", "kontekst", "høyreklikk", "høgreklikk"]

    private static func menuSuffixStem(_ token: Token) -> String? {
        guard token.isWord else { return nil }
        let surface = token.surface
        if let dash = surface.lastIndex(of: "-"), dash != surface.startIndex,
           Vocabulary.menuWords.contains(LanguageText.fold(String(surface[surface.index(after: dash)...]))) {
            return String(surface[..<dash])
        }
        for suffix in ["menyen", "menyar"] where surface.count > suffix.count + 1 {
            guard LanguageText.fold(String(surface.suffix(suffix.count))) == suffix else { continue }
            let stem = String(surface.dropLast(suffix.count))
            return containerMenus.contains(LanguageText.fold(stem)) ? nil : stem
        }
        return nil
    }

    static func hasMenuMarker(_ tokens: [Token]) -> Bool {
        tokens.contains { token in
            token.kind == .separator(.path) || (token.isWord && Vocabulary.menuWords.contains(token.norm))
                || menuSuffixStem(token) != nil
        }
    }

    /// «Arkiv-menyen», «menyen Arkiv», «Arkiver i Arkiv-menyen», «Arkiv > Arkiver som».
    /// Nil when no menu can be named, so «trykk Meny» presses a button called «Meny».
    static func menu(_ tokens: [Token]) -> Intent? {
        let path: [String]
        if tokens.contains(where: { $0.kind == .separator(.path) }) {
            var segments: [[Token]] = [[]]
            for token in tokens {
                if token.kind == .separator(.path) { segments.append([]) } else { segments[segments.count - 1].append(token) }
            }
            var names: [String] = []
            for segment in segments {
                guard let name = menuName(segment[...]) ?? label(segment[...]) else { return .ask(.invalidCommand) }
                names.append(name)
            }
            path = names
        } else if let split = tokens.indices.dropFirst().last(where: { index in
            tokens[index].isWord && ["i", "fra", "under", "på", "in", "from"].contains(tokens[index].norm)
                && menuName(tokens[(index + 1)...]) != nil
        }), let menu = menuName(tokens[(split + 1)...]), let item = label(tokens[..<split]) {
            path = [menu, item]
        } else if let menu = menuName(tokens[...]) {
            path = [menu]
        } else {
            return nil
        }
        guard !path.isEmpty, path.allSatisfy({ !$0.isEmpty }) else { return .ask(.invalidCommand) }
        guard path.count <= Grammar.maxMenuDepth,
              path.allSatisfy({ $0.count <= Grammar.maxLabelCharacters }) else { return .ask(.limitExceeded) }
        return .look(PlanStep(.menu(path: path), expecting: .activationObserved))
    }

    private static func menuName(_ tokens: ArraySlice<Token>) -> String? {
        let words = Array(tokens.filter { !$0.isSeparator })
        guard !words.isEmpty else { return nil }
        if words.count == 1, let stem = menuSuffixStem(words[0]) { return stem }
        if let first = words.first, first.isWord, Vocabulary.menuWords.contains(first.norm), words.count > 1 {
            return label(words.dropFirst())
        }
        if let last = words.last, last.isWord, Vocabulary.menuWords.contains(last.norm), words.count > 1 {
            return label(words.dropLast())
        }
        return nil
    }

    private static func label(_ tokens: ArraySlice<Token>) -> String? {
        var words = Array(tokens.filter { !$0.isSeparator })
        while let first = words.first, first.isWord,
              Vocabulary.determiners.contains(first.norm) || Vocabulary.prepositions.contains(first.norm) {
            words.removeFirst()
        }
        if words.count == 1, let only = words.first, only.isQuote { return only.surface.isEmpty ? nil : only.surface }
        guard !words.isEmpty, words.allSatisfy(\.isWord) else { return nil }
        return words.map(\.surface).joined(separator: " ")
    }
}

// MARK: - Writing

enum WriteGrammar {
    struct Parts: Sendable {
        let text: String
        let field: ElementQuery?
        /// Unquoted payload tokens, if any.
        let payloadTokens: Range<Int>?
        let dataRange: Range<String.Index>
    }

    private struct Field {
        let query: ElementQuery?
        let length: Int
    }

    private static let printObjects: Set<String> = ["dokumentet", "siden", "sida", "denne", "dette", "filen", "fila",
                                                    "arket", "bildet"]
    private static let genericFields: [String: ElementRole] = [
        "felt": .textField, "feltet": .textField, "tekstfelt": .textField, "tekstfeltet": .textField,
        "field": .textField, "tekstboks": .textField, "tekstboksen": .textField, "tekstområde": .textArea,
        "tekstområdet": .textArea
    ]

    static func split(_ tokens: [Token], text: String, after start: Int, search: Bool) -> Result<Parts, FreeglideError> {
        var index = start
        func skipSeparators() { while index < tokens.count, tokens[index].isSeparator { index += 1 } }
        skipSeparators()
        if !search, index < tokens.count, tokens[index].isWord, tokens[index].norm == "ut",
           tokens[(index + 1)...].allSatisfy({ !$0.isContent || printObjects.contains($0.norm) }) {
            return .failure(.unknownCommand)
        }
        var field: Field?
        if let found = fieldPhrase(tokens, at: index, toEnd: false) {
            field = found
            index += found.length
            skipSeparators()
        }
        guard index < tokens.count else { return .failure(.invalidCommand) }
        if tokens[index].isQuote {
            let quote = tokens[index]
            index += 1
            skipSeparators()
            if field == nil, let found = fieldPhrase(tokens, at: index, toEnd: true) {
                field = found
                index += found.length
            }
            let rest = Parser.stripTrailing(Array(tokens[index...]))
            guard !rest.contains(where: \.isContent) else { return .failure(.ambiguous) }
            guard !quote.surface.isEmpty else { return .failure(.invalidCommand) }
            guard quote.surface.count <= Grammar.maxWriteCharacters else { return .failure(.limitExceeded) }
            if let error = protectedFieldError(field) { return .failure(error) }
            return .success(Parts(text: quote.surface, field: field?.query, payloadTokens: nil, dataRange: quote.range))
        }
        var end = tokens.count
        while end > index, tokens[end - 1].isSeparator { end -= 1 }
        if field == nil {
            for marker in stride(from: end - 2, to: index, by: -1) {
                if let found = fieldPhrase(tokens, at: marker, toEnd: true, end: end) {
                    field = found
                    end = marker
                    break
                }
            }
        }
        while end > index, tokens[end - 1].isSeparator { end -= 1 }
        guard index < end else { return .failure(.invalidCommand) }
        guard !tokens[index..<end].contains(where: \.isQuote) else { return .failure(.ambiguous) }
        for position in index..<end {
            let token = tokens[position]
            let breaks = token.isSentenceBreak || token.kind == .separator(.comma)
                || (token.isWord && Vocabulary.conjunctions.contains(token.norm))
            if breaks, position + 1 < end, startsCommand(tokens, at: position + 1) { return .failure(.ambiguous) }
        }
        let lower = tokens[index].range.lowerBound
        let upper = tokens[end - 1].outerEnd
        var payload = String(text[lower..<upper])
        while let last = payload.last, last.isWhitespace || ",;:".contains(last) { payload.removeLast() }
        if payload.hasSuffix("."), !payload.hasSuffix("..") { payload.removeLast() }
        guard !payload.isEmpty else { return .failure(.invalidCommand) }
        guard payload.count <= Grammar.maxWriteCharacters else { return .failure(.limitExceeded) }
        if let error = protectedFieldError(field) { return .failure(error) }
        return .success(Parts(text: payload, field: field?.query, payloadTokens: index..<end, dataRange: lower..<upper))
    }

    static func intent(_ parts: Parts, search: Bool) -> Intent {
        var field = parts.field
        if search, field == nil { field = ElementQuery(label: "Søk", role: .textField) }
        let step = PlanStep(.write(text: parts.text, field: field), expecting: .textInserted)
        return field == nil ? .reflex(step) : .look(step)
    }

    private static func protectedFieldError(_ field: Field?) -> FreeglideError? {
        guard let label = field?.query?.label else { return nil }
        return DangerScan(label).level == .black ? .protectedField : nil
    }

    /// A second command after «og» or a full stop, as in «skriv hei og trykk send».
    private static func startsCommand(_ tokens: [Token], at index: Int) -> Bool {
        guard index < tokens.count, tokens[index].isWord else { return false }
        if let found = Vocabulary.verb(in: tokens, at: index) {
            if found.verb.kind == .approval { return false }
            // «kapittel 1 og del 2» names a part, not a share command.
            if found.verb.canonical == "del", found.length == 1, index + 1 < tokens.count, tokens[index + 1].isWord,
               !DangerLexicon.isShare([tokens[index].norm, tokens[index + 1].norm], at: 0) {
                return false
            }
            return true
        }
        return Parser.startsShortcut(tokens, at: index)
    }

    /// «i søkefeltet», «inn i feltet Navn», «i Navn-feltet». A generic «i feltet» means the focused field.
    private static func fieldPhrase(_ tokens: [Token], at start: Int, toEnd: Bool, end: Int? = nil) -> Field? {
        let limit = end ?? tokens.count
        var index = start
        guard index < limit, tokens[index].isWord else { return nil }
        if tokens[index].norm == "inn", index + 1 < limit, tokens[index + 1].norm == "i" {
            index += 2
        } else if ["i", "in", "into"].contains(tokens[index].norm) {
            index += 1
        } else {
            return nil
        }
        if index < limit, tokens[index].isWord, Vocabulary.determiners.contains(tokens[index].norm) { index += 1 }
        guard index < limit else { return nil }
        let token = tokens[index]
        if token.isWord, let role = genericFields[token.norm] {
            let nameStart = index + 1
            if nameStart < limit, tokens[nameStart].isContent {
                // «i feltet Navn»: one name token, or everything up to the end for a trailing phrase.
                let nameEnd = toEnd ? limit : nameStart + 1
                guard nameEnd - nameStart <= 3, tokens[nameStart..<nameEnd].allSatisfy(\.isContent) else { return nil }
                let name = tokens[nameStart..<nameEnd].map(\.surface).joined(separator: " ")
                guard !name.isEmpty else { return nil }
                return Field(query: ElementQuery(label: name, role: role), length: nameEnd - start)
            }
            return Field(query: nil, length: nameStart - start)
        }
        if let found = TargetGrammar.compoundRole(token), found.role == .textField || found.role == .textArea {
            guard !toEnd || index + 1 == limit else { return nil }
            return Field(query: ElementQuery(label: found.stem, role: found.role), length: index + 1 - start)
        }
        return nil
    }
}
