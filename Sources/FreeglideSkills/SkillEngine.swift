import Foundation
import FreeglideCore

package struct CalendarTarget: Equatable, Sendable {
    package let id: String
    package let name: String
    package init(_ id: String, _ name: String) { self.id = id; self.name = name }
}

package struct MailHeader: Equatable, Sendable {
    package let id: String
    package let address: String
    package let subject: String
    package init(_ id: String, _ address: String, _ subject: String) {
        self.id = id
        self.address = address
        self.subject = subject
    }
}

/// A mutator must call beginDispatch at its boundary and return only after
/// independent readback. Reads run under the same deadline and stop signal.
package protocol SkillHost: Sendable {
    func calendar(_ kind: CalendarKind) async throws -> CalendarTarget
    func save(_ kind: CalendarKind, _ title: String, _ date: Date, in calendar: CalendarTarget,
              permit: ExecutionPermit) async throws
    func agenda(_ range: DateInterval) async throws -> [String]
    func search(_ filter: FileFilter) async throws -> [String]
    func messages(_ sender: String) async throws -> [MailHeader]
    /// True when the open draft was read back, false when Mail is in front but the form was unreadable.
    func compose(_ draft: Draft, permit: ExecutionPermit) async throws -> Bool
    func open(_ url: URL, permit: ExecutionPermit) async throws
    func column(_ index: Int, in binding: WindowBinding) async throws -> [String]
    func volume(_ level: Int, permit: ExecutionPermit) async throws
    /// Moves the volume by `step` percentage points, within 0 to 100, and returns the level read back.
    func changeVolume(by step: Int, permit: ExecutionPermit) async throws -> Int
    func mute(_ muted: Bool, permit: ExecutionPermit) async throws
    func dark(_ enabled: Bool, permit: ExecutionPermit) async throws
    func capture(permit: ExecutionPermit) async throws -> String
}

package struct SkillPlan: Sendable {
    package let preview: SkillPreview
    let skill: Skill
    let resolved: Resolution

    enum Resolution: Equatable, Sendable {
        case calendar(CalendarTarget)
        case files(FileBatch)
        case draft(Draft, MailHeader?)
        case url(URL)
        case direct
    }
}

package struct SkillEngine: Sendable {
    private let host: any SkillHost
    private let files: HomeFiles

    package init(host: any SkillHost, home: URL, trash: (@Sendable (URL) throws -> URL)? = nil) {
        self.host = host
        var local = HomeFiles(home: home)
        if let trash { local.trash = trash }
        files = local
    }

    package static func live(desktop: any AccessibilityService) -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Self(host: MacServices(desktop: desktop, home: home), home: home)
    }

    package func prepare(_ skill: Skill) async throws -> SkillPlan {
        try Task.checkCancellation()
        let resolution: SkillPlan.Resolution
        switch skill {
        case let .appointment(kind, title, date):
            guard safeLine(title), date > Date() else { throw FreeglideError.invalidCommand }
            resolution = .calendar(try await host.calendar(kind))
        case .files(.find, _): resolution = .direct
        case let .files(action, folder): resolution = .files(try files.scoped(to: folder).prepare(action))
        case .draft(let draft): resolution = .draft(draft, nil)
        case let .mail(sender, .some(reply)):
            let headers = try await host.messages(sender)
            guard let one = headers.first else { throw FreeglideError.noMatch }
            guard headers.count == 1 else { throw FreeglideError.ambiguous }
            let draft = try Draft(to: one.address, subject: SkillText.reply(one.subject), body: reply)
            resolution = .draft(draft, one)
        case .weather(let place): resolution = .url(try Links.search(place, weather: true))
        case .search(let query): resolution = .url(try Links.search(query, weather: false))
        case .site(let site):
            guard let url = site.url else { throw FreeglideError.invalidCommand }
            resolution = .url(url)
        case .settings(let panel): resolution = .url(try Links.settings(panel))
        // macOS has no public way to set the built-in display's brightness on Apple
        // Silicon. The request is understood and explained, but nothing is attempted.
        case .brightness: throw FreeglideError.unsupported
        case .volume(let value) where !(0...100).contains(value): throw FreeglideError.invalidCommand
        case .volumeStep(let step) where step == 0 || !(-100...100).contains(step): throw FreeglideError.invalidCommand
        case .column(let index) where !(0...25).contains(index): throw FreeglideError.invalidCommand
        default: resolution = .direct
        }
        let preview = try SkillText.preview(skill, resolution)
        guard preview.isValid(for: skill.risk) else { throw FreeglideError.ambiguous }
        return SkillPlan(preview: preview, skill: skill, resolved: resolution)
    }

    package func execute(_ plan: SkillPlan, permit: ExecutionPermit,
                         validate: @Sendable () async throws -> Void) async throws -> String {
        guard permit.proposal.skill == plan.preview, permit.risk == plan.skill.risk else {
            throw FreeglideError.approvalDenied
        }
        try permit.claim()
        if plan.skill.risk != .green {
            let current = try await prepare(plan.skill)
            guard current.resolved == plan.resolved else { throw FreeglideError.staleTarget }
        }
        try await validate()
        try permit.checkLive()
        let result: String
        switch (plan.skill, plan.resolved) {
        case let (.appointment(kind, title, date), .calendar(calendar)):
            try await host.save(kind, title, date, in: calendar, permit: permit)
            result = SkillText.saved(title, date)
        case let (.agenda(range), .direct):
            try permit.beginDispatch()
            result = try SkillText.list(await host.agenda(range), empty: SkillText.noEvents)
        case let (.files(.find(filter), _), .direct):
            try permit.beginDispatch()
            result = try SkillText.list(await host.search(filter))
        case let (.files(_, folder), .files(batch)):
            try files.scoped(to: folder).apply(batch, permit: permit)
            result = SkillText.filesDone(batch)
        case let (.mail(sender, nil), .direct):
            try permit.beginDispatch()
            let matches = try await host.messages(sender)
            result = try SkillText.list(matches.map { $0.address + " · " + $0.subject })
        case let (.draft, .draft(draft, _)), let (.mail, .draft(draft, _)):
            result = try await host.compose(draft, permit: permit) ? SkillText.draftDone : SkillText.draftUnread
        case let (.weather, .url(url)), let (.search, .url(url)), let (.settings, .url(url)), let (.site, .url(url)):
            try await host.open(url, permit: permit)
            result = SkillText.opened(plan.skill, plan.preview)
        case let (.percent(percent, base), .direct):
            try permit.beginDispatch()
            result = try SkillText.number(percent * base / 100)
        case let (.sum(values), .direct):
            try permit.beginDispatch()
            guard !values.isEmpty else { throw FreeglideError.invalidCommand }
            result = try SkillText.number(values.reduce(0, +))
        case let (.column(index), .direct):
            try permit.beginDispatch()
            let rows = try await host.column(index, in: permit.proposal.snapshot.binding)
            result = try SkillText.column(Self.total(rows))
            try await validate()
        case let (.volume(level), .direct):
            try await host.volume(level, permit: permit)
            result = SkillText.volume(level)
        case let (.volumeStep(step), .direct):
            result = SkillText.volume(try await host.changeVolume(by: step, permit: permit))
        case let (.mute(muted), .direct):
            try await host.mute(muted, permit: permit)
            result = SkillText.muted(muted)
        case let (.darkMode(on), .direct):
            try await host.dark(on, permit: permit)
            result = SkillText.appearance(on)
        case (.screenshot, .direct): result = try await host.capture(permit: permit)
        default: throw FreeglideError.invalidPlan
        }
        try permit.checkLive()
        guard permit.dispatchNS != nil, !result.isEmpty else { throw FreeglideError.verificationFailed }
        return result
    }

    package struct ColumnSum: Equatable, Sendable {
        package let total: Decimal
        package let count: Int
        /// The last value equalled the sum of the values above it and was left out.
        package let skippedTotal: Decimal?
        package let header: Bool
    }

    /// Norwegian cells: «1 234,50» with a space, no-break space or thin space between
    /// thousands, and «−» as minus. A text cell is allowed only as the first, a header.
    /// A last row that equals the sum of the rows above is a sum row and is not counted twice.
    package static func total(_ rows: [String]) throws -> ColumnSum {
        var numbers: [Decimal] = []
        var header = false
        for raw in rows {
            let value = raw.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            if let number = number(value) {
                numbers.append(number)
            } else if numbers.isEmpty, !header, safeLine(value, limit: 80),
                      value.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
                      !value.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) {
                header = true
            } else {
                throw FreeglideError.ambiguous
            }
        }
        guard let last = numbers.last else { throw FreeglideError.noMatch }
        let above = numbers.dropLast().reduce(Decimal(0), +)
        if numbers.count >= 3, last != 0, last == above {
            return ColumnSum(total: above, count: numbers.count - 1, skippedTotal: last, header: header)
        }
        return ColumnSum(total: above + last, count: numbers.count, skippedTotal: nil, header: header)
    }

    static func number(_ value: String) -> Decimal? {
        var text = value.replacingOccurrences(of: "\u{2212}", with: "-")
        if text.wholeMatch(of: /-?[0-9]{1,3}(?:[ \u{00A0}\u{202F}][0-9]{3})+(?:,[0-9]{1,10})?/) != nil {
            text = text.filter { !" \u{00A0}\u{202F}".contains($0) }
        }
        guard text.wholeMatch(of: /-?[0-9]{1,15}(?:,[0-9]{1,10})?/) != nil else { return nil }
        return Decimal(string: text.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
    }
}

package enum Links {
    private static func encode(_ value: String) throws -> String {
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let result = value.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw FreeglideError.invalidCommand
        }
        return result
    }

    static func search(_ name: String, weather: Bool) throws -> URL {
        let prefix = weather ? "https://www.yr.no/nb/s%C3%B8k?q=" : "https://duckduckgo.com/?q="
        guard safeLine(name), let url = URL(string: prefix + (try encode(name))) else { throw FreeglideError.invalidCommand }
        return url
    }

    package static func compose(_ draft: Draft) throws -> URL {
        let query = try "subject=" + encode(draft.subject) + "&body=" + encode(draft.body)
        guard let url = URL(string: "mailto:" + draft.to + "?" + query) else { throw FreeglideError.invalidCommand }
        return url
    }

    static func settings(_ panel: Panel) throws -> URL {
        let pane = switch panel {
        case .sound: "Sound-Settings"
        case .network: "Network-Settings"
        case .display: "Displays-Settings"
        case .bluetooth: "BluetoothSettings"
        case .focus: "Focus-Settings"
        case .appearance: "Appearance-Settings"
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple." + pane + (panel == .bluetooth ? "" : ".extension")) else {
            throw FreeglideError.invalidCommand
        }
        return url
    }
}
