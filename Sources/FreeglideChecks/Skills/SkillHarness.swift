import Foundation
import FreeglideAccessibility
import FreeglideAgent
import FreeglideCore
import FreeglideInput
import FreeglideLanguage
import FreeglideSkills
import FreeglideThink
import FreeglideUI

actor TestHost: SkillHost {
    var headers = [MailHeader("1", "kari@example.org", "Invitasjon")]
    var saved: (CalendarKind, String, Date, CalendarTarget)?
    var draft: Draft?
    var opened: URL?
    var changes: [String] = []
    var rows = ["12", "40", "", "7,5"]
    var list = CalendarTarget("1", "Privat")
    var pretendSuccess = false
    var failAfterDispatch = false
    var diskFull = false
    var reads = 0
    var denied = false
    var readBack = true
    var days = ["10:00 · Planlegging", "14:30 · Lunsj"]
    func deny() { denied = true }
    func unreadableDraft() { readBack = false }
    func calendarDay(_ lines: [String]) { days = lines }

    func alterMail() { headers = [MailHeader("2", "ukjent@example.org", "Endret")] }
    func duplicate() { headers.append(MailHeader("3", "kari2@example.org", "Hei")) }
    func changeCalendar() { list = CalendarTarget("2", "Jobb") }
    func replaceCells(_ new: [String]) { rows = new }
    func broken(_ early: Bool) { pretendSuccess = early; failAfterDispatch = !early }
    func fillDisk() { diskFull = true }

    func calendar(_ kind: CalendarKind) throws -> CalendarTarget {
        reads += 1
        if denied { throw FreeglideError.permissionDenied }
        return list
    }
    func save(_ kind: CalendarKind, _ title: String, _ date: Date, in calendar: CalendarTarget,
              permit: ExecutionPermit) throws {
        try permit.beginDispatch()
        saved = (kind, title, date, calendar)
    }
    func agenda(_ range: DateInterval) -> [String] { days }
    func search(_ filter: FileFilter) -> [String] { ["~/Desktop/kvittering.pdf"] }
    func messages(_ sender: String) -> [MailHeader] { reads += 1; return sender == "Kari" ? headers : [] }
    func compose(_ draft: Draft, permit: ExecutionPermit) throws -> Bool {
        try permit.beginDispatch()
        self.draft = draft
        return readBack
    }
    func open(_ url: URL, permit: ExecutionPermit) throws {
        if pretendSuccess { return }
        try permit.beginDispatch()
        opened = url
        if failAfterDispatch { throw FreeglideError.verificationFailed }
    }
    func column(_ index: Int, in binding: WindowBinding) throws -> [String] {
        guard index == 1 else { throw FreeglideError.noMatch }
        return rows
    }
    func volume(_ level: Int, permit: ExecutionPermit) throws {
        try permit.beginDispatch()
        changes.append("volume \(level)")
        currentVolume = level
    }
    var currentVolume = 50
    func changeVolume(by step: Int, permit: ExecutionPermit) throws -> Int {
        try permit.beginDispatch()
        currentVolume = min(100, max(0, currentVolume + step))
        changes.append("volume \(currentVolume)")
        return currentVolume
    }
    func mute(_ muted: Bool, permit: ExecutionPermit) throws {
        try permit.beginDispatch()
        changes.append(muted ? "mute" : "unmute")
    }
    func dark(_ enabled: Bool, permit: ExecutionPermit) throws {
        try permit.beginDispatch()
        changes.append("dark \(enabled)")
    }
    func capture(permit: ExecutionPermit) throws -> String {
        try permit.beginDispatch()
        if diskFull { throw FreeglideError.storageFailed }
        changes.append("capture")
        return "Skjermbilde.png"
    }
}

struct SkillHarness: Sendable {
    let world: IntegrationWorld
    let store = MemoryStore()
    let host = TestHost()
    let desktop: Desktop
    let agent: Coordinator
    let home: URL
    var desk: URL { home.appendingPathComponent("Desktop") }

    /// `native` replaces the test host with a real host such as MacServices and fakes for macOS.
    init(_ app: String = "com.apple.finder", planner: any Planner = LocalPlanner(), onTrash: @escaping @Sendable () -> Void = {},
         configure: (inout IntegrationWorld.State) -> Void = { _ in },
         native: ((Desktop, URL) -> any SkillHost)? = nil) throws {
        guard let path = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw FreeglideError.storageFailed }
        defer { free(path) }
        home = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        let bin = home.appendingPathComponent("Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        world = IntegrationWorld(app) { state in
            state.add(1, "AXButton", app == "com.apple.Notes" ? "Nytt notat" : "Vis")
            state.onPress = { state, n in
                if n == 1 {
                    state.add(2, "AXTextField", "Tittel")
                    state.add(3, "AXTextArea", "Innhold")
                    state.focus = 2
                }
            }
            configure(&state)
        }
        desktop = Desktop(transport: world)
        let input = DesktopInput(desktop: desktop, events: world, keyboard: world, apps: world)
        let skills = SkillEngine(host: native?(desktop, home) ?? host, home: home) { file in
            let dest = bin.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: dest)
            onTrash()
            return dest
        }
        agent = Coordinator(language: NorwegianLanguage(), desktop: desktop, input: input, planner: planner,
                            recipes: store, log: store, skills: skills)
    }

    func clean() { try? FileManager.default.removeItem(at: home) }
    func make(_ name: String, _ contents: String = "data") throws {
        try Data(contents.utf8).write(to: desk.appendingPathComponent(name))
    }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: desk.appendingPathComponent(path).path) }
    var answer: String? {
        world.result.events.compactMap { if case .answer(let value) = $0 { return value }; return nil }.last
    }
    var content: ApprovalContent? { world.result.cards.last.flatMap { ApprovalContent($0, app: "Test") } }

    func run(_ text: String, yes: Bool = true, stop: StopSignal = StopSignal(),
             before: @escaping @Sendable (Approval) async -> Void = { _ in }) async throws -> AgentOutcome {
        let command = Command(text: text, source: .keyboard, binding: try await desktop.frontmost())
        return await agent.run(command, stop: stop) { _, event in
            world.edit { $0.events.append(event) }
            if case .approval(let card) = event {
                world.edit { $0.cards.append(card) }
                await before(card)
                let response = ApprovalResponse(id: card.id, runID: card.runID, accepted: yes)
                await agent.respond(response)
                await agent.respond(response)
            }
        }
    }

    func complete(_ text: String, steps: Int = 1) async throws {
        let outcome = try await run(text)
        try expect(outcome == .completed(steps: steps), "\(text) · \(outcome)")
    }
}
