import Foundation
import FreeglideCore

extension Policy {
    static func recipe(named name: String, in recipes: [Recipe], command: Command) throws -> Recipe {
        let wanted = key(name)
        guard isRecipeCommand(command.text, name: name) else { throw FreeglideError.invalidCommand }
        let matches = recipes.filter { key($0.name) == wanted }
        guard let found = matches.first else { throw FreeglideError.noMatch }
        guard matches.count == 1, recipes.lazy.filter({ $0.id == found.id }).count == 1 else {
            throw FreeglideError.ambiguous
        }
        guard found.bundleID == command.binding.bundleID else { throw FreeglideError.staleTarget }
        return try validated(found)
    }

    /// The spoken text must be nothing but courtesy words, a recipe verb, an optional «som heter» and the
    /// name, using the same word lists as the language. «Ikke kjør oppskrift Morgen» or «… og slett alt»
    /// never match, whatever the language reported.
    static func isRecipeCommand(_ text: String, name: String) -> Bool {
        let spoken = words(text)
        let wanted = words(name)
        guard !wanted.isEmpty, spoken.count <= 64 else { return false }
        var starts: Set<Int> = [0]
        var frontier = [0]
        while let start = frontier.popLast() {
            for phrase in CommandWording.leadingFillers where matches(spoken, at: start, phrase) {
                if starts.insert(start + phrase.count).inserted { frontier.append(start + phrase.count) }
            }
        }
        for start in starts {
            for verb in recipeVerbs where matches(spoken, at: start, verb) {
                var names = [start + verb.count]
                for introducer in CommandWording.nameIntroducers where matches(spoken, at: names[0], introducer) {
                    names.append(names[0] + introducer.count)
                }
                for at in names where matches(spoken, at: at, wanted) && courtesy(spoken, from: at + wanted.count) {
                    return true
                }
            }
        }
        return false
    }

    private static let recipeVerbs = CommandWording.recipeCommands.map { $0.split(separator: " ").map(String.init) }

    /// Words folded like `key`, with quotes and sentence marks at their edges removed.
    private static func words(_ text: String) -> [String] {
        key(text).split(whereSeparator: \.isWhitespace).compactMap { word in
            let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ",.!?:;«»\"“”„‹›'’…"))
            return core.isEmpty ? nil : core
        }
    }

    private static func matches(_ words: [String], at index: Int, _ phrase: [String]) -> Bool {
        index + phrase.count <= words.count && Array(words[index..<(index + phrase.count)]) == phrase
    }

    /// True when everything from `index` is trailing courtesy words such as «takk».
    private static func courtesy(_ words: [String], from index: Int) -> Bool {
        if index == words.count { return true }
        return CommandWording.trailingFillers.contains { phrase in
            !phrase.isEmpty && matches(words, at: index, phrase) && courtesy(words, from: index + phrase.count)
        }
    }

    /// A recipe is a list of selectors and closed commands. There is no field
    /// in Recipe for explicit consent to persist arbitrary text or credentials.
    static func validated(_ recipe: Recipe) throws -> Recipe {
        guard (1...8).contains(recipe.steps.count), bundle(recipe.bundleID),
              metadata(recipe.name), recipe.name.count <= 80 else { throw FreeglideError.invalidPlan }
        for step in recipe.steps {
            _ = try kind(of: step)
            switch step.action {
            case .write, .openApp: throw FreeglideError.invalidPlan
            case .press(let q), .focus(let q):
                guard metadata(q.label) else { throw FreeglideError.invalidPlan }
            case .menu(let path):
                guard path.allSatisfy(metadata) else { throw FreeglideError.invalidPlan }
            case .shortcut, .scroll: break
            }
            switch step.expected {
            case .appeared(let q), .disappeared(let q):
                guard metadata(q.label) else { throw FreeglideError.invalidPlan }
            default: break
            }
        }
        return Recipe(id: recipe.id, name: normalized(recipe.name), bundleID: recipe.bundleID, steps: recipe.steps)
    }

    private static func metadata(_ text: String) -> Bool {
        let value = key(text)
        guard !value.isEmpty, text.utf8.count <= 256,
              value.firstMatch(of: /[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}|[0-9]{6,}|[a-f0-9]{24,}/) == nil,
              value.contains(where: \.isLetter),
              text.allSatisfy({ $0.isLetter || $0.isNumber || " -_.«»".contains($0) }) else { return false }
        let forbidden = ["passord", "password", "passcode", "engangskode", "pinkode", "api key",
                         "api-nøkkel", "apikey", "secret", "token", "bankid", "terminal", "osascript"]
        return !forbidden.contains(where: value.contains)
    }
}
