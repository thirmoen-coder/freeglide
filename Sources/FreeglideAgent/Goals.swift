import Foundation
import FreeglideCore

/// A proof of progress derived only from the original text. The planner cannot
/// supply these conditions. One named write can require a prior, verified focus.
struct Goals: Sendable {
    private let steps: [PlanStep]
    private var index = 0
    private var pendingField: ElementQuery?

    init(_ text: String, language: any CommandLanguage) {
        steps = Self.parse(text.trimmingCharacters(in: .whitespaces), language)
    }

    mutating func accept(_ step: PlanStep, screen: ScreenSnapshot, desktop: any AccessibilityService,
                         alias: UUID?, completed: [PlanStep]) throws {
        guard index < steps.count, !completed.contains(where: { Self.repeats(step, $0) }) else {
            throw FreeglideError.invalidPlan
        }
        let goal = steps[index]
        let selector: ElementQuery
        let proposed: ElementQuery
        var focusFirst = false
        switch (goal.action, step.action) {
        case (.press(let a), .press(let b)), (.focus(let a), .focus(let b)):
            (selector, proposed) = (a, b)
        case (.write(let text, .some(let a)), .write(let value, .some(let b))):
            guard text.utf8.elementsEqual(value.utf8), pendingField == nil || pendingField == b,
                  screen.focusedID == alias else { throw FreeglideError.invalidPlan }
            (selector, proposed) = (a, b)
        case (.write(_, .some(let a)), .focus(let b)):
            guard pendingField == nil, screen.focusedID != alias else { throw FreeglideError.invalidPlan }
            (selector, proposed) = (a, b)
            focusFirst = true
        default:
            guard goal == step else { throw FreeglideError.invalidPlan }
            index += 1
            return
        }
        guard step.expected == (focusFirst ? .focused : goal.expected),
              selector.ordinal == proposed.ordinal, Policy.key(selector.label) == Policy.key(proposed.label),
              selector.role == nil || selector.role == proposed.role else { throw FreeglideError.invalidPlan }
        // Re-run the user's selector without any extra role supplied by a model.
        guard case .unique(let item) = desktop.match(selector, in: screen) else { throw FreeglideError.ambiguous }
        guard item.id == alias else { throw FreeglideError.invalidPlan }
        if selector.ordinal == nil {
            let exact = screen.elements.filter {
                !$0.isProtected && (selector.role == nil || selector.role == $0.role) &&
                    Policy.key($0.label) == Policy.key(selector.label)
            }
            guard exact == [item] else { throw FreeglideError.ambiguous }
        }
        switch step.action {
        case .write, .focus:
            guard item.role == .textField || item.role == .textArea else { throw FreeglideError.invalidPlan }
        case .press:
            guard item.role == (selector.role ?? .button) else { throw FreeglideError.invalidPlan }
        default: throw FreeglideError.invalidPlan
        }
        pendingField = focusFirst ? proposed : nil
        if !focusFirst { index += 1 }
    }

    func finished(last: PlanStep?, screen: ScreenSnapshot, desktop: any AccessibilityService) -> Bool {
        guard let last, pendingField == nil, index == steps.count, index > 0 else { return false }
        switch last.action {
        case .focus(let q), .write(_, .some(let q)):
            guard case .unique(let item) = desktop.match(q, in: screen) else { return false }
            return item.id == screen.focusedID && !item.isProtected && item.isEnabled
        default: return true // Each step, including its effect, was verified by AX.
        }
    }

    private static func repeats(_ proposed: PlanStep, _ previous: PlanStep) -> Bool {
        switch (proposed.action, previous.action) {
        case (.press(let a), .press(let b)), (.focus(let a), .focus(let b)):
            return Policy.key(a.label) == Policy.key(b.label) && a.ordinal == b.ordinal
        case (.write(let a, .some(let field)), .write(let b, .some(let prior))):
            return a == b && Policy.key(field.label) == Policy.key(prior.label)
        default: return proposed.action == previous.action
        }
    }

    private static func parse(_ text: String, _ language: any CommandLanguage) -> [PlanStep] {
        guard text.utf8.count <= 2048, text.rangeOfCharacter(from: .controlCharacters) == nil else { return [] }
        if let note = text.wholeMatch(of: /(?:lag|opprett) +(?:(?:et|eit) +)?(?:nytt +)?notat +som +(?:heter|heiter) +(.+?) +med +(.+)/.ignoresCase()) {
            guard let title = literal(note.1), let body = literal(note.2) else { return [] }
            let field = ElementQuery(label: "Tittel", role: .textField)
            return [
                PlanStep(.press(.init(label: "Nytt notat", role: .button)), expecting: .appeared(field)),
                PlanStep(.write(text: title, field: field), expecting: .textInserted),
                PlanStep(.write(text: body, field: .init(label: "Innhold", role: .textArea)), expecting: .textInserted)
            ]
        }
        if let write = text.wholeMatch(of: /fokuser +(?:feltet +)?([\p{L}0-9 -]+?) +og +skriv +([«"][^«»"]+[»"])/.ignoresCase()),
           let payload = literal(write.2) {
            return [PlanStep(.write(text: payload, field: .init(label: String(write.1))), expecting: .textInserted)]
        }
        let clauses = text.split(separator: /[ ]+(?:og +deretter|og +så|deretter) +/.ignoresCase(),
                                 omittingEmptySubsequences: false)
        guard clauses.count <= 8, clauses.count == 1 || !text.contains(where: { "«»\"".contains($0) }) else {
            return []
        }
        var result: [PlanStep] = []
        for clause in clauses {
            switch language.parse(String(clause)) {
            case .reflex(let step), .look(let step): result.append(step)
            case .think:
                // Constrain even a parser returning only .think to a complete literal clause.
                if let match = clause.wholeMatch(of: /(?:trykk|klikk) +(?:på +)?(?:knappen +)?(\p{L}+)/.ignoresCase()) {
                    result.append(PlanStep(.press(.init(label: String(match.1))), expecting: .activationObserved))
                } else if let match = clause.wholeMatch(of: /fokuser +(?:feltet +)?(\p{L}+)/.ignoresCase()) {
                    result.append(PlanStep(.focus(.init(label: String(match.1))), expecting: .focused))
                } else { return [] }
            default: return []
            }
        }
        return result
    }

    private static func literal(_ value: Substring) -> String? {
        if (value.first == "«" && value.last == "»") || (value.first == "\"" && value.last == "\"") {
            let text = value.dropFirst().dropLast()
            guard !text.allSatisfy(\.isWhitespace), !text.contains(where: { "«»\"".contains($0) }) else { return nil }
            return String(text)
        }
        guard value.wholeMatch(of: /[\p{L}\p{M}0-9 ,\-]+/) != nil,
              value.firstMatch(of: /\b(?:ikke|ikkje|med|stopp|avbryt|trykk|slett|betal|send|kjør|kjøp|publiser)\b/.ignoresCase()) == nil
        else { return nil }
        return String(value)
    }
}
