import Foundation
import FreeglideCore

/// Norwegian copy and formatting for all native previews and readbacks.
package enum SkillText {
    static let noEvents = "Ingen avtaler denne dagen."
    package static let draftDone = "Utkastet er åpnet i Mail. Ingenting er sendt."
    package static let draftUnread = "Utkastet er åpnet i Mail, men jeg fikk ikke lest det tilbake. Se over mottaker og tekst før du sender. Ingenting er sendt."
    static let screenshot = "Skjermbilde"
    static let untitled = "(uten tittel)"
    static func reply(_ subject: String) -> String { subject.lowercased().hasPrefix("re:") ? subject : "Re: " + subject }
    static func appearance(_ enabled: Bool) -> String { enabled ? "Mørk modus er på" : "Mørk modus er av" }
    static func saved(_ title: String, _ time: Date) -> String { "Lagret «\(title)» · \(date(time))" }
    static func brightness(_ level: Int) -> String { "Lysstyrke \(level) %" }
    static func column(_ sum: SkillEngine.ColumnSum) throws -> String {
        var text = try number(sum.total) + " · " + (sum.count == 1 ? "1 tall" : "\(sum.count) tall")
        if sum.header { text += ". Overskriften er ikke med" }
        if let skipped = sum.skippedTotal {
            text += ". Siste rad, \(try number(skipped)), er summen av radene over og er ikke telt to ganger"
        }
        return text + (sum.header || sum.skippedTotal != nil ? "." : "")
    }
    /// The macOS style, «Skjermbilde 2026-12-17 kl. 10.30.45», in the Mac's time zone.
    package static func screenshotName(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = LocalTime.zone
        format.dateFormat = "yyyy-MM-dd 'kl.' HH.mm.ss"
        return screenshot + " " + format.string(from: date)
    }
    package static func pixels(_ points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        let factor = scale.isFinite && scale >= 1 ? scale : 1
        return (Int((points.width * factor).rounded()), Int((points.height * factor).rounded()))
    }
    /// Calendar titles and file names come from outside. Line breaks become spaces,
    /// invisible and direction characters are removed, and nothing makes the list unreadable.
    package static func display(_ value: String, limit: Int = 200) -> String {
        var out = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            if CharacterSet.newlines.contains(scalar) || scalar == "\t" { out.append(" "); continue }
            if scalar.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains(scalar) { continue }
            out.append(scalar)
        }
        let words = String(out).split(whereSeparator: \.isWhitespace)
        let text = words.joined(separator: " ")
        if text.isEmpty { return untitled }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
    static func volume(_ level: Int) -> String { "Volum \(level) %" }
    static func muted(_ muted: Bool) -> String { muted ? "Lyden er dempet" : "Lyden er på" }
    static func change(_ step: Int) -> String { step > 0 ? "+\(step) prosentpoeng" : "−\(-step) prosentpoeng" }
    static func captured(_ name: String) -> String { "Lagret på skrivebordet · \(name)" }
    static func opened(_ skill: Skill, _ preview: SkillPreview) -> String {
        if case .settings = skill { return "Systeminnstillinger er åpnet · ba om \(preview.target)" }
        if case .site = skill { return "\(preview.target) er åpnet i nettleseren" }
        return "Sendte søket til nettleseren · \(preview.app) · \(preview.target)"
    }
    static func filesDone(_ batch: FileBatch) -> String {
        if batch.items.isEmpty { return "Mappen er opprettet." }
        let count = batch.items.count
        let files = count == 1 ? "Én fil" : "\(count) filer"
        switch batch.action {
        case .move: return files + " flyttet"
        case .copy: return files + " kopiert"
        case .rename: return files + " har fått nytt navn"
        case .trash: return files + " lagt i papirkurven"
        default: return files
        }
    }
    static func number(_ value: Decimal) throws -> String {
        guard !value.isNaN else { throw FreeglideError.invalidCommand }
        return NSDecimalNumber(decimal: value).stringValue.replacingOccurrences(of: ".", with: ",")
    }
    static func list(_ values: [String], empty: String = "Ingen treff.") throws -> String {
        guard !values.isEmpty else { return empty }
        let results = values.prefix(50).map { display($0, limit: 400) }.joined(separator: "\n")
        return results + (values.count > 50 ? "\nViser de første 50 treffene." : "")
    }
    private static func format(_ date: Date, _ pattern: String) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "nb_NO")
        format.timeZone = LocalTime.zone
        format.dateFormat = pattern
        return format.string(from: date)
    }
    /// «fredag 18.12.2026 15:00». The weekday makes «klokka tre» and «neste fredag» easy to check.
    package static func date(_ date: Date) -> String { format(date, "EEEE dd.MM.yyyy HH:mm") }
    static func day(_ date: Date) -> String { format(date, "EEEE dd.MM.yyyy") }
    static func time(_ date: Date) -> String { format(date, "HH:mm") }
    static func event(_ title: String, _ start: Date, allDay: Bool) -> String {
        (allDay ? "Hele dagen" : time(start)) + " · " + display(title)
    }

    private static func folder(_ location: PersonalFolder) -> String {
        switch location {
        case .desktop: "Skrivebord"
        case .documents: "Dokumenter"
        case .downloads: "Nedlastinger"
        case .movies: "Filmer"
        case .pictures: "Bilder"
        case .music: "Musikk"
        }
    }

    static func preview(_ skill: Skill, _ resolution: SkillPlan.Resolution) throws -> SkillPreview {
        let risk = skill.risk
        switch (skill, resolution) {
        case let (.appointment(kind, title, start), .calendar(calendar)):
            let event = kind == .event
            let duration = event ? "–" + time(start.addingTimeInterval(3600)) : ""
            return .init(risk, event ? "Kalender" : "Påminnelser", event ? "Opprette avtalen?" : "Lage påminnelsen?",
                         calendar.name, title, lines: [date(start) + duration + " · " + LocalTime.place])
        case let (.agenda(range), _):
            return .init(risk, "Kalender", "Les avtaler", day(range.start), "Vis avtalene for valgt dag")
        case (.files(.find, _), _):
            return .init(risk, "Spotlight", "Finn filer", "Personlige mapper", "Vis treff")
        case let (.files(action, location), .files(batch)):
            let title: String
            switch action {
            case .create: title = "Opprette mappen?"
            case .move(_, _, true): title = "Opprette mappen og flytte filene?"
            case .move: title = "Flytte filene?"
            case .copy: title = "Kopiere filene?"
            case .rename: title = "Gi filene nytt navn?"
            case .trash: title = "Legge filene i papirkurven?"
            case .find: throw FreeglideError.invalidPlan
            }
            let path: String
            switch batch.folder {
            case .child(let name): path = folder(location) + "/" + name
            case .personal(let target): path = folder(location) + " → " + folder(target)
            case nil: path = folder(location)
            }
            let detail = risk == .red ? "Kan legges tilbake før papirkurven tømmes." : "Ingen filer erstattes."
            return .init(risk, "Finder", title, path, detail, lines: batch.lines, trash: risk == .red)
        case let (.mail(sender, nil), _):
            return .init(risk, "Mail", "Finn e-post", sender, "Vis avsender og emne")
        case let (_, .draft(draft, header)):
            return .init(risk, "Mail", header == nil ? "Lage et utkast?" : "Lage et svarutkast?",
                         draft.to, "Åpner et nytt utkast. Sending krever egen godkjenning.",
                         lines: ["Emne · " + draft.subject, draft.body])
        case let (.weather(place), _):
            return .init(risk, "Yr", "Åpne været på yr.no?", place, "Stedsnavnet sendes til yr.no i nettleseren.")
        case let (.search(query), _):
            return .init(risk, "DuckDuckGo", "Søke på nettet?", query, "Søket sendes til DuckDuckGo i nettleseren.")
        case let (.site(site), _):
            return .init(risk, "Nettleseren", site.isKnown ? "Åpne nettstedet" : "Åpne nettstedet?", site.name,
                         "Åpner https://\(site.address)")
        case (.sum, _), (.percent, _): return .init(risk, "Freeglide", "Regn ut", "Tall", "Vis svaret")
        case let (.column(index), _):
            return .init(risk, "Regneark", "Summer kolonne", String(UnicodeScalar(UInt8(65 + index))), "Les bare tall")
        case let (.volume(level), _): return .init(risk, "Lyd", "Still inn volum", volume(level), "Endre lydstyrken")
        case let (.volumeStep(step), _):
            return .init(risk, "Lyd", step > 0 ? "Skru opp lyden" : "Skru ned lyden", change(step), "Endre lydstyrken")
        case let (.mute(muted), _):
            return .init(risk, "Lyd", muted ? "Demp lyden" : "Slå på lyden", muted ? "Lyd av" : "Lyd på",
                         muted ? "Demp all lyd fra Mac-en" : "Slå på lyden igjen")
        case let (.brightness(level), _): return .init(risk, "Skjerm", "Still inn lysstyrke", brightness(level), "Endre lysstyrken")
        case let (.darkMode(on), _):
            return .init(risk, "Systeminnstillinger", on ? "Slå på mørk modus?" : "Slå av mørk modus?",
                         "Utseende", "Bruker Automatisering med System Events for å endre utseendet på Macen.")
        case let (.settings(panel), _):
            let name = switch panel {
            case .sound: "Lyd"
            case .display: "Skjermer"
            case .focus: "Fokus"
            case .network: "Nettverk"
            case .bluetooth: "Bluetooth"
            case .appearance: "Utseende"
            }
            return .init(risk, "Systeminnstillinger", "Åpne innstillingspanelet", name, "Åpne panelet")
        case (.screenshot, _): return .init(risk, "Freeglide", "Ta skjermbilde", "Skrivebord", "Lagre hovedskjermen som PNG")
        default: throw FreeglideError.invalidPlan
        }
    }
}

extension Skill {
    /// Do not direct people to the Accessibility setting for an unrelated denial.
    package func explanation(for reason: FreeglideError) -> String? {
        switch (self, reason) {
        case (.appointment(.event, _, _), .permissionDenied), (.agenda, .permissionDenied):
            return "Freeglide mangler kalendertilgang. Gi tilgang under Tilganger i Freeglide-innstillingene, eller slå på Freeglide i Systeminnstillinger › Personvern og sikkerhet › Kalendere. Gi så kommandoen på nytt."
        case (.appointment(.reminder, _, _), .permissionDenied):
            return "Freeglide mangler tilgang til Påminnelser. Gi tilgang under Tilganger i Freeglide-innstillingene, eller slå på Freeglide i Systeminnstillinger › Personvern og sikkerhet › Påminnelser. Gi så kommandoen på nytt."
        case (.darkMode, .permissionDenied):
            return "Endring av utseendet krever tilgang til System Events. Gi tilgang under Tilganger i Freeglide-innstillingene, eller i Systeminnstillinger › Personvern og sikkerhet › Automatisering."
        case (.screenshot, .permissionDenied):
            return "Skjermbilde krever tilgang til Skjermopptak. Slå på Freeglide i Systeminnstillinger › Personvern og sikkerhet › Skjermopptak, eller trykk Cmd-Shift-3."
        case (.brightness, .unsupported):
            return "Freeglide kan ikke endre lysstyrken. macOS har ikke noe offentlig grensesnitt for det på Mac med Apple-chip. Bruk lysstyrketastene eller Kontrollsenter."
        case (.mail, .permissionDenied):
            return "Spotlight viser ikke e-post til apper uten full disktilgang, så jeg kan ikke se om meldingen finnes. Søk i Mail i stedet."
        case (.column, .ambiguous), (.column, .unsupported), (.column, .noMatch):
            return "Jeg kunne ikke bekrefte alle tallene i én kolonne. Ingen sum er vist."
        case (.mail, .ambiguous):
            return "Jeg fant ikke én entydig melding med lesbar avsender og emne. Åpne meldingen i Mail."
        case (.files, .staleTarget):
            return "Filene eller målmappen har endret seg, eller navnet er i bruk."
        default: return nil
        }
    }
}
