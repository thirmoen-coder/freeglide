import Foundation
import FreeglideCore
import FreeglideSkills

/// Everyday Norwegian times in the Mac's own time zone.
///
/// A clock hour from 1 to 11 without a part of the day is read the way people speak:
/// 1–6 is the afternoon («klokka tre» is 15:00), and 7–11 is the next of morning or
/// evening on the chosen day. A leading zero («03:00»), 0, 12 and 13–23 are exact.
/// A time that falls in a DST gap or repeat is never guessed, and a time that has
/// passed on an explicitly named day is refused rather than moved to another day.
enum SkillTime {
    static let weekdays = ["søndag", "mandag", "tirsdag", "onsdag", "torsdag", "fredag", "lørdag"]
    static let months = ["januar", "februar", "mars", "april", "mai", "juni", "juli", "august",
                         "september", "oktober", "november", "desember"]

    enum Part: Equatable { case morning, afternoon, night }

    enum Day: Equatable {
        case offset(Int)
        case weekday(Int, next: Bool)
        case nextWeek
        case date(month: Int, day: Int)
    }

    struct Clock: Equatable {
        let hour: Int
        let minute: Int
        /// False for 1–11 said without a part of the day.
        let exact: Bool
    }

    // MARK: Parsing

    static func parse(_ input: String, now: Date) throws -> Date {
        let words = input.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, words.count <= 12 else { throw FreeglideError.invalidCommand }
        if let delay = relative(words) {
            // Elapsed time, including across both DST transitions.
            return Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60 + delay)
        }
        var rest = words[...]
        if rest.first == "på" || rest.first == "den" { rest = rest.dropFirst() }
        var day: Day?
        var part: Part?
        var defaultHour = 9
        if let read = readDay(&rest) { (day, part, defaultHour) = read }
        let clock = try readClock(&rest, needsPrefix: day == nil)
        if let said = readPart(&rest) {
            guard part == nil || part == said else { throw FreeglideError.ambiguous }
            part = said
        }
        if day == nil, clock != nil {
            if rest.first == "på" || rest.first == "den" { rest = rest.dropFirst() }
            if let read = readDay(&rest) {
                guard part == nil || read.1 == nil || part == read.1 else { throw FreeglideError.ambiguous }
                day = read.0
                part = part ?? read.1
            }
        }
        guard rest.isEmpty, day != nil || clock != nil else { throw FreeglideError.invalidCommand }
        let hours = clock.map { candidates($0, part) } ?? [defaultHour]
        let minute = clock?.minute ?? 0
        let cal = LocalTime.calendar
        if let day {
            let range = try interval(day, now: now, cal)
            for hour in hours {
                let date = try exact(hour, minute, in: range, cal)
                if date > now { return date }
            }
            // «i dag klokka åtte» at ten: every reading of the time on that day is behind us.
            throw FreeglideError.timePassed
        }
        var options: [Date] = []
        for offset in 0...1 {
            let range = try LocalTime.day(offset, from: now)
            for hour in hours {
                let date = try exact(hour, minute, in: range, cal)
                if date > now { options.append(date) }
            }
        }
        guard let first = options.min() else { throw FreeglideError.ambiguous }
        return first
    }

    /// «om 20 minutter», «om to timer», «om en halvtime», «om et kvarter».
    static func relative(_ words: [String]) -> TimeInterval? {
        guard words.count >= 2, words[0] == "om" else { return nil }
        let rest = Array(words.dropFirst())
        switch rest.joined(separator: " ") {
        case "en time", "ein time", "én time", "1 time": return 3600
        case "en halvtime", "ein halvtime", "en halv time", "ein halv time", "halvtime": return 1800
        case "et kvarter", "eit kvarter", "ett kvarter": return 900
        case "halvannen time", "halvannan time", "halvannen", "halvanna time": return 5400
        default: break
        }
        guard rest.count >= 2, let unit = rest.last,
              let count = NorwegianNumbers.cardinal(rest.dropLast().joined(separator: " ")) else { return nil }
        switch unit {
        case "minutt", "minutter", "minutta", "min": return (1...1440).contains(count) ? Double(count) * 60 : nil
        case "time", "timer", "timar": return (1...48).contains(count) ? Double(count) * 3600 : nil
        default: return nil
        }
    }

    /// A day phrase at the front, its part of the day and the hour used when no time is said.
    static func readDay(_ rest: inout ArraySlice<String>) -> (Day, Part?, Int)? {
        let words = Array(rest.prefix(3))
        func take(_ count: Int, _ value: (Day, Part?, Int)) -> (Day, Part?, Int) {
            rest = rest.dropFirst(count)
            return value
        }
        guard let first = words.first else { return nil }
        let second = words.count > 1 ? words[1] : ""
        switch (first, second) {
        case ("i", "dag"): return take(2, (.offset(0), nil, 9))
        case ("i", "morgen"), ("i", "morgon"):
            if words.count > 2, words[2] == "tidlig" { return take(3, (.offset(1), .morning, 8)) }
            return take(2, (.offset(1), nil, 9))
        case ("i", "overmorgen"), ("i", "overmorgon"): return take(2, (.offset(2), nil, 9))
        case ("i", "kveld"), ("i", "kveldt"), ("i", "kvell"): return take(2, (.offset(0), .afternoon, 19))
        case ("i", "ettermiddag"): return take(2, (.offset(0), .afternoon, 15))
        case ("neste", "uke"), ("neste", "veke"), ("over", "helgen"), ("over", "helga"),
             ("etter", "helgen"), ("etter", "helga"): return take(2, (.nextWeek, nil, 9))
        default: break
        }
        if first == "neste", let index = weekdays.firstIndex(of: second) { return take(2, (.weekday(index, next: true), nil, 9)) }
        if let index = weekdays.firstIndex(of: first) { return take(1, (.weekday(index, next: false), nil, 9)) }
        // «24. desember», «24 desember»
        if first.wholeMatch(of: /[0-9]{1,2}\.?/) != nil, let day = Int(first.filter(\.isNumber)),
           let month = months.firstIndex(of: second) {
            return take(2, (.date(month: month + 1, day: day), nil, 9))
        }
        return nil
    }

    static func readPart(_ rest: inout ArraySlice<String>) -> Part? {
        let words = Array(rest.prefix(2))
        guard words.count == 2, ["om", "på", "i"].contains(words[0]) else { return nil }
        // «i kveld» and «i ettermiddag» name a day as well and are read by readDay.
        if words[0] == "i", !["natt", "natten"].contains(words[1]) { return nil }
        let part: Part? = switch words[1] {
        case "morgenen", "morgonen", "formiddagen", "føremiddagen": .morning
        case "ettermiddagen", "kvelden", "kvelds", "ettermiddag": .afternoon
        case "natta", "natten", "natt": .night
        default: nil
        }
        if part != nil { rest = rest.dropFirst(2) }
        return part
    }

    /// «klokka tre», «kl. 15.30», «10:30», «halv fire», «kvart over ti», «fem på halv tre».
    static func readClock(_ rest: inout ArraySlice<String>, needsPrefix: Bool) throws -> Clock? {
        var words = rest
        var prefixed = false
        if let first = words.first, ["klokka", "klokken", "kl", "kl."].contains(first) {
            words = words.dropFirst()
            prefixed = true
        }
        guard let first = words.first else {
            if prefixed { throw FreeglideError.invalidCommand }
            return nil
        }
        // «halv» and «kvart» are clock words on their own. Other forms need «klokka» or a day first.
        let bare = prefixed || !needsPrefix
        // hh:mm and hh.mm
        if bare, let m = first.wholeMatch(of: /([0-9]{1,2})[:.]([0-9]{2})/) {
            guard let minute = Int(m.2), (0...59).contains(minute) else { throw FreeglideError.invalidCommand }
            let clock = try hour(String(m.1), minute: minute)
            rest = words.dropFirst()
            return clock
        }
        let w = Array(words.prefix(4))
        // halv H
        if w.count >= 2, w[0] == "halv" {
            rest = words.dropFirst(2)
            return try before(w[1], minutes: 30)
        }
        // kvart over/på H, N over/på [halv] H
        if w.count >= 3, bare || w[0] == "kvart", ["over", "på"].contains(w[1]) {
            let amount: Int?
            if w[0] == "kvart" { amount = 15 } else { amount = NorwegianNumbers.cardinal(w[0]) }
            if let amount, (1...29).contains(amount) {
                let after = w[1] == "over"
                if w[2] == "halv", w.count >= 4 {
                    rest = words.dropFirst(4)
                    return try before(w[3], minutes: after ? 30 - amount : 30 + amount)
                }
                if w[2] != "halv" {
                    rest = words.dropFirst(3)
                    if after { return try hour(w[2], minute: amount) }
                    return try before(w[2], minutes: amount)
                }
            }
        }
        // A bare hour.
        if bare, first.wholeMatch(of: /[0-9]{1,2}/) != nil || NorwegianNumbers.cardinal(first) != nil {
            // Without «klokka», a number after a day must not swallow a title word such as «to».
            guard prefixed || first.first?.isNumber == true else { return nil }
            rest = words.dropFirst()
            return try hour(first, minute: 0)
        }
        if prefixed { throw FreeglideError.invalidCommand }
        return nil
    }

    /// An hour as said or written. A leading zero, 0 and 12–23 are exact.
    static func hour(_ text: String, minute: Int) throws -> Clock {
        guard let value = NorwegianNumbers.cardinal(text), (0...23).contains(value) else {
            throw FreeglideError.invalidCommand
        }
        let padded = text.count == 2 && text.first == "0"
        return Clock(hour: value, minute: minute, exact: padded || value == 0 || value >= 12)
    }

    /// «halv fire» is 30 minutes before four. «halv ett» is 12:30.
    static func before(_ text: String, minutes: Int) throws -> Clock {
        guard let value = NorwegianNumbers.cardinal(text), (1...24).contains(value), (1...59).contains(minutes) else {
            throw FreeglideError.invalidCommand
        }
        let hour = value - 1
        if hour == 0 { return Clock(hour: 12, minute: 60 - minutes, exact: false) }
        return Clock(hour: hour, minute: 60 - minutes, exact: hour >= 12)
    }

    /// Hours to try in order of preference.
    static func candidates(_ clock: Clock, _ part: Part?) -> [Int] {
        let h = clock.hour
        if h == 12 { return part == .night ? [0] : [12] }
        if clock.exact { return [h] }
        switch part {
        case .morning: return [h]
        case .afternoon: return [h + 12]
        case .night: return h <= 5 ? [h] : [h + 12]
        case nil: return h <= 6 ? [h + 12] : [h, h + 12]
        }
    }

    // MARK: Calendar

    static func interval(_ day: Day, now: Date, _ cal: Calendar) throws -> DateInterval {
        let today = cal.component(.weekday, from: now)
        let nextMonday = { (2 - today + 7) % 7 == 0 ? 7 : (2 - today + 7) % 7 }()
        switch day {
        case .offset(let offset): return try LocalTime.day(offset, from: now)
        case let .weekday(index, next):
            if next { return try LocalTime.day(nextMonday + (index + 6) % 7, from: now) }
            let distance = (index + 1 - today + 7) % 7
            return try LocalTime.day(distance == 0 ? 7 : distance, from: now)
        case .nextWeek: return try LocalTime.day(nextMonday, from: now)
        case let .date(month, day):
            let year = cal.component(.year, from: now)
            for candidate in [year, year + 1] {
                let parts = DateComponents(year: candidate, month: month, day: day)
                guard let start = cal.date(from: parts),
                      cal.component(.day, from: start) == day, cal.component(.month, from: start) == month else {
                    throw FreeglideError.invalidCommand
                }
                if start >= cal.startOfDay(for: now), let range = cal.dateInterval(of: .day, for: start) { return range }
            }
            throw FreeglideError.invalidCommand
        }
    }

    static func exact(_ hour: Int, _ minute: Int, in range: DateInterval, _ cal: Calendar) throws -> Date {
        guard (0...23).contains(hour), (0...59).contains(minute) else { throw FreeglideError.invalidCommand }
        let time = DateComponents(hour: hour, minute: minute, second: 0)
        let start = range.start.addingTimeInterval(-1)
        guard let result = cal.nextDate(after: start, matching: time, matchingPolicy: .strict,
                                        repeatedTimePolicy: .first),
              result >= range.start, result < range.end,
              cal.nextDate(after: start, matching: time, matchingPolicy: .strict,
                           repeatedTimePolicy: .last) == result else { throw FreeglideError.ambiguous }
        return result
    }

    // MARK: Calendar commands

    /// The skill and the range of free title text in `text`, which the danger scan skips.
    static func appointment(_ text: String, now: Date) throws -> (Skill, Range<String.Index>?)? {
        let lower = text.lowercased()
        if let a = text.wholeMatch(of: /(?:vis|les|hent|finn) (?:meg )?(?:avtaler|avtalene|møter|møtene|kalenderen) (?:for |i )?(i dag|i morgen|i morgon)/.ignoresCase()) {
            return (.agenda(try LocalTime.day(a.1.lowercased() == "i dag" ? 0 : 1, from: now)), nil)
        }
        if let a = text.wholeMatch(of: /(?:vis|les) (dagens|morgendagens) (?:avtaler|møter)/.ignoresCase()) {
            return (.agenda(try LocalTime.day(a.1.lowercased() == "dagens" ? 0 : 1, from: now)), nil)
        }
        if let a = lower.wholeMatch(of: /hva (?:har jeg|står|skjer) (?:i |på )?(?:kalenderen |timeplanen )?(?:for )?(i dag|i morgen|i morgon)/) {
            return (.agenda(try LocalTime.day(a.1 == "i dag" ? 0 : 1, from: now)), nil)
        }
        if let a = text.wholeMatch(of: /(?:minn|min|påminn) meg (?:på|om) (.+)/.ignoresCase()) {
            let (title, date) = try split(a.1, now: now)
            guard let title else { throw FreeglideError.invalidCommand }
            return (.appointment(.reminder, title: try clean(title), at: date), title.startIndex..<title.endIndex)
        }
        guard let a = text.wholeMatch(of: /(?:lag|opprett|legg inn|sett opp) (?:(?:en|et|ei|ein|eit) )?(?:ny |nytt )?(møte|avtale|hendelse|påminnelse|aktivitet) (.+?)(?: med (?:tittel|navn|namn) (.+))?/.ignoresCase()) else { return nil }
        let kind: CalendarKind = a.1.lowercased() == "påminnelse" ? .reminder : .event
        let name = a.1.prefix(1).uppercased() + a.1.dropFirst().lowercased()
        if let explicit = a.3 {
            return (.appointment(kind, title: try clean(explicit), at: try parse(String(a.2), now: now)),
                    explicit.startIndex..<explicit.endIndex)
        }
        let (title, date) = try split(a.2, now: now)
        guard let title else { return (.appointment(kind, title: name, at: date), nil) }
        var cleaned = try clean(title)
        // «møte med Kari» keeps the kind in front of the person.
        if cleaned.lowercased().hasPrefix("med ") { cleaned = name + " " + cleaned }
        return (.appointment(kind, title: cleaned, at: date), title.startIndex..<title.endIndex)
    }

    /// The longest tail that is a time. A tail that is a time but ambiguous is never skipped.
    static func split(_ text: Substring, now: Date) throws -> (Substring?, Date) {
        var cuts = [text.startIndex]
        for index in text.indices where text[index] == " " { cuts.append(text.index(after: index)) }
        for cut in cuts {
            do {
                let date = try parse(String(text[cut...]), now: now)
                guard cut > text.startIndex else { return (nil, date) }
                let title = text[text.startIndex..<text.index(before: cut)]
                return (title, date)
            } catch FreeglideError.invalidCommand {
                continue
            }
        }
        throw FreeglideError.invalidCommand
    }

    /// Drop the linking words in «om å kjøpe melk» and «som heter Planlegging».
    static func clean(_ title: Substring) throws -> String {
        var value = String(title)
        for lead in ["som heter ", "som het ", "om at ", "om å ", "om ", "at ", "å "]
        where value.lowercased().hasPrefix(lead) {
            value = String(value.dropFirst(lead.count))
            break
        }
        guard safeLine(value) else { throw FreeglideError.invalidCommand }
        return value
    }
}
