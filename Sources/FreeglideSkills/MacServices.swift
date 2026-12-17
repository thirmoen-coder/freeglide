import AppKit
@preconcurrency import EventKit
import FreeglideCore

/// Created at launch without loading an event store or requesting any access.
/// A command never shows a system prompt: see `SkillAccess`.
package actor MacServices: SkillHost {
    let desktop: any AccessibilityService
    let files: HomeFiles
    let appearance: any AppearanceControl
    let access: @Sendable (SkillPermission) -> SkillAccessState
    private lazy var store = EKEventStore()

    package init(desktop: any AccessibilityService, home: URL,
                 appearance: any AppearanceControl = SystemAppearance(),
                 access: @escaping @Sendable (SkillPermission) -> SkillAccessState = SkillAccess.state) {
        self.desktop = desktop
        self.appearance = appearance
        self.access = access
        files = HomeFiles(home: home)
    }

    package func requireAccess(_ kind: CalendarKind) throws {
        try Task.checkCancellation()
        guard access(kind == .event ? .calendar : .reminders) == .granted else { throw FreeglideError.permissionDenied }
    }

    package func calendar(_ kind: CalendarKind) async throws -> CalendarTarget {
        try requireAccess(kind)
        let calendar = kind == .event ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
        guard let calendar, calendar.allowsContentModifications,
              safeLine(calendar.title) else { throw FreeglideError.unavailable }
        return CalendarTarget(calendar.calendarIdentifier, calendar.title)
    }

    package func save(_ kind: CalendarKind, _ title: String, _ date: Date, in target: CalendarTarget,
              permit: ExecutionPermit) async throws {
        guard try await calendar(kind) == target,
              let destination = store.calendar(withIdentifier: target.id), date > Date() else {
            throw FreeglideError.staleTarget
        }
        let item: EKCalendarItem
        let cal = LocalTime.calendar
        switch kind {
        case .event:
            let event = EKEvent(eventStore: store)
            event.calendar = destination
            event.title = title
            event.timeZone = cal.timeZone
            event.startDate = date
            event.endDate = date.addingTimeInterval(3600)
            try permit.beginDispatch()
            try store.save(event, span: .thisEvent, commit: true)
            item = event
        case .reminder:
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = destination
            reminder.title = title
            reminder.dueDateComponents = cal.dateComponents([.year, .month, .day, .hour, .minute, .timeZone], from: date)
            reminder.addAlarm(EKAlarm(absoluteDate: date))
            try permit.beginDispatch()
            try store.save(reminder, commit: true)
            item = reminder
        }
        let reader = EKEventStore()
        guard let stored = reader.calendarItem(withIdentifier: item.calendarItemIdentifier),
              stored.calendar.calendarIdentifier == target.id, stored.title == title else {
            throw FreeglideError.verificationFailed
        }
        if kind == .event, let event = stored as? EKEvent,
           event.startDate == date, event.endDate == date.addingTimeInterval(3600) { return }
        if kind == .reminder, let reminder = stored as? EKReminder,
           let due = reminder.dueDateComponents, cal.date(from: due) == date,
           reminder.alarms?.contains(where: { $0.absoluteDate == date }) == true { return }
        throw FreeglideError.verificationFailed
    }

    package func agenda(_ range: DateInterval) async throws -> [String] {
        try requireAccess(.event)
        let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: nil)
        return store.events(matching: predicate).sorted { $0.startDate < $1.startDate }.map {
            SkillText.event($0.title ?? "", $0.startDate, allDay: $0.isAllDay)
        }
    }

    package func search(_ filter: FileFilter) async throws -> [String] {
        try await Spotlight.files(filter, in: files)
    }

    package func messages(_ sender: String) async throws -> [MailHeader] {
        try await Spotlight.messages(sender, mail: files.home.appendingPathComponent("Library/Mail", isDirectory: true))
    }

    /// True when the open draft was read back. False when Mail opened it in front but
    /// its form could not be read, so the user is told to check it rather than to
    /// try again, which would open a second draft.
    package func compose(_ draft: Draft, permit: ExecutionPermit) async throws -> Bool {
        let mail = URL(fileURLWithPath: "/System/Applications/Mail.app", isDirectory: true)
        try await Self.launch(Links.compose(draft), with: mail, permit: permit)
        // Reuse the read-only form inspection. Never execute the Send action.
        let until = ContinuousClock.now + .seconds(3)
        while .now < until {
            try permit.checkLive()
            if let front = try? await desktop.frontmost(), front.bundleID == "com.apple.mail",
               front != permit.proposal.snapshot.binding,
               let screen = try? await desktop.snapshot(for: front), !screen.isRestricted,
               let button = screen.elements.first(where: { $0.role == .button &&
                   ["send", "send melding", "send message"].contains($0.label.lowercased()) }) {
                let step = PlanStep(.press(.init(label: button.label, role: .button)), expecting: .activationObserved)
                let expected = Consequence(.sendMail(to: [draft.to], cc: [], subject: draft.subject, content: draft.body),
                                           bundleID: front.bundleID, observedValues: [draft.to, ""])
                if let staged = try? await desktop.prepare(step, in: screen), let expected,
                   staged.consequence == expected { return true }
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        try permit.checkLive()
        // launch() already saw Mail come to the front after the draft link was opened.
        guard await Self.frontmost() == "com.apple.mail" else { throw FreeglideError.verificationFailed }
        return false
    }

    @MainActor private static func frontmost() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    package func open(_ url: URL, permit: ExecutionPermit) async throws {
        try await Self.launch(url, with: nil, permit: permit)
    }

    @MainActor private static func launch(_ url: URL, with application: URL?, permit: ExecutionPermit) async throws {
        let workspace = NSWorkspace.shared
        guard let app = application ?? workspace.urlForApplication(toOpen: url),
              let identifier = Bundle(url: app)?.bundleIdentifier else { throw FreeglideError.noMatch }
        let config = NSWorkspace.OpenConfiguration()
        try permit.checkLive()
        try permit.beginDispatch()
        let launched = try await workspace.open([url], withApplicationAt: app, configuration: config)
        for _ in 0..<25 {
            try permit.checkLive()
            if launched.bundleIdentifier == identifier,
               workspace.frontmostApplication?.processIdentifier == launched.processIdentifier { return }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw FreeglideError.verificationFailed
    }
}
