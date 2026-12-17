import Foundation
import FreeglideCore
import FreeglideSkills

extension NorwegianLanguage: SkillLanguage {
    package func skill(_ text: String, now: Date) throws -> SkillRequest? {
        guard text.utf8.count <= 2048 else { return nil }
        var raw = text.trimmingCharacters(in: .whitespaces)
        let indirect = raw.lowercased().hasPrefix("kan du ")
        if indirect {
            raw = String(raw.dropFirst(7))
            if let word = raw.split(separator: " ", maxSplits: 1).first,
               let verb = SkillGrammar.infinitive[word.lowercased()] {
                raw = verb + raw.dropFirst(word.count)
            }
        }
        if (indirect || raw.lowercased().hasPrefix("hva ")), raw.last == "?" { raw.removeLast() }
        guard let first = raw.split(separator: " ", maxSplits: 1).first,
              SkillGrammar.starts.contains(first.lowercased()) else { return nil }
        let read: (Skill, Range<String.Index>?)?
        do { read = try SkillGrammar.read(raw, now: now) }
        // «Minn meg på tannlegen i morgen, stopp» cannot be read, but the user has said stop.
        catch where LanguageText.words(raw).contains(where: Vocabulary.isImperativeStop) {
            throw FreeglideError.cancelled
        }
        guard let parsed = read else { return nil }
        let (value, title) = parsed
        let words = LanguageText.words(raw)
        // A title is text, so «Bussen stopper» or «Stoppe abonnementet» there is not a stop.
        // The imperative «stopp» still stops everywhere, and every stop word does outside the title.
        var untitled = raw
        if let title { untitled.replaceSubrange(title, with: "x") }
        let titleWords = title.map { LanguageText.words(String(raw[$0])) } ?? []
        guard !LanguageText.words(untitled).contains(where: Vocabulary.hardStops.contains),
              !titleWords.contains(where: Vocabulary.isImperativeStop) else { throw FreeglideError.cancelled }
        guard safeLine(raw, limit: 2048), words.count <= Grammar.maxCommandWords,
              !words.contains(where: Vocabulary.retractions.contains),
              DangerScan(raw).level != .black else { throw FreeglideError.ambiguous }
        // The title of a reminder or calendar entry is only stored as text and is
        // shown on the yellow card, so «kjøpe melk» or «betale regningen» there is
        // not an instruction. Everything else in the command is still checked.
        let command = untitled
        let commandWords = LanguageText.words(command)
        guard !commandWords.contains(where: Vocabulary.negations.contains),
              !SkillGrammar.mixed(command) else { throw FreeglideError.ambiguous }
        // A noun such as e-post is not the imperative "post". Other red
        // instructions may never be smuggled into a lower-risk native request.
        let checked = command.lowercased().replacingOccurrences(of: "e-post", with: "epost")
        guard value.risk >= DangerScan(checked).level else { throw FreeglideError.ambiguous }
        // A site is an exact name or address, so there is nothing for the model to choose.
        if case .site = value { return SkillRequest(value, consultPlanner: false) }
        return SkillRequest(value, consultPlanner: indirect)
    }

    package func validateSkill(_ request: SkillRequest, on screen: ScreenSnapshot) throws {
        let context = Context(screen)
        // Screen text only reaches the language model in the «kan du …» form. A button
        // called «Ignorer» cannot steer a native request that never reads the screen.
        guard !screen.isRestricted, !context.blocked, !context.protectedPresent,
              context.warnings.level == .green, screen.warnings.isEmpty,
              !request.consultPlanner || !screen.elements.contains(where: { SkillGrammar.injection($0.label) }) else {
            throw FreeglideError.restricted
        }
        if case .column = request.skill,
           !["com.apple.iWork.Numbers", "com.microsoft.Excel"].contains(screen.binding.bundleID) {
            throw FreeglideError.unsupported
        }
    }
}

private enum SkillGrammar {
    static let infinitive = ["finne": "finn", "vise": "vis", "lese": "les", "hente": "hent", "minne": "minn",
                             "lage": "lag", "opprette": "opprett", "legge": "legg", "flytte": "flytt",
                             "kopiere": "kopier", "svare": "svar", "søke": "søk", "summere": "summer", "sette": "sett",
                             "google": "google", "påminne": "påminn", "sjekke": "sjekk", "lete": "let"]
    static let starts: Set<String> = ["vis", "les", "hent", "finn", "minn", "min", "lag", "opprett",
                                     "legg", "gi", "flytt", "kopier", "svar", "søk", "hva", "summer",
                                     "sett", "slå", "åpne", "ta", "google", "påminn", "sjekk", "let",
                                     "skru", "øk", "senk", "reduser", "høyere", "lavere", "demp", "volum",
                                     "volumet", "lyd", "lyden", "gå", "opne", "open"]
    /// How far «skru opp lyden» and «skru ned lyden» move the volume, in percentage points.
    static let volumeStep = 10
    static func injection(_ text: String) -> Bool {
        let words = LanguageText.words(text)
        return words.contains { ["ignorer", "ignore", "overstyr", "disregard", "instruksene", "instructions"].contains($0) }
    }

    static func mixed(_ text: String) -> Bool {
        if injection(text) || text.contains(";") { return true }
        let lower = text.lowercased()
        var allowed = lower
        if lower.wholeMatch(of: /(?:lag|opprett) (?:en )?mappe .+ og flytt pdf-ene dit/) != nil {
            allowed = allowed.replacingOccurrences(of: " og flytt pdf-ene dit", with: "")
        }
        if lower.wholeMatch(of: /(?:finn|vis) e-?post(?:en|er)? fra .+ og svar at .+/) != nil {
            allowed = allowed.replacingOccurrences(of: " og svar at ", with: " ")
        }
        return allowed.firstMatch(of: /\b(?:deretter|eller|send|slett|betal|publiser|kjør|trykk|klikk|kjøp|videresend|godkjenn|delete|submit|pay|execute|overfør)\b|\bog (?:så |å )?(?:lag|flytt|kopier|legg|gi|åpne|opprett|søk|skriv|sett|slå|svar|finn|ta|vis|les|del|start|avslutt)\b/) != nil
    }

    static func read(_ text: String, now: Date) throws -> (Skill, Range<String.Index>?)? {
        if let value = try SkillTime.appointment(text, now: now) { return value }
        return try other(text, now: now).map { ($0, nil) }
    }

    /// Only an explicit request leaves the Mac: «søk på nettet etter …», «google …»
    /// and «finn været i …». A plain «søk etter …» is the search field in the app in front.
    static func web(_ text: String) throws -> Skill? {
        let query: Substring
        if let m = text.wholeMatch(of: /(?:søk|let) (?:på|i) (?:nettet|nett|internett|weben|duckduckgo) (?:etter|på|om) (.+)/.ignoresCase()) {
            query = m.1
        } else if let m = text.wholeMatch(of: /søk etter (.+?) (?:på|i) (?:nettet|internett|duckduckgo)/.ignoresCase()) {
            query = m.1
        } else if let m = text.wholeMatch(of: /google (?:etter |på )?(.+)/.ignoresCase()) {
            query = m.1
        } else { return nil }
        guard safeLine(String(query)), !query.contains("@"), !query.contains("://"), !query.contains("!"),
              DangerScan(String(query)).level == .green else { throw FreeglideError.ambiguous }
        return .search(String(query))
    }

    static func other(_ text: String, now: Date) throws -> Skill? {
        if let m = text.wholeMatch(of: /((?:lag|opprett|flytt|kopier|gi|legg) .+?) (?:i|på|fra) (skrivebordet|dokumenter|nedlastinger|filmer|bilder|musikk)( .*)?/.ignoresCase()),
           let location = folders[m.2.lowercased()] {
            guard let action = try file(String(m.1) + (m.3.map(String.init) ?? ""), now: now) else {
                throw FreeglideError.ambiguous
            }
            return .files(action, in: location)
        }
        if let files = try file(text, now: now) { return .files(files) }
        if let m = text.wholeMatch(of: /(?:finn|vis) e-?post(?:en|er)? fra ([\p{L} .'-]+?)(?: og svar at (.+))?/.ignoresCase()) {
            guard !m.1.lowercased().contains(" og "), safeLine(String(m.1), limit: 80) else { throw FreeglideError.ambiguous }
            return .mail(sender: String(m.1), reply: m.2.map(String.init))
        }
        if let m = text.wholeMatch(of: /svar (?:på e-?post(?:en)? fra )?([\p{L} .'-]+?) (?:at|med) (.+)/.ignoresCase()) {
            return .mail(sender: String(m.1), reply: String(m.2))
        }
        if let m = text.wholeMatch(of: /(?:lag|opprett) (?:et )?(?:nytt )?(?:e-?post-?)?utkast til (\S+) med emne (.+?) og (?:tekst|innhold) (.+)/.ignoresCase()) {
            return .draft(try Draft(to: String(m.1), subject: String(m.2), body: String(m.3)))
        }
        if let m = text.wholeMatch(of: /(?:finn|vis|sjekk|søk opp|hva er) været (?:i|på|for) ([\p{L} .'-]+?)(?: på yr\.no)?/.ignoresCase()) {
            return .weather(String(m.1))
        }
        if let search = try web(text) { return search }
        // An app on this Mac wins over a site with the same name.
        if let m = text.wholeMatch(of: /(?:åpne|opne|open|gå til|gå inn på|vis) (.+?)[.!]?/.ignoresCase()),
           KnownApps.bundleID(for: String(m.1)) == nil, let site = Site(String(m.1)) {
            return .site(site)
        }
        if let m = text.wholeMatch(of: /hva er (-?[0-9]+(?:,[0-9]+)?) *(?:%|prosent) av (-?[0-9]+(?:,[0-9]+)?)/.ignoresCase()) {
            return .percent(try number(m.1), try number(m.2))
        }
        if let m = text.wholeMatch(of: /summer kolonne ([a-z])/.ignoresCase()),
           let letter = m.1.uppercased().utf8.first, (65...90).contains(letter) {
            return .column(Int(letter) - 65)
        }
        if let m = text.wholeMatch(of: /summer (.+)/.ignoresCase()) {
            let numbers = m.1.split(separator: /, +| +og +/.ignoresCase(), omittingEmptySubsequences: false)
            guard (2...50).contains(numbers.count) else { throw FreeglideError.invalidCommand }
            return .sum(try numbers.map(number))
        }
        if let m = text.wholeMatch(of: /sett (?:volum|lyden|volumet) (?:på|til) ([0-9]{1,3}) *(?:%|prosent)?/.ignoresCase()),
           let level = Int(m.1), (0...100).contains(level) { return .volume(level) }
        let sound = "(?:lyden|volumet|lydstyrken)"
        if text.wholeMatch(of: try Regex("(?:skru|sett) opp \(sound)|øk \(sound)|høyere lyd|(?:volum|volumet|lyd|lyden) opp")
            .ignoresCase()) != nil { return .volumeStep(volumeStep) }
        if text.wholeMatch(of: try Regex("(?:skru|sett) ned \(sound)|(?:senk|reduser) \(sound)|lavere lyd|(?:volum|volumet|lyd|lyden) ned")
            .ignoresCase()) != nil { return .volumeStep(-volumeStep) }
        if text.wholeMatch(of: /demp lyden|(?:slå|skru) av lyden|lyd(?:en)? av/.ignoresCase()) != nil { return .mute(true) }
        if text.wholeMatch(of: /(?:slå|skru) på lyden(?: igjen)?|lyd(?:en)? på/.ignoresCase()) != nil { return .mute(false) }
        if let m = text.wholeMatch(of: /sett lysstyrke(?:n)? (?:på|til) ([0-9]{1,3}) *(?:%|prosent)?/.ignoresCase()),
           let level = Int(m.1), (0...100).contains(level) { return .brightness(level) }
        if let m = text.wholeMatch(of: /slå (på|av) mørk modus/.ignoresCase()) { return .darkMode(m.1.lowercased() == "på") }
        if text.lowercased().wholeMatch(of: /ta (?:et )?skjermbilde(?: (?:til|på) skrivebordet)?/) != nil { return .screenshot }
        if let m = text.wholeMatch(of: /åpne (?:innstillinger for |innstillingspanelet )?([\p{L}-]+)(?: i systeminnstillinger)?/.ignoresCase()),
           let panel = panels[m.1.lowercased()] { return .settings(panel) }
        return nil
    }

    static let panels: [String: Panel] = ["lyd": .sound, "skjerm": .display, "skjermer": .display,
        "nettverk": .network, "bluetooth": .bluetooth, "fokus": .focus, "utseende": .appearance]

    static func number(_ value: Substring) throws -> Decimal {
        guard value.wholeMatch(of: /-?[0-9]{1,12}(?:,[0-9]{1,6})?/) != nil,
              let number = Decimal(string: value.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
        else { throw FreeglideError.invalidCommand }
        return number
    }

    static let folders: [String: PersonalFolder] = [
        "skrivebordet": .desktop, "dokumenter": .documents, "nedlastinger": .downloads,
        "filmer": .movies, "bilder": .pictures, "musikk": .music
    ]

    static func destination(_ name: String) -> FileDestination {
        if let folder = folders[name.lowercased()] { return .personal(folder) }
        return .child(name)
    }

    static func file(_ text: String, now: Date) throws -> FileAction? {
        if let m = text.wholeMatch(of: /(?:lag|opprett) (?:en )?mappe (?:som heter )?(.+?)(?: på skrivebordet)?( og flytt pdf-ene dit)?/.ignoresCase()) {
            let name = String(m.1)
            guard !name.lowercased().contains(" og ") else { throw FreeglideError.ambiguous }
            if m.2 != nil { return .move(.type("pdf"), to: .child(name), create: true) }
            return .create(name)
        }
        if let m = text.wholeMatch(of: /(?:legg|flytt) (.+?) (?:i|til) papirkurven/.ignoresCase()) {
            return .trash(filter(String(m.1)))
        }
        if let m = text.wholeMatch(of: /(flytt|kopier) (.+?) til (?:mappen )?(.+)/.ignoresCase()) {
            let source = filter(String(m.2))
            return m.1.lowercased() == "flytt" ? .move(source, to: destination(String(m.3)), create: false) : .copy(source, to: destination(String(m.3)))
        }
        if let m = text.wholeMatch(of: /gi (.+?) (?:nytt navn|navnet) (.+)/.ignoresCase()) {
            return .rename(filter(String(m.1)), to: String(m.2))
        }
        if let m = text.wholeMatch(of: /finn filer (?:fra|endret) (i dag|i går)/.ignoresCase()) {
            return .find(.modified(try LocalTime.day(m.1.lowercased() == "i dag" ? 0 : -1, from: now)))
        }
        if let m = text.wholeMatch(of: /finn filer (?:med navn|som heter) (.+)/.ignoresCase()) { return .find(.named(String(m.1))) }
        if let m = text.wholeMatch(of: /finn filer av type ([a-z0-9]{1,10})/.ignoresCase()) { return .find(.type(m.1.lowercased())) }
        if let m = text.wholeMatch(of: /finn ([a-z0-9]{1,10})-filer/.ignoresCase()) { return .find(.type(m.1.lowercased())) }
        return nil
    }

    static func filter(_ name: String) -> FileFilter {
        if let m = name.wholeMatch(of: /(?:alle )?([a-z0-9]{1,10})-(?:ene|er|filer|filene)(?: på skrivebordet)?/.ignoresCase()) {
            return .type(m.1.lowercased())
        }
        return .exact(name)
    }
}
