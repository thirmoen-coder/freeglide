import Foundation
import Synchronization
import FreeglideAgent
import FreeglideCore
import FreeglideLanguage
import FreeglideSkills
import FreeglideUI

/// Checks for stop words in titles, sound up, down and mute, and the Automation question.
@MainActor func checkSoundAndTitles(_ suite: CheckSuite) async {
    let parser = NorwegianLanguage()
    let now = Date(timeIntervalSince1970: 1_797_490_800) // 2026-12-17 08:00 UTC

    await suite.check("«Stopper» in a title is text, but the imperative «stopp» always stops") {
        for (text, title) in [("Minn meg på at bussen stopper i morgen klokka 9", "bussen stopper"),
                              ("Minn meg på å stoppe abonnementet i morgen", "stoppe abonnementet"),
                              ("Minn meg på å ringe Kari i morgen", "ringe Kari"),
                              ("Minn meg på å sende fakturaen i morgen", "sende fakturaen")] {
            guard case .appointment(_, let saved, _)? = try parser.skill(text, now: now)?.skill else {
                throw CheckFailure(description: "No reminder: \(text)")
            }
            try expect(saved == title, "\(text): «\(saved)»")
        }
        for text in ["Minn meg på stopp i morgen", "Minn meg på å stopp bussen i morgen",
                     "Minn meg på tannlegen i morgen stopp"] {
            let stopped: Bool
            do { stopped = try parser.skill(text, now: now) == nil && parser.parse(text) == .stop }
            catch FreeglideError.cancelled { stopped = true }
            try expect(stopped, text)
        }
        // BankID in the title is still refused.
        try await expectError(.ambiguous) { _ = try parser.skill("Minn meg på å fornye BankID i morgen", now: now) }
    }

    await suite.check("The sound can be turned up, down, muted and on again") {
        let cases: [(String, Skill)] = [
            ("skru opp lyden", .volumeStep(10)), ("Skru opp volumet", .volumeStep(10)), ("øk lyden", .volumeStep(10)),
            ("høyere lyd", .volumeStep(10)), ("volum opp", .volumeStep(10)), ("skru ned lyden", .volumeStep(-10)),
            ("senk volumet", .volumeStep(-10)), ("lavere lyd", .volumeStep(-10)), ("lyden ned", .volumeStep(-10)),
            ("demp lyden", .mute(true)), ("slå av lyden", .mute(true)), ("lyd av", .mute(true)),
            ("slå på lyden", .mute(false)), ("skru på lyden igjen", .mute(false)), ("lyden på", .mute(false)),
            ("sett volumet til 30 prosent", .volume(30))
        ]
        for (text, skill) in cases {
            let request = try parser.skill(text, now: now)
            try expect(request?.skill == skill, "\(text) gave \(String(describing: request?.skill))")
            try expect(request?.skill.risk == .green && request?.skill.tool == "volume", text)
        }
        // Unknown forms are not guessed at.
        for text in ["skru opp lyden litt", "demp", "skru opp", "lyd"] {
            try expect(try parser.skill(text, now: now) == nil, text)
        }
        let h = try SkillHarness()
        defer { h.clean() }
        try await h.complete("skru opp lyden")
        try await h.complete("skru ned lyden")
        try await h.complete("skru ned lyden")
        try await h.complete("demp lyden")
        try await h.complete("slå på lyden")
        try expect(await h.host.changes == ["volume 60", "volume 50", "volume 40", "mute", "unmute"],
                   "\(await h.host.changes)")
        try expect(h.answer == "Lyden er på", h.answer ?? "-")
        // Green, so no card is shown.
        try expect(h.world.result.cards.isEmpty)
    }

    await suite.check("Volume steps outside 1–100 percentage points do nothing") {
        let engine = SkillEngine(host: TestHost(), home: FileManager.default.temporaryDirectory)
        for step in [0, 101, -101] {
            try await expectError(.invalidCommand) { _ = try await engine.prepare(.volumeStep(step)) }
        }
        let plan = try await engine.prepare(.volumeStep(-10))
        try expect(plan.preview.title == "Skru ned lyden" && plan.preview.target == "−10 prosentpoeng")
    }

    await suite.check("System Events is started before macOS is asked about Automation") {
        let order = Mutex<[String]>([])
        let state = await SkillAccess.askAutomation(
            start: { order.withLock { $0.append("start") } },
            ask: { order.withLock { $0.append("spør") }; return .granted })
        try expect(state == .granted && order.withLock { $0 } == ["start", "spør"], "\(order.withLock { $0 })")
    }

    await suite.check("A file that cannot be saved after dispatch gives uncertain, never the activity log error") {
        let h = try SkillHarness()
        defer { h.clean() }
        await h.host.fillDisk()
        // The skill writes its own files only after dispatch. Something may exist, so the result is uncertain.
        // Only `.failed(.storageFailed)` offers to delete the activity log, and that comes from the log itself.
        let outcome = try await h.run("ta skjermbilde")
        try expect(outcome == .uncertain, "\(outcome)")
        try expect(await h.host.changes.isEmpty)
    }
}
