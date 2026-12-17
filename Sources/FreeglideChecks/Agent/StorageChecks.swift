import Darwin
import Foundation
import FreeglideCore
import FreeglideAgent
import Synchronization

@MainActor private func withFolder(_ body: (URL) async throws -> Void) async throws {
    // Foundation abbreviates /private/var as /var even after URL resolution.
    guard let path = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw FreeglideError.storageFailed }
    defer { free(path) }
    let folder = URL(filePath: String(cString: path), directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder.appending(path: "private", directoryHint: .isDirectory))
}

private func row(_ time: UInt64 = 11) -> LogEntry {
    LogEntry(runID: UUID(), step: 1, milestone: .dispatch, uptimeNS: time, route: .look,
             risk: .green, action: .press, effect: .sent)
}

private func permissions(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

@MainActor func checkAgentStorage(_ suite: CheckSuite) async {
    await suite.check("Private storage, normalisation, uniqueness, reopening, editing and deletion") {
        _ = LocalStore() // Initializing the production store performs no IO.
        try await withFolder { url in
            let s = Sample(), store = LocalStore(directory: url)
            let recipe = Recipe(name: "  A\u{30A}pne   søk ", bundleID: "test.fixture", steps: [s.step])
            try expect(try await store.list().isEmpty)
            try await store.save(recipe)
            let other = LocalStore(directory: url)
            let list = try await other.list()
            try expect(list.count == 1 && list.first?.name == "Åpne søk")
            try await expectError(.ambiguous) {
                try await store.save(.init(name: "ÅPNE SØK", bundleID: "annen.app", steps: [s.step]))
            }
            let edited = Recipe(id: recipe.id, name: "Morgen", bundleID: "test.fixture", steps: [s.step])
            try await store.save(edited)
            let entry = row()
            try await store.append(entry)
            try expect(try await other.entries() == [entry])
            try expect(try permissions(url) == 0o700)
            for file in ["activity-v1.jsonl", "recipes.json"] {
                try expect(try permissions(url.appending(path: file)) == 0o600)
            }
            try await store.clear()
            try await store.clear()
            try expect(try await other.entries().isEmpty)
            try expect(try await other.list() == [edited])
            try await other.remove(id: recipe.id)
            try expect(try await store.list().isEmpty)
            try await expectError(.noMatch) { try await store.remove(id: recipe.id) }
        }
    }

    await suite.check("Rejects scripts, field values, free IDs, unknown effects and an empty recipe") {
        try await withFolder { url in
            let s = Sample(), store = LocalStore(directory: url)
            for label in ["", " ", "sudo; rm", "Passord", "BankID", "foo://test", "x\nY", UUID().uuidString] {
                try await expectError(.invalidPlan) {
                    try await store.save(.init(name: label, bundleID: s.binding.bundleID, steps: [s.step]))
                }
            }
            let steps: [[PlanStep]] = [
                [], [.init(.scroll(.up, count: 2), expecting: .textInserted)],
                [.init(.write(text: "hemmelig", field: nil), expecting: .textInserted)],
                [.init(.menu(path: ["Arkiv", "osascript"]), expecting: .activationObserved)],
                [.init(.press(.init(label: UUID().uuidString)), expecting: .activationObserved)],
                Array(repeating: s.step, count: 9)
            ]
            for values in steps {
                try await expectError(.invalidPlan) {
                    try await store.save(.init(name: "Ugyldig", bundleID: s.binding.bundleID, steps: values))
                }
            }
            try await expectError(.invalidPlan) {
                try await store.save(.init(name: "Ugyldig", bundleID: "../test", steps: [s.step]))
            }
            try expect(try await store.list().isEmpty)
        }
    }

    await suite.check("The local activity log contains no command, label, bundle name or field value") {
        try await withFolder { url in
            let s = Sample(), store = LocalStore(directory: url)
            let field = ScreenElement(role: .textArea, label: "Skjult etikett", frame: s.button.frame,
                                      isEnabled: true, isProtected: false)
            let screen = ScreenSnapshot(binding: s.binding, elements: [field], focusedID: field.id)
            let step = PlanStep(.write(text: "ÆØÅ privat", field: nil), expecting: .textInserted)
            let agent = Coordinator(language: FakeLanguage(.reflex(step), risk: .green),
                                    desktop: FakeAccessibility(screen: screen), input: FakeInput(),
                                    planner: FakePlanner([]), recipes: store, log: store)
            let command = Command(text: "Skriv «ÆØÅ privat»", source: .keyboard, binding: s.binding)
            try expect(await agent.run(command, stop: StopSignal()) { _, _ in } == .completed(steps: 1))
            let raw = try String(contentsOf: url.appending(path: "activity-v1.jsonl"), encoding: .utf8)
            try expect(!["Skriv", "privat", "Skjult", "etikett", "ÆØÅ", s.binding.bundleID, field.id.uuidString]
                .contains(where: raw.contains))
            let saved = try await store.entries()
            let replay = try raw.split(separator: "\n").map { try JSONDecoder().decode(LogEntry.self, from: Data($0.utf8)) }
            try expect(replay == saved && saved.last?.effect == .confirmed)
        }
    }

    await suite.check("Yes, no and a missing answer keep code and clock time after reopening") {
        try await withFolder { url in
            let store = LocalStore(directory: url)
            let answers: [Bool?] = [true, false, nil]
            for (i, answer) in answers.enumerated() {
                try await store.append(LogEntry(runID: UUID(), step: 1, milestone: .approval, uptimeNS: UInt64(i),
                                                risk: .red, wallTimeMS: 1_800_000_000_000, approved: answer))
            }
            let rows = try await LocalStore(directory: url).entries()
            try expect(rows.map(\.approved) == answers && rows.allSatisfy { $0.wallTimeMS == 1_800_000_000_000 })
        }
    }

    await suite.check("Rotates by bytes and seven days, also on restart and read-only use") {
        try await withFolder { url in
            let now = Mutex(1_800_000_000.0)
            let time: @Sendable () -> Date = { Date(timeIntervalSince1970: now.withLock { $0 }) }
            let store = LocalStore(directory: url, capacity: 630, wallTime: time)
            for index in 0..<12 { try await store.append(row(UInt64(index))) }
            let rows = try await store.entries()
            try expect(!rows.isEmpty && rows.count < 12 && rows.last?.uptimeNS == 11)
            try expect(try Data(contentsOf: url.appending(path: "activity-v1.jsonl")).count <= 630)
            // A rewrite may delete rows up to an hour before they turn seven days old, never later.
            now.withLock { $0 += 2 * 3_600 }
            let last = row(99)
            try await store.append(last)
            now.withLock { $0 += 7 * 86_400 - 2 * 3_600 }
            let reopened = LocalStore(directory: url, capacity: 630, wallTime: time)
            try expect(try await reopened.entries() == [last])
            now.withLock { $0 += 2 * 3_600 }
            try expect(try await store.entries().isEmpty)
            try expect(!FileManager.default.fileExists(atPath: url.appending(path: "activity-v1.jsonl").path))
        }
    }

    await suite.check("A full 5 MB log loses only the oldest whole rows after a restart") {
        try await withFolder { url in
            let file = url.appending(path: "activity-v1.jsonl")
            let store = LocalStore(directory: url)
            let first = row()
            try await store.append(first)
            let line = try Data(contentsOf: file)
            let count = 5_000_000 / line.count
            var full = Data(capacity: 5_000_000)
            for _ in 0..<count { full.append(line) }
            try full.write(to: file)
            let reopened = LocalStore(directory: url)
            let sample = Sample(), input = FakeInput()
            let agent = Coordinator(language: FakeLanguage(.look(sample.step), risk: .green),
                                    desktop: FakeAccessibility(screen: sample.screen), input: input,
                                    planner: FakePlanner([]), recipes: reopened, log: reopened)
            let cmd = sample.command
            try expect(await agent.run(cmd, stop: StopSignal()) { _, _ in } == .completed(steps: 1))
            let kept = try await reopened.entries()
            try expect(kept.filter { $0.runID == first.runID }.count < count)
            try expect(kept.first == first && kept.last?.runID == cmd.id && kept.last?.effect == .confirmed)
            try expect(try Data(contentsOf: file).count <= 5_000_000)
            // A file beyond the limit no longer stops every command. Only the newest whole rows are kept.
            try (full + line).write(to: file)
            let recovered = try await LocalStore(directory: url).entries()
            try expect(!recovered.isEmpty && recovered.allSatisfy { $0 == first })
            try expect(try Data(contentsOf: file).count <= 5_000_000)
            try await reopened.clear()
        }
    }

    await suite.check("Corrupt and foreign recipe files are rejected, a damaged log is repaired and can be deleted separately") {
        try await withFolder { url in
            let store = LocalStore(directory: url)
            try await store.save(.init(name: "Morgen", bundleID: "test.fixture", steps: [Sample().step]))
            try await store.append(row())
            let activity = url.appending(path: "activity-v1.jsonl")
            let recipe = url.appending(path: "recipes.json")
            let saved = try Data(contentsOf: recipe)
            for bad in ["", "{", #"{"recipes":[],"version":2}"#, #"{"recipes":[],"secret":"x","version":1}"#] {
                try Data(bad.utf8).write(to: recipe)
                try await expectError(.storageFailed) { _ = try await store.list() }
                try await expectError(.storageFailed) { try await store.remove(id: UUID()) }
            }
            try saved.write(to: recipe)
            // A log cut off in the middle of a write is repaired instead of stopping every command.
            let bytes = try Data(contentsOf: activity)
            try bytes.dropLast(20).write(to: activity)
            try expect(try await store.entries().isEmpty)
            try await store.append(row())
            try expect(try await store.entries().count == 1)
            try await store.clear()
            try expect(try await store.list().count == 1)
            try expect(try await store.entries().isEmpty)
        }
    }

    await suite.check("A full disk before the atomic swap keeps both old files and stops before dispatch") {
        try await withFolder { url in
            let store = LocalStore(directory: url), s = Sample()
            let initial = row(), recipe = Recipe(name: "Morgen", bundleID: "test.fixture", steps: [s.step])
            try await store.append(initial)
            try await store.save(recipe)
            let full = LocalStore(directory: url, beforeCommit: { throw POSIXError(.ENOSPC) })
            try await expectError(.storageFailed) { try await full.append(row()) }
            try await expectError(.storageFailed) { try await full.remove(id: recipe.id) }
            try await expectError(.storageFailed) { try await full.save(recipe) }
            let input = FakeInput()
            let agent = Coordinator(language: FakeLanguage(.look(s.step), risk: .green),
                                    desktop: FakeAccessibility(screen: s.screen), input: input,
                                    planner: FakePlanner([]), recipes: full, log: full)
            try expect(await agent.run(s.command, stop: StopSignal()) { _, _ in } == .failed(.storageFailed))
            try expect(await input.attempts.isEmpty)
            try expect(try await store.entries() == [initial])
            try expect(try await store.list() == [recipe])
            try expect(try FileManager.default.contentsOfDirectory(atPath: url.path).count == 2)
        }
    }

    await suite.check("Links, shared files and open permissions are rejected without changing other data") {
        try await withFolder { url in
            let fm = FileManager.default, store = LocalStore(directory: url)
            let parent = url.deletingLastPathComponent()
            let victim = parent.appending(path: "outside")
            let data = Data("Urørt".utf8)
            try data.write(to: victim)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: victim.path)
            try fm.createSymbolicLink(at: url, withDestinationURL: parent)
            try await expectError(.storageFailed) { _ = try await store.entries() }
            try fm.removeItem(at: url)
            try await store.clear()
            let file = url.appending(path: "activity-v1.jsonl")
            try fm.createSymbolicLink(at: file, withDestinationURL: victim)
            try await expectError(.storageFailed) { try await store.clear() }
            try await expectError(.storageFailed) { try await store.append(row()) }
            try fm.removeItem(at: file)
            try fm.linkItem(at: victim, to: file)
            try await expectError(.storageFailed) { try await store.clear() }
            try fm.removeItem(at: file)
            try await store.append(row())
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            try await expectError(.storageFailed) { _ = try await store.entries() }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            try await expectError(.storageFailed) { _ = try await store.list() }
            try expect(try Data(contentsOf: victim) == data)
        }
    }
}
