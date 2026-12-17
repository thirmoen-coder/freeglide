import Foundation
import FreeglideAccessibility
import FreeglideAgent
import FreeglideCore
import FreeglideLanguage
import FreeglideSkills
import FreeglideUI

/// Regression checks for skills and time.
@MainActor func checkSkillRepairs(_ suite: CheckSuite) async {
    let iso = ISO8601DateFormatter()
    let oslo = TimeZone(identifier: "Europe/Oslo")

    await suite.check("«Åpne YouTube» opens the site at once, a spoken address asks first, and files and apps are not sites") {
        let parser = NorwegianLanguage()
        let now = Date()
        for (text, address) in [("Åpne YouTube.", "www.youtube.com"), ("åpne youtube", "www.youtube.com"),
                                ("Gå til NRK", "www.nrk.no"), ("Kan du åpne Netflix", "www.netflix.com"),
                                ("opne VG", "www.vg.no"), ("Åpne nettsiden til Finn", "www.finn.no")] {
            let request = try parser.skill(text, now: now)
            guard case .site(let site)? = request?.skill else { throw FreeglideError.noMatch }
            try expect(site.address == address && request?.skill.risk == .green && request?.consultPlanner == false, text)
        }
        for text in ["Åpne snl.no", "gå til snl punktum no"] {
            guard case .site(let site)? = try parser.skill(text, now: now)?.skill else { throw FreeglideError.noMatch }
            try expect(site.address == "snl.no" && !site.isKnown, text)
            try expect(try parser.skill(text, now: now)?.skill.risk == .yellow, text)
        }
        for text in ["åpne rapport.pdf", "åpne Kalkulator", "åpne Spotify", "åpne Lagre", "åpne javascript:alert",
                     "åpne youtube.com/watch?v=1", "åpne kari@snl.no", "åpne YouTube og slett alt"] {
            if case .site? = (try? parser.skill(text, now: now))??.skill { try expect(false, text) }
        }
        try expect(parser.worksAnywhere("Åpne YouTube.") && parser.worksAnywhere("åpne Kalkulator"))
        try expect(parser.worksAnywhere("demp lyden") && !parser.worksAnywhere("trykk Lagre"))
        try expect(!parser.worksAnywhere("summer kolonne B") && !parser.worksAnywhere("skriv hei i Søk"))

        // Through the whole chain, also with this app's own window in front, which is never read.
        for own in [false, true] {
            let test = try SkillHarness("com.apple.finder", configure: { state in
                guard own else { return }
                state.pid = ProcessInfo.processInfo.processIdentifier
                // A password field would block the command if the window were read.
                state.add(2, "AXTextField", "Passord")
                state.items[2]?.facts.subrole = "AXSecureTextField"
            })
            defer { test.clean() }
            try await test.complete("Åpne YouTube.")
            try expect(await test.host.opened?.absoluteString == "https://www.youtube.com")
            try expect(test.world.result.cards.isEmpty && test.answer == "YouTube er åpnet i nettleseren", test.answer ?? "")
        }
        let typed = try SkillHarness()
        defer { typed.clean() }
        try expect(try await typed.run("åpne snl.no", yes: false) != .completed(steps: 1))
        try expect(await typed.host.opened == nil && typed.world.result.cards.count == 1)
    }

    await suite.check("«søk etter» uses the search field of the app, web search only on explicit words and with a yellow card") {
        let parser = NorwegianLanguage()
        let now = Date()
        for text in ["søk etter faktura fra Kari Nordmann", "Søk etter symptomer på depresjon", "søk etter fly til Bergen",
                     "søk etter været i Tromsø"] {
            try expect(try parser.skill(text, now: now) == nil, text)
        }
        for (text, query) in [("Søk på nettet etter rød & blå", "rød & blå"), ("google katter", "katter"),
                              ("Kan du google norske fjell", "norske fjell"), ("søk etter fly til Bergen på nettet", "fly til Bergen"),
                              ("søk på DuckDuckGo etter vær", "vær"), ("Let på nettet etter billige fly", "billige fly"),
                              ("Kan du lete på internett etter Nordlys", "Nordlys")] {
            let request = try parser.skill(text, now: now)
            try expect(request?.skill == .search(query) && request?.skill.risk == .yellow, "\(text) \(String(describing: request))")
        }
        for text in ["Finn været i Tromsø", "hva er været i Bergen?", "Søk opp været i Tromsø på yr.no"] {
            try expect(try parser.skill(text, now: now)?.skill.risk == .yellow, text)
        }
        // Through the whole chain in Mail with a search field: nothing leaves the Mac.
        let mail = try SkillHarness("com.apple.mail", configure: { state in
            state.add(2, "AXTextField", "Søk")
            state.items[2]?.facts.subrole = "AXSearchField"
            state.focus = 2
        })
        defer { mail.clean() }
        try await mail.complete("Søk etter faktura fra Kari")
        try expect(await mail.host.opened == nil && mail.world.result.cards.isEmpty)
        try expect(mail.world.result.typed == "faktura fra Kari", mail.world.result.typed)
        // An explicit web search shows the text and the recipient, and «nei» sends nothing.
        let web = try SkillHarness()
        defer { web.clean() }
        try expect(try await web.run("Søk på nettet etter symptomer på influensa", yes: false) == .failed(.approvalDenied))
        try expect(await web.host.opened == nil)
        try expect(web.content?.risk == .yellow && web.content?.target == "symptomer på influensa")
        try expect(web.content?.consequence.contains("DuckDuckGo") == true)
        try await web.complete("Søk på nettet etter symptomer på influensa")
        try expect(await web.host.opened?.host == "duckduckgo.com")
        try await web.complete("Finn været i Tromsø")
        try expect(web.content?.consequence.contains("yr.no") == true && web.world.result.cards.count == 3)
    }

    await suite.check("Reminders with buy, pay, send and delete work, the rest of the command is still checked") {
        let parser = NorwegianLanguage()
        guard let now = iso.date(from: "2026-12-17T09:00:00Z") else { throw FreeglideError.invalidCommand }
        try LocalTime.$pinned.withValue(oslo) {
            for (text, title) in [("Minn meg på å kjøpe melk i morgen", "kjøpe melk"),
                                  ("Minn meg på å betale regningen i morgen", "betale regningen"),
                                  ("minn meg på å sende fakturaen i morgen klokka ni", "sende fakturaen"),
                                  ("Minn meg på å slette bildene på fredag", "slette bildene"),
                                  ("Lag en påminnelse om å kjøpe melk i morgen", "kjøpe melk"),
                                  ("Minn meg om å ringe legen i morgen klokka 10.30", "ringe legen"),
                                  ("Lag påminnelse i morgen med tittel Betal husleie", "Betal husleie")] {
                guard case .appointment(.reminder, let saved, _)? = try parser.skill(text, now: now)?.skill else {
                    throw CheckFailure(description: text)
                }
                try expect(saved == title, "\(text) → \(saved)")
            }
            // Outside the title the old checks still hold.
            for text in ["Minn meg på å kjøpe melk i morgen og send meldingen", "Minn meg på å kjøpe melk i morgen, nei vent",
                         "Minn meg på BankID-koden i morgen", "Minn meg på å kjøpe melk i morgen; slett alt"] {
                var refused = false
                do { refused = try parser.skill(text, now: now) == nil }
                catch { refused = true }
                try expect(refused, text)
            }
        }
        let h = try SkillHarness()
        defer { h.clean() }
        try await h.complete("Minn meg på å kjøpe melk i morgen")
        guard case let (.reminder, title, _, _)? = await h.host.saved else { throw FreeglideError.noMatch }
        try expect(title == "kjøpe melk" && h.content?.consequence == "kjøpe melk")
    }

    await suite.check("Everyday Norwegian, weekday on the card and the time zone of the system") {
        let parser = NorwegianLanguage()
        func when(_ text: String, _ now: String = "2026-12-17T09:00:00Z") throws -> String {
            guard let start = iso.date(from: now) else { throw FreeglideError.invalidCommand }
            guard case .appointment(_, _, let date)? = try parser.skill("Opprett møte " + text, now: start)?.skill else {
                throw CheckFailure(description: "no event: " + text)
            }
            return iso.string(from: date)
        }
        // Thursday 17 December 2026 at 10:00 in Oslo.
        let cases: [(String, String)] = [
            ("i morgen klokka tre", "2026-12-18T14:00:00Z"), ("i dag klokka tre", "2026-12-17T14:00:00Z"),
            ("tirsdag klokka tre", "2026-12-22T14:00:00Z"), ("klokka tre", "2026-12-17T14:00:00Z"),
            ("i dag klokka ni", "2026-12-17T20:00:00Z"), ("i morgen klokka ti", "2026-12-18T09:00:00Z"),
            ("i morgen klokka to", "2026-12-18T13:00:00Z"), ("i morgen klokka ett", "2026-12-18T12:00:00Z"),
            ("i morgen klokka tolv", "2026-12-18T11:00:00Z"),
            ("i morgen klokka tre om natta", "2026-12-18T02:00:00Z"), ("i morgen klokka fem om morgenen", "2026-12-18T04:00:00Z"),
            ("klokka sju i kveld", "2026-12-17T18:00:00Z"), ("klokka tre i morgen", "2026-12-18T14:00:00Z"),
            ("halv fire", "2026-12-17T14:30:00Z"), ("i morgen halv fire", "2026-12-18T14:30:00Z"),
            ("i morgen kvart over ti", "2026-12-18T09:15:00Z"), ("i morgen kvart på ti", "2026-12-18T08:45:00Z"),
            ("i morgen klokka 10.30", "2026-12-18T09:30:00Z"), ("i morgen kl. 15.30", "2026-12-18T14:30:00Z"),
            ("i morgen 10:30", "2026-12-18T09:30:00Z"), ("i morgen fem på halv tre", "2026-12-18T13:25:00Z"),
            ("i morgen klokka halv ett", "2026-12-18T11:30:00Z"),
            ("i kveld", "2026-12-17T18:00:00Z"), ("i kveld klokka åtte", "2026-12-17T19:00:00Z"),
            ("i ettermiddag", "2026-12-17T14:00:00Z"), ("neste uke", "2026-12-21T08:00:00Z"),
            ("over helgen", "2026-12-21T08:00:00Z"), ("neste fredag", "2026-12-25T08:00:00Z"),
            ("fredag", "2026-12-18T08:00:00Z"), ("på fredag", "2026-12-18T08:00:00Z"),
            ("neste tirsdag", "2026-12-22T08:00:00Z"), ("om 20 minutter", "2026-12-17T09:20:00Z"),
            ("om to timer", "2026-12-17T11:00:00Z"), ("om en halvtime", "2026-12-17T09:30:00Z"),
            ("om et kvarter", "2026-12-17T09:15:00Z"), ("i overmorgen klokka 14", "2026-12-19T13:00:00Z"),
            ("klokka 14", "2026-12-17T13:00:00Z"), ("24. desember klokka 18", "2026-12-24T17:00:00Z"),
            ("i morgen 03:00", "2026-12-18T02:00:00Z"), ("fredag 14:30", "2026-12-18T13:30:00Z")
        ]
        try await LocalTime.$pinned.withValue(oslo) {
            for (text, expected) in cases {
                let actual = try when(text)
                try expect(actual == expected, "\(text): \(actual) ≠ \(expected)")
            }
            // After 15:00 the next «klokka tre» in the afternoon is tomorrow.
            try expect(try when("klokka tre", "2026-12-17T15:30:00Z") == "2026-12-18T14:00:00Z")
            // A time that has passed on a named day is refused, never moved.
            try await expectError(.timePassed) { _ = try when("i dag klokka 08:00") }
            try await expectError(.timePassed) { _ = try when("17. desember klokka 08:30") }
            // Later today and tomorrow still work, and the time is never moved to another day.
            try expect(try when("i dag klokka 11") == "2026-12-17T10:00:00Z")
            try expect(try when("i morgen klokka 08:00") == "2026-12-18T07:00:00Z")
            try await expectError(.invalidCommand) { _ = try when("31. februar") }
            try await expectError(.invalidCommand) { _ = try when("klokka tjuefem") }
            // Calendar titles from the audit.
            guard let now = iso.date(from: "2026-12-17T09:00:00Z") else { throw FreeglideError.invalidCommand }
            for (text, title) in [("Opprett møte med Kari på fredag klokka 12", "Møte med Kari"),
                                  ("Minn meg på tannlegen på tirsdag", "tannlegen"),
                                  ("Minn meg på å spørre Kari om boka i morgen", "spørre Kari om boka"),
                                  ("Lag en avtale med tannlegen på fredag klokka 14", "Avtale med tannlegen"),
                                  ("Lag et møte i morgen klokka to", "Møte"),
                                  ("Opprett møte i morgen klokka ti med tittel Vinter", "Vinter")] {
                guard case .appointment(_, let saved, let date)? = try parser.skill(text, now: now)?.skill else {
                    throw CheckFailure(description: text)
                }
                try expect(saved == title, "\(text) → \(saved)")
                if text.contains("fredag klokka 12") { try expect(iso.string(from: date) == "2026-12-18T11:00:00Z") }
            }
            for text in ["Hva har jeg i kalenderen i dag?", "hva skjer i morgen", "Vis møtene i morgen"] {
                guard case .agenda? = try parser.skill(text, now: now)?.skill else { throw CheckFailure(description: text) }
            }
            try expect(SkillText.date(now) == "torsdag 17.12.2026 10:00", SkillText.date(now))
        }
        // The zone of the Mac, not Oslo: 09:00 in New York.
        try LocalTime.$pinned.withValue(TimeZone(identifier: "America/New_York")) {
            try expect(try when("i morgen klokka ni", "2026-12-17T15:00:00Z") == "2026-12-18T14:00:00Z")
            try expect(LocalTime.place == "New York")
        }
        // The card names the weekday and the place.
        let h = try SkillHarness()
        defer { h.clean() }
        try await h.complete("Minn meg på tannlegen tirsdag klokka tre")
        let line = h.content?.text ?? ""
        try expect(line.hasPrefix("tirsdag ") && line.contains(" 15:00") && line.hasSuffix(" · " + LocalTime.place), line)
    }

    await suite.check("The button «Ignorer» stops only the «kan du» form, and emoji or an empty title gives a readable list") {
        let h = try SkillHarness(configure: { $0.add(2, "AXButton", "Ignorer") })
        defer { h.clean() }
        try await h.complete("Sett volumet til 30")
        try expect(await h.host.changes == ["volume 30"])
        try expect(try await h.run("Kan du sette volumet til 40") != .completed(steps: 1))
        try expect(await h.host.changes == ["volume 30"])
        let list = try SkillHarness()
        defer { list.clean() }
        await list.host.calendarDay(["09:00 · Bursdag ❤️", "10:00 · Møte 👩‍💻", "11:00 · ", "12:00 · Ny\nlinje \u{202E}fdp.exe"])
        try await list.complete("Vis avtaler i dag")
        let answer = list.answer ?? ""
        try expect(answer.contains("Bursdag ❤") && answer.contains("Møte 👩") && !answer.contains("\u{202E}"), answer)
        try expect(answer.split(separator: "\n").count == 4 && answer.contains("Ny linje"), answer)
        try expect(SkillText.display("  \u{200B} ") == "(uten tittel)")
    }

    await suite.check("File names with &, #, +, [ ] and dashes are moved, dangerous characters still stop") {
        let names = ["R&D.pdf", "Møte #3.pdf", "C++.pdf", "Faktura [2026].pdf", "Kaffe – te.pdf", "Vanlig.pdf"]
        let h = try SkillHarness()
        defer { h.clean() }
        for name in names { try h.make(name) }
        try await h.complete("Lag en mappe Arkiv på skrivebordet og flytt PDF-ene dit")
        for name in names { try expect(h.exists("Arkiv/" + name) && !h.exists(name), name) }
        try h.make("Kvittering & co.pdf")
        try await h.complete("Flytt Kvittering & co.pdf til Arkiv")
        try expect(h.exists("Arkiv/Kvittering & co.pdf"))
        let bad = try SkillHarness()
        defer { bad.clean() }
        try bad.make("Vanlig.pdf")
        try bad.make("Ond\u{202E}fdp.exe.pdf")
        try expect(try await bad.run("Lag en mappe Arkiv på skrivebordet og flytt PDF-ene dit") != .completed(steps: 1))
        try expect(bad.exists("Vanlig.pdf") && !bad.exists("Arkiv"))
        for name in ["a:b.pdf", "skript.command", ".skjult.pdf", "a/b.pdf"] {
            try await expectError(.restricted) { _ = try HomeFiles.component(name) }
        }
    }

    await suite.check("Brightness is explained without an attempt, a screenshot gets the macOS name and pixel size") {
        let h = try SkillHarness()
        defer { h.clean() }
        let outcome = try await h.run("Sett lysstyrken til 60 %")
        try expect(outcome == .failed(.unsupported), "\(outcome)")
        try expect(await h.host.changes.isEmpty)
        let problem = h.world.result.events.compactMap { if case .skillProblem(let text) = $0 { return text }; return nil }
        try expect(problem.last?.contains("lysstyrketastene") == true, "\(problem)")
        try LocalTime.$pinned.withValue(oslo) {
            guard let date = iso.date(from: "2026-12-17T09:30:45Z") else { throw FreeglideError.invalidCommand }
            try expect(SkillText.screenshotName(date) == "Skjermbilde 2026-12-17 kl. 10.30.45")
        }
        let size = SkillText.pixels(CGSize(width: 1512, height: 982), scale: 2)
        try expect(size.width == 3024 && size.height == 1964)
        try expect(SkillText.pixels(CGSize(width: 1920, height: 1080), scale: .nan).width == 1920)
    }

    await suite.check("No permission dialog in the middle of a command, and AppleScript runs on the main thread") {
        let fake = FakeAppearance(.granted)
        let granted = try SkillHarness(native: { desktop, home in
            MacServices(desktop: desktop, home: home, appearance: fake, access: { _ in .granted })
        })
        defer { granted.clean() }
        try await granted.complete("Slå på mørk modus")
        try expect(fake.runs == [true] && fake.onMain == [true], "\(fake.runs) \(fake.onMain)")
        for state in [SkillAccessState.notDetermined, .denied, .unavailable] {
            let blocked = FakeAppearance(state)
            let h = try SkillHarness(native: { desktop, home in
                MacServices(desktop: desktop, home: home, appearance: blocked, access: { _ in state })
            })
            defer { h.clean() }
            try expect(try await h.run("Slå på mørk modus") == .failed(.permissionDenied))
            try expect(blocked.runs.isEmpty)
            // The reminder stops before any card and before EventKit is asked.
            try expect(try await h.run("Minn meg på tannlegen i morgen") == .failed(.permissionDenied))
            let texts = h.world.result.events.compactMap { if case .skillProblem(let text) = $0 { return text }; return nil }
            try expect(texts.contains { $0.contains("Tilganger i Freeglide-innstillingene") }, "\(texts)")
            try expect(h.world.result.cards.count == 1)
        }
    }

    await suite.check("A total row is not counted twice, a heading and spaces in numbers are accepted") {
        let h = try SkillHarness("com.apple.iWork.Numbers")
        defer { h.clean() }
        for (cells, expected) in [(["100", "200", "300"], "300 · 2 tall. Siste rad, 300, er summen av radene over og er ikke telt to ganger."),
                                  (["Beløp", "1 234", "766"], "2000 · 2 tall. Overskriften er ikke med."),
                                  (["1\u{00A0}000,50", "\u{2212}0,50"], "1000 · 2 tall"),
                                  (["100", "200", "301"], "601 · 3 tall")] {
            await h.host.replaceCells(cells)
            try await h.complete("Summer kolonne B")
            try expect(h.answer == expected, "\(cells) → \(h.answer ?? "-")")
        }
        for bad in [["1", "Sum"], ["Beløp", "Sum", "3"], ["1 23"]] {
            await h.host.replaceCells(bad)
            try expect(try await h.run("Summer kolonne B") == .ask(.ambiguous), "\(bad)")
        }
    }

    await suite.check("Email without full disk access and drafts that cannot be read back") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let locked = root.appendingPathComponent("Mail")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        defer {
            chmod(locked.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
        try Spotlight.mailReadable(locked)
        chmod(locked.path, 0)
        try await expectError(.permissionDenied) { try Spotlight.mailReadable(locked) }
        try await expectError(.noMatch) { try Spotlight.mailReadable(root.appendingPathComponent("Finnes ikke")) }
        try expect(Skill.mail(sender: "Kari", reply: nil).explanation(for: .permissionDenied)?.contains("full disktilgang") == true)
        let h = try SkillHarness("com.apple.mail")
        defer { h.clean() }
        await h.host.unreadableDraft()
        try await h.complete("Lag et utkast til kari@example.org med emne Hei og tekst Vi ses")
        try expect(h.answer == SkillText.draftUnread && h.world.result.sent.isEmpty)
    }
}

final class FakeAppearance: AppearanceControl, @unchecked Sendable {
    private let lock = NSLock()
    private let state: SkillAccessState
    private var dark = false
    private var calls: [(Bool, Bool)] = []
    init(_ state: SkillAccessState) { self.state = state }
    var runs: [Bool] { lock.withLock { calls.map(\.0) } }
    var onMain: [Bool] { lock.withLock { calls.map(\.1) } }
    func consent() async -> SkillAccessState { state }
    @MainActor func run(_ dark: Bool) throws {
        lock.withLock {
            calls.append((dark, Thread.isMainThread))
            self.dark = dark
        }
    }
    func isDark() -> Bool { lock.withLock { dark } }
}
