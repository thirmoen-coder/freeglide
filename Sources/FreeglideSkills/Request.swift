import Foundation
import FreeglideCore

/// The only web addresses are a fixed search, a listed site or a plain host name. There are no code, formulas, destinations outside the home, or send operations.
package enum Skill: Sendable, Equatable {
    case appointment(CalendarKind, title: String, at: Date)
    case agenda(DateInterval)
    case files(FileAction, in: PersonalFolder = .desktop)
    case mail(sender: String, reply: String?)
    case draft(Draft)
    case weather(String), search(String)
    case site(Site)
    case sum([Decimal]), percent(Decimal, Decimal), column(Int)
    case volume(Int), brightness(Int), darkMode(Bool), settings(Panel), screenshot
    /// Up or down by this many percentage points, as in «skru opp lyden».
    case volumeStep(Int)
    /// True mutes the sound, false turns it back on.
    case mute(Bool)

    /// Anything that sends the user's words off the Mac (a web search, the weather
    /// lookup on yr.no) is yellow, so the card always shows the text and the recipient.
    package var risk: RiskLevel {
        switch self {
        case .files(.trash, _): .red
        case .files(.find, _), .mail(_, nil): .green
        case .site(let site): site.isKnown ? .green : .yellow
        case .appointment, .files, .draft, .mail, .darkMode, .weather, .search: .yellow
        default: .green
        }
    }

    /// Only a spreadsheet column is read from the window in front. The rest works from anywhere.
    package var needsWindow: Bool { if case .column = self { true } else { false } }

    package var readOnly: Bool {
        switch self {
        case .files(.find, _), .agenda, .mail(_, nil), .sum, .percent, .column: true
        default: false
        }
    }

    package var tool: String {
        switch self {
        case .appointment(.event, _, _): "calendar"
        case .appointment: "reminder"
        case .agenda: "agenda"
        case .files: "files"
        case .mail, .draft: "mailDraftOrLookup"
        case .weather: "weather"
        case .search: "search"
        case .site: "website"
        case .sum, .percent: "calculate"
        case .column: "readColumn"
        case .volume, .volumeStep, .mute: "volume"
        case .brightness: "brightness"
        case .darkMode: "appearance"
        case .settings: "settings"
        case .screenshot: "screenshot"
        }
    }
}

package enum CalendarKind: Sendable { case event, reminder }
package enum Panel: String, Sendable { case display, sound, network, bluetooth, focus, appearance }

package struct Draft: Sendable, Equatable {
    package let to: String
    package let subject: String
    package let body: String

    package init(to: String, subject: String, body: String) throws {
        guard to.utf8.count <= 254, !to.contains(".."),
              to.wholeMatch(of: /[a-zA-Z0-9_+.-]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*\.[a-zA-Z]{2,}/) != nil,
              safeLine(subject), safeLine(body, limit: 1024) else { throw FreeglideError.invalidCommand }
        self.to = to
        self.subject = subject
        self.body = body
    }
}

package func safeLine(_ text: String, limit: Int = 256) -> Bool {
    !text.isEmpty && text.utf8.count <= limit &&
    text.trimmingCharacters(in: .whitespacesAndNewlines) == text &&
    text.unicodeScalars.allSatisfy {
        !$0.properties.isDefaultIgnorableCodePoint && !CharacterSet.controlCharacters.union(.newlines).contains($0)
    }
}

package enum FileFilter: Sendable, Equatable {
    case named(String), type(String), modified(DateInterval), exact(String)
}

package enum PersonalFolder: String, CaseIterable, Sendable {
    case desktop = "Desktop", documents = "Documents", downloads = "Downloads"
    case pictures = "Pictures", movies = "Movies", music = "Music"
}

package enum FileDestination: Sendable, Equatable {
    case child(String)
    case personal(PersonalFolder)
}

package enum FileAction: Sendable, Equatable {
    case create(String)
    case move(FileFilter, to: FileDestination, create: Bool)
    case copy(FileFilter, to: FileDestination)
    case rename(FileFilter, to: String)
    case trash(FileFilter)
    case find(FileFilter)
}

/// The Mac's own time zone. Europe/Oslo is only the default when the system zone
/// cannot be read, and the zone checks pin it so expectations do not depend on the machine.
package enum LocalTime {
    @TaskLocal package static var pinned: TimeZone?
    package static let fallback = "Europe/Oslo"

    package static var zone: TimeZone {
        if let pinned { return pinned }
        let system = TimeZone.autoupdatingCurrent
        if TimeZone(identifier: system.identifier) != nil { return system }
        return TimeZone(identifier: fallback) ?? system
    }

    /// City name for the card, such as «Oslo» or «New York».
    package static var place: String {
        let id = zone.identifier
        let city = id.split(separator: "/").last.map(String.init) ?? id
        return city.replacingOccurrences(of: "_", with: " ")
    }

    package static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "nb_NO")
        cal.firstWeekday = 2
        cal.timeZone = zone
        return cal
    }

    package static func day(_ offset: Int, from now: Date) throws -> DateInterval {
        let cal = calendar
        guard let start = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: now)),
              let range = cal.dateInterval(of: .day, for: start) else { throw FreeglideError.invalidCommand }
        return range
    }
}

package struct SkillRequest: Equatable, Sendable {
    package let skill: Skill
    package let consultPlanner: Bool
    package init(_ skill: Skill, consultPlanner: Bool) {
        self.skill = skill
        self.consultPlanner = consultPlanner
    }
}

/// These extensions are separate from AX and serializable recipe actions.
package protocol SkillLanguage: Sendable {
    func skill(_ text: String, now: Date) throws -> SkillRequest?
    func validateSkill(_ request: SkillRequest, on screen: ScreenSnapshot) throws
}

package protocol SkillPlanning: Sendable {
    func select(_ tool: String, for request: PlanRequest, stop: StopSignal) async throws -> UUID
}
