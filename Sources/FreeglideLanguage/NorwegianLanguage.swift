import Foundation
import FreeglideCore
import FreeglideSkills

/// Norwegian commands in bokmål, nynorsk and common dialect forms, with a strict risk policy.
/// Pure and synchronous: no network, no model and no state between calls.
public struct NorwegianLanguage: CommandLanguage {
    public init() {}

    /// Route for one command. Anything unclear, empty or contradictory becomes `.ask`,
    /// and every stop, cancel or retraction word wins over the rest of the sentence.
    public func parse(_ text: String) -> Intent {
        Grammar.analyze(text).intent
    }

    /// Highest risk of the command, the proposed action and the window it would act in.
    public func risk(for proposal: PreparedAction, command: String) -> RiskLevel {
        Policy.level(proposal, command: command)
    }
}

extension NorwegianLanguage {
    /// «Åpne Kalkulator», «åpne YouTube» and «demp lyden» do not depend on the window in front.
    package func worksAnywhere(_ text: String) -> Bool {
        if let request = try? skill(text, now: Date()) { return !request.skill.needsWindow }
        if case .reflex(let step) = parse(text), case .openApp = step.action { return true }
        return false
    }

    public func choice(_ text: String) -> Int? {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[0] == "nummer", words[1].allSatisfy({ $0.isLetter || $0.isNumber }) else {
            return nil
        }
        return NorwegianNumbers.cardinal(String(words[1]))
    }

    public func needsLabels(_ text: String) -> Bool {
        text.lowercased().hasPrefix("velg ") || Self.literalTarget(text) != nil
    }

    public func parse(_ text: String, in screen: ScreenSnapshot) -> Intent {
        Self.analysis(text, in: screen).intent
    }

    /// Only a direct, complete label can disambiguate a spoken press. A hard
    /// stop never consults the screen. No screen text is interpreted as a verb.
    private static func literalTarget(_ text: String) -> String? {
        guard text.utf8.count <= 1024 else { return nil }
        var parts = text.split(whereSeparator: \.isWhitespace)
        guard let first = parts.first, ["trykk", "klikk", "velg"].contains(first.lowercased()) else { return nil }
        parts.removeFirst()
        if parts.first?.lowercased() == "på" { parts.removeFirst() }
        let label = parts.joined(separator: " ")
        guard !label.isEmpty, label.count <= Grammar.maxLabelCharacters else { return nil }
        guard !label.contains(where: { "«»\"“”".contains($0) }) else { return nil }
        let words = LanguageText.words(label)
        guard !words.contains(where: Vocabulary.hardStops.contains),
              label.contains(",") || words.contains("og") || words.contains(where: Vocabulary.negations.contains)
              || words.contains(where: Vocabulary.retractions.contains) else { return nil }
        return label
    }

    static func analysis(_ text: String, in screen: ScreenSnapshot) -> Analysis {
        let basic = Grammar.analyze(text)
        guard !screen.isRestricted else { return basic }
        let literal = literalTarget(text)
        let label: String
        if let literal {
            label = literal
        } else if text.lowercased().hasPrefix("velg "), case .look(let step) = basic.intent,
                  case .press(let q) = step.action, q.ordinal == nil, q.role == nil,
                  screen.elements.contains(where: { $0.role == .menuItem }) {
            label = q.label
        } else {
            return basic
        }
        let name = label.lowercased()
        let exact = screen.elements.filter {
            !$0.isProtected && $0.frame.width > 0 && $0.frame.height > 0 && $0.label.lowercased() == name
        }
        guard !exact.isEmpty else { return basic }
        if literal != nil {
            let words = LanguageText.words(label)
            if words.contains(where: Vocabulary.negations.contains) || words.contains(where: Vocabulary.retractions.contains) {
                guard ["ikke nå", "ikkje no", "nei", "nei takk", "vent", "ikke vis igjen"].contains(words.joined(separator: " "))
                else { return Analysis(intent: .ask(.ambiguous), text: text, data: []) }
            }
        }
        if exact.contains(where: { $0.role == .menuItem }) {
            guard exact.count == 1, let item = exact.first, item.menuPath.count >= 2 else {
                return Analysis(intent: .ask(.ambiguous), text: text, data: [])
            }
            let menu = PlanStep(.menu(path: item.menuPath), expecting: .activationObserved)
            return Analysis(intent: .look(menu), text: text, data: [])
        }
        guard literal != nil, exact.contains(where: { [.button, .link, .tab, .checkbox].contains($0.role) })
        else { return basic }
        let step = PlanStep(.press(.init(label: label)), expecting: .activationObserved)
        return Analysis(intent: .look(step), text: text, data: [])
    }
}
