import Darwin
import Foundation
import FreeglideCore
import FreeglideAgent
import FreeglideLanguage
import Synchronization

/// Regression checks for recipes, cards, clocks and the activity log.
@MainActor func checkAgentRepairs(_ suite: CheckSuite) async {
    await suite.check("«Kjør oppskriften …» and other forms the language accepts work through the whole route") {
        for text in ["Kjør oppskriften Ukesrapport", "kjør oppskrift ukesrapport", "start oppskrift Ukesrapport",
                     "Bruk oppskrifta Ukesrapport.", "kjør oppskriften som heter Ukesrapport",
                     "Kjør oppskrift «Ukesrapport»", "Freeglide, kjøre oppskriften Ukesrapport, takk",
                     "køyre oppskrifta Ukesrapport", "kan du kjøre oppskriften kalt Ukesrapport nå",
                     "run the recipe Ukesrapport"] {
            let s = Sample(), input = FakeInput(), store = MemoryStore()
            await store.save(Recipe(name: "Ukesrapport", bundleID: s.binding.bundleID, steps: [s.step]))
            let agent = Coordinator(language: NorwegianLanguage(), desktop: FakeAccessibility(screen: s.screen),
                                    input: input, planner: FakePlanner([]), recipes: store, log: store)
            let result = await agent.run(Command(text: text, source: .speech, binding: s.binding),
                                         stop: StopSignal()) { _, _ in }
            try expect(result == .completed(steps: 1), "«\(text)» gave \(result)")
            try expect(await input.attempts.count == 1)
        }
        // The agent checks the words itself, whatever the language reports.
        for text in ["Ikke kjør oppskriften Ukesrapport", "kjør oppskriften Ukesrapport og slett alt",
                     "kjør oppskriften Ukesrapport, så send", "slett alt, kjør oppskrift Ukesrapport",
                     "kjør oppskriften Ukesrapport stopp", "kjør oppskrift"] {
            let s = Sample(), input = FakeInput(), store = MemoryStore()
            await store.save(Recipe(name: "Ukesrapport", bundleID: s.binding.bundleID, steps: [s.step]))
            let agent = Coordinator(language: FakeLanguage(.recipe(name: "Ukesrapport"), risk: .green),
                                    desktop: FakeAccessibility(screen: s.screen), input: input,
                                    planner: FakePlanner([]), recipes: store, log: store)
            let result = await agent.run(Command(text: text, source: .speech, binding: s.binding),
                                         stop: StopSignal()) { _, _ in }
            try expect(result == .ask(.invalidCommand), "«\(text)» gave \(result)")
            try expect(await input.attempts.isEmpty)
        }
    }

    await suite.check("A recipe continues after a green, delivered but unconfirmed press, and says uncertain") {
        let s = Sample()
        let next = ScreenElement(role: .button, label: "Neste", frame: CGRect(x: 10, y: 80, width: 80, height: 20),
                                 isEnabled: true, isProtected: false)
        let danger = ScreenElement(role: .button, label: "Slett alt", frame: CGRect(x: 10, y: 120, width: 80, height: 20),
                                   isEnabled: true, isProtected: false)
        let elements = [s.button, next, danger] + (1...25).map {
            ScreenElement(role: .link, label: "Sak \($0)", frame: CGRect(x: 10, y: 200 + $0 * 22, width: 200, height: 20),
                          isEnabled: true, isProtected: false)
        }
        let press: (String) -> PlanStep = { PlanStep(.press(.init(label: $0)), expecting: .activationObserved) }
        // Every press is delivered, but only the second can be read back, as in a web form.
        func outcome(_ steps: [PlanStep], language: any CommandLanguage, approve: Bool = true)
            async -> (AgentOutcome, Int, [AgentEvent]) {
            let input = FakeInput(), store = MemoryStore(), seen = Mutex(0), events = Mutex<[AgentEvent]>([])
            await store.save(Recipe(name: "Skjema", bundleID: s.binding.bundleID, steps: steps))
            let desktop = RepairDesktop(screens: {
                ScreenSnapshot(binding: s.binding, elements: elements, focusedID: s.button.id)
            }, readBack: {
                seen.withLock { $0 += 1; return $0 == 2 ? .confirmed : .unknown }
            })
            let agent = Coordinator(language: language, desktop: desktop, input: input, planner: FakePlanner([]),
                                    recipes: store, log: store)
            let result = await agent.run(Command(text: "kjør oppskrift Skjema", source: .speech, binding: s.binding),
                                         stop: StopSignal()) { _, event in
                events.withLock { $0.append(event) }
                if case .approval(let card) = event {
                    await agent.respond(ApprovalResponse(id: card.id, runID: card.runID, accepted: approve))
                }
            }
            return (result, await input.attempts.count, events.withLock { $0 })
        }
        let norwegian = NorwegianLanguage()
        // Green, then green: both run, and the result is never «done».
        var (result, sent, events) = await outcome([press("Søk"), press("Neste")], language: norwegian)
        try expect(sent == 2, "Sent \(sent)")
        try expect(result == .uncertain, "Gave \(result)")
        let verified = events.compactMap { event -> Verification? in
            if case .verified(let value) = event { return value }
            return nil
        }
        try expect(verified == [.unknown, .confirmed], "Gave \(verified)")
        // Green, then red: the red step is neither shown nor asked after an unconfirmed one.
        (result, sent, events) = await outcome([press("Søk"), press("Slett alt")], language: norwegian)
        try expect(sent == 1 && result == .uncertain, "Gave \(result) after \(sent)")
        try expect(!events.contains { if case .approval = $0 { return true }; return false })
        // A yellow first step stops at once, as before.
        (result, sent, _) = await outcome([press("Søk"), press("Neste")],
                                          language: FakeLanguage(.recipe(name: "Skjema"), risk: .yellow))
        try expect(sent == 1 && result == .uncertain)
        // One step that cannot be confirmed is uncertain, as before.
        (result, sent, _) = await outcome([press("Søk")], language: norwegian)
        try expect(sent == 1 && result == .uncertain)
        // A missing target after an unconfirmed step is still reported as uncertain, never as «not found».
        (result, sent, _) = await outcome([press("Søk"), press("Finnes ikke")], language: norwegian)
        try expect(sent == 1 && result == .uncertain, "Ga \(result)")
    }

    await suite.check("Yellow actions with enough detail get a card instead of an ambiguity question") {
        let s = Sample()
        // Opening an unknown app or System Settings.
        let open = PlanStep(.openApp(bundleID: "com.example.ukjent"), expecting: .frontmost(bundleID: "com.example.ukjent"))
        var (result, cards) = await yellow(.reflex(open), screen: s.screen, approve: false)
        try expect(result == .failed(.approvalDenied) && cards == 1, "Open app gave \(result)")
        (result, cards) = await yellow(.reflex(open), screen: s.screen, approve: false,
                                       language: NorwegianLanguage(), text: "åpne Systeminnstillinger")
        try expect(result == .failed(.approvalDenied) && cards == 1, "System Settings gave \(result)")
        // «OK» in a dialog whose text can be shown.
        let ok = ScreenElement(role: .button, label: "OK", frame: s.button.frame, isEnabled: true, isProtected: false)
        let cancel = ScreenElement(role: .button, label: "Avbryt", frame: CGRect(x: 0, y: 0, width: 60, height: 20),
                                   isEnabled: true, isProtected: false)
        let okStep = PlanStep(.press(.init(label: "OK")), expecting: .activationObserved)
        let dialog = ScreenSnapshot(binding: s.binding, elements: [cancel, ok], focusedID: ok.id,
                                    warnings: ["Vil du bruke dette som standard skrivebord?", "OK"])
        (result, cards) = await yellow(.look(okStep), screen: dialog, approve: true)
        try expect(result == .completed(steps: 1) && cards == 1, "OK gave \(result)")
        // Without any dialog text there is nothing to show, so it still refuses.
        for warnings in [[], ["OK"]] {
            let bare = ScreenSnapshot(binding: s.binding, elements: [cancel, ok], focusedID: ok.id, warnings: warnings)
            (result, cards) = await yellow(.look(okStep), screen: bare, approve: true)
            try expect(result == .failed(.cardUnavailable) && cards == 0)
        }
        // Return in a named message field of an unknown chat app, with the real language.
        let field = ScreenElement(role: .textArea, label: "Skriv en melding", frame: s.button.frame,
                                  isEnabled: true, isProtected: false)
        let chat = WindowBinding(pid: 42, launchedAt: 9, bundleID: "com.viber.osx", windowID: UUID())
        let window = ScreenSnapshot(binding: chat, elements: [field], focusedID: field.id)
        let enter = PlanStep(.shortcut(.enter), expecting: .activationObserved)
        (result, cards) = await yellow(.reflex(enter), screen: window, approve: false,
                                       language: NorwegianLanguage(), text: "trykk enter")
        try expect(result == .failed(.approvalDenied) && cards == 1, "Enter gave \(result)")
        // An unnamed text area cannot be described, so it is refused without a card.
        let unnamed = ScreenElement(role: .textArea, label: "", frame: s.button.frame, isEnabled: true,
                                    isProtected: false)
        let blank = ScreenSnapshot(binding: chat, elements: [unnamed], focusedID: unnamed.id)
        (result, cards) = await yellow(.reflex(enter), screen: blank, approve: true,
                                       language: NorwegianLanguage(), text: "trykk enter")
        try expect(result == .failed(.cardUnavailable) && cards == 0, "Without a name gave \(result)")
    }

    await suite.check("The list of used commands is bounded and still rejects recent repeats") {
        let s = Sample(), input = FakeInput()
        let agent = Coordinator(language: FakeLanguage(.ask(.unsupported), risk: .green),
                                desktop: FakeAccessibility(screen: s.screen), input: input,
                                planner: FakePlanner([]), recipes: MemoryStore(), log: MemoryStore())
        let commands = (0..<300).map { _ in Command(text: "Hva er klokka", source: .speech, binding: s.binding) }
        for command in commands {
            try expect(await agent.run(command, stop: StopSignal()) { _, _ in } == .ask(.unsupported))
        }
        // A recent duplicate is still refused.
        try expect(await agent.run(commands[299], stop: StopSignal()) { _, _ in } == .failed(.invalidCommand))
        try expect(await agent.run(commands[100], stop: StopSignal()) { _, _ in } == .failed(.invalidCommand))
        // The oldest are forgotten, so memory stays bounded. They are judged from scratch.
        try expect(await agent.run(commands[0], stop: StopSignal()) { _, _ in } == .ask(.unsupported))
        try expect(await input.attempts.isEmpty)
    }

    await suite.check("A clock that goes backwards or forwards never stops the app") {
        try await withLogFolder { url in
            let clock = Mutex(1_800_000_000.0)
            let time: @Sendable () -> Date = { Date(timeIntervalSince1970: clock.withLock { $0 }) }
            let store = LocalStore(directory: url, wallTime: time)
            let first = entry(1), second = entry(2), third = entry(3)
            try await store.append(first)
            clock.withLock { $0 -= 120 }
            try await store.append(second)
            try expect(try await store.entries() == [first, second], "The order follows the file")
            // A command runs normally with the clock two minutes back.
            let s = Sample(), input = FakeInput()
            let agent = Coordinator(language: FakeLanguage(.look(s.step), risk: .green),
                                    desktop: FakeAccessibility(screen: s.screen), input: input,
                                    planner: FakePlanner([]), recipes: store, log: store)
            try expect(await agent.run(s.command, stop: StopSignal()) { _, _ in } == .completed(steps: 1))
            // A year ahead, then corrected: nothing is blocked. The row stamped in the wrong year is removed
            // instead of living for a year, and the older rows were already removed as more than a week old.
            clock.withLock { $0 += 365 * 86_400 }
            try await store.append(third)
            clock.withLock { $0 -= 365 * 86_400 }
            let reopened = LocalStore(directory: url, wallTime: time)
            try expect(try await reopened.entries().isEmpty)
            try await reopened.append(first)
            try expect(try await reopened.entries() == [first])
            // A clock before 1970 does not stop it either.
            let broken = LocalStore(directory: url, wallTime: { Date(timeIntervalSince1970: -5) })
            try await broken.append(second)
            try expect(try await broken.entries() == [second])
        }
    }

    await suite.check("The log appends at the end without rewriting the whole file") {
        try await withLogFolder { url in
            let file = url.appending(path: "activity-v1.jsonl")
            let store = LocalStore(directory: url)
            for index in 0..<50 { try await store.append(entry(UInt64(index))) }
            let before = try Data(contentsOf: file)
            let inode = try identity(file)
            for index in 50..<60 { try await store.append(entry(UInt64(index))) }
            let after = try Data(contentsOf: file)
            try expect(try identity(file) == inode, "The file was swapped")
            try expect(after.prefix(before.count) == before && after.count > before.count)
            try expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
            try expect(try await LocalStore(directory: url).entries().map(\.uptimeNS) == (0..<60).map(UInt64.init))
            try expect(try FileManager.default.contentsOfDirectory(atPath: url.path) == ["activity-v1.jsonl"])
        }
    }

    await suite.check("A damaged log is repaired instead of stopping commands, and privacy holds") {
        try await withLogFolder { url in
            let file = url.appending(path: "activity-v1.jsonl")
            let store = LocalStore(directory: url)
            let rows = (0..<4).map { entry(UInt64($0)) }
            for row in rows { try await store.append(row) }
            var lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
            // A broken line in the middle, a foreign field and a cut-off write at the end.
            lines.insert("{\"time\":1,\"runID\":\"x\"", at: 1)
            lines.insert(lines[2].replacingOccurrences(of: "}", with: ",\"label\":\"Hemmelig\"}"), at: 3)
            let damaged = lines.joined(separator: "\n") + "\n" + "{\"time\":17"
            try Data(damaged.utf8).write(to: file)
            let reopened = LocalStore(directory: url)
            try expect(try await reopened.entries() == rows)
            let repaired = try String(contentsOf: file, encoding: .utf8)
            try expect(!repaired.contains("Hemmelig") && repaired.hasSuffix("}\n"))
            try expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
            let nine = entry(9)
            try await reopened.append(nine)
            try expect(try await reopened.entries() == rows + [nine])
            // A file far beyond the limit keeps only the newest whole rows.
            let capacity = 2_000
            let current = try Data(contentsOf: file)
            try (Data((String(repeating: "x", count: 5_000) + "\n").utf8) + current).write(to: file)
            let small = LocalStore(directory: url, capacity: capacity)
            try expect(try await small.entries() == rows + [nine])
            try expect(try Data(contentsOf: file).count <= capacity)
            // A link or a file others can read is still refused, never repaired.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            try await expectError(.storageFailed) { _ = try await small.entries() }
            try await expectError(.storageFailed) { try await small.append(entry(10)) }
        }
    }
}

// MARK: - Fixtures

private struct RepairDesktop: AccessibilityService {
    let screens: @Sendable () -> ScreenSnapshot
    let readBack: @Sendable () -> Verification
    func frontmost() async throws -> WindowBinding { screens().binding }
    func snapshot(for binding: WindowBinding) async throws -> ScreenSnapshot { screens() }
    func match(_ query: ElementQuery, in snapshot: ScreenSnapshot) -> Match {
        FakeAccessibility(screen: snapshot).match(query, in: snapshot)
    }
    func prepare(_ step: PlanStep, in snapshot: ScreenSnapshot) async throws -> PreparedAction {
        try await FakeAccessibility(screen: snapshot).prepare(step, in: snapshot)
    }
    func validate(_ proposal: PreparedAction, at point: CGPoint?) async throws {}
    func performNative(_ permit: ExecutionPermit) async -> PressResult { .result(.notSent(.unsupported)) }
    func verifyInsertion(_ proposal: PreparedAction, prefix: String) async -> Verification { .unknown }
    func verify(_ proposal: PreparedAction) async -> Verification { readBack() }
}

/// Runs one yellow action and counts the approval cards.
@MainActor private func yellow(_ intent: Intent, screen: ScreenSnapshot, approve: Bool,
                               language: (any CommandLanguage)? = nil, text: String = "gjør det")
    async -> (AgentOutcome, Int) {
    let input = FakeInput(), cards = Mutex(0)
    let agent = Coordinator(language: language ?? FakeLanguage(intent, risk: .yellow),
                            desktop: FakeAccessibility(screen: screen), input: input, planner: FakePlanner([]),
                            recipes: MemoryStore(), log: MemoryStore())
    let result = await agent.run(Command(text: text, source: .speech, binding: screen.binding),
                                 stop: StopSignal()) { _, event in
        if case .approval(let card) = event {
            cards.withLock { $0 += 1 }
            await agent.respond(ApprovalResponse(id: card.id, runID: card.runID, accepted: approve))
        }
    }
    return (result, cards.withLock { $0 })
}

private func entry(_ uptime: UInt64) -> LogEntry {
    LogEntry(runID: UUID(), step: 1, milestone: .dispatch, uptimeNS: uptime, route: .look, risk: .green,
             action: .press, effect: .sent)
}

private func identity(_ url: URL) throws -> UInt64 {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw FreeglideError.storageFailed }
    return info.st_ino
}

@MainActor private func withLogFolder(_ body: (URL) async throws -> Void) async throws {
    guard let path = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw FreeglideError.storageFailed }
    defer { free(path) }
    let folder = URL(filePath: String(cString: path), directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder.appending(path: "private", directoryHint: .isDirectory))
}
