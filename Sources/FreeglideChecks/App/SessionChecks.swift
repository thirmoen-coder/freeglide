import Dispatch
import Foundation
import FreeglideAgent
import FreeglideCore
import FreeglideUI

@MainActor func checkSession(_ suite: CheckSuite) async {
    await suite.check("The panel is shown in the same call as the key press") {
        let bench = Bench()
        let clock = ContinuousClock()
        let time = clock.measure { bench.model.handle(.down) }
        try expect(bench.surface.states.last?.phase == .listening)
        try expect(time < .milliseconds(50), "Brukte \(time)")
        bench.model.escape()
    }
    await suite.check("Partial text is replaced, and only one final text starts a run") {
        let bench = Bench()
        try await bench.speak()
        await bench.speech.yield(.partial("trykk"), .partial("trykk på søk"))
        try await bench.until("the last partial text is shown") { bench.model.overlay.command == "trykk på søk" }
        try expect(await bench.runs() == 0)
        bench.model.handle(.up)
        try expect(bench.phase == .transcribing)
        try await bench.until("speech ends") { await bench.speech.finishes == 1 }
        await bench.speech.yield(.final("trykk Søk"), .final("slett alt"), .partial("for sent"))
        try await bench.until("the run has started") { await bench.runs() == 1 }
        try await bench.settle()
        try expect(await bench.runs() == 1)
        try expect(await bench.agent.commands.first?.text == "trykk Søk")
        try expect(await bench.agent.commands.first?.source == .speech)
        try expect(bench.model.overlay.command == "trykk Søk")
        await bench.agent.end(.cancelled)
    }
    await suite.check("The window is locked on key press, not when speech is done") {
        let bench = Bench(), other = Sample().binding
        try await bench.speak()
        try await bench.until("the window is read") { await bench.desktop.reads == 1 }
        await bench.desktop.bring(.success(other))
        bench.model.handle(.up)
        await bench.speech.yield(.final("rull ned"))
        try await bench.until("the run has started") { await bench.runs() == 1 }
        try expect(await bench.agent.commands.first?.binding == bench.sample.binding)
        try expect(await bench.desktop.reads == 1)
        await bench.agent.end(.cancelled)
    }
    await suite.check("A short press closes the microphone and starts nothing") {
        var timing = Bench.steady
        timing.tap = .seconds(60)
        let bench = Bench(timing: timing)
        // Both before and after the microphone has opened.
        bench.model.handle(.down)
        bench.model.handle(.up)
        try expect(bench.note?.title == AppStrings.shortTap)
        try await bench.until("the first session is cleaned up") { await bench.speech.cancels == 1 }
        try await bench.speak()
        bench.model.handle(.up)
        try await bench.until("the second session is cleaned up") { await bench.speech.cancels >= 2 }
        try expect(await bench.store.entries().isEmpty, "A press without a command is not activity")
        await bench.speech.yield(.final("trykk Søk"))
        try await bench.settle()
        try expect(await bench.runs() == 0)
    }
    await suite.check("Fast repeated presses never give two microphones or two runs") {
        let bench = Bench()
        for _ in 0..<12 {
            bench.model.handle(.down)
            bench.model.handle(.up)
            bench.model.handle(.down)
            try await Task.sleep(for: .microseconds(300))
            bench.model.handle(.escape)
        }
        try await bench.speak()
        await bench.speech.yield(.final("rull ned"))
        try await bench.until("the last run has started") { await bench.runs() == 1 }
        try await bench.settle()
        try expect(await bench.runs() == 1)
        try expect(await !bench.speech.overlapped)
        await bench.agent.end(.cancelled)
    }
    await suite.check("Silence, a denied microphone and speech errors are explained without a run") {
        let silent = Bench()
        try await silent.speak()
        silent.model.handle(.up)
        await silent.speech.yield(.final("  \n"))
        try await silent.until("the answer is shown") { silent.note?.title == AppStrings.noSpeech }

        let denied = Bench(access: [.accessibility: .granted, .microphone: .denied])
        denied.model.handle(.down)
        try await denied.until("the answer is shown") { denied.note?.remedy == .permissions }
        try expect(await denied.speech.starts == 0, "Opening the microphone would have shown a system dialog")
        try expect(await denied.permissions.requested.isEmpty)

        let broken = Bench()
        try await broken.speak()
        await broken.speech.fail(.noModel)
        try await broken.until("the error is shown") { broken.note != nil }
        for bench in [silent, denied, broken] { try expect(await bench.runs() == 0) }
    }
    await suite.check("Writing works without a microphone, and the keyboard moves only once the window is locked") {
        let bench = Bench(access: [.accessibility: .granted])
        bench.model.speechEntry = { .off }
        bench.model.handle(.down)
        try expect(bench.phase == .hidden, "The talk key must do nothing when voice is off")
        bench.model.compose()
        try expect(bench.phase == .composing(ready: false))
        try expect(!bench.model.overlay.takesKeyboard)
        bench.model.submit("for tidlig")
        try await bench.until("the field is ready") { bench.model.overlay.takesKeyboard }
        try expect(await bench.desktop.reads == 1)
        bench.model.submit("  trykk Søk\n")
        try expect(!bench.model.overlay.takesKeyboard)
        bench.model.submit("trykk Søk")
        try await bench.until("the agent has received the command") { await bench.runs() == 1 }
        try await bench.settle()
        let command = await bench.agent.commands.first
        try expect(command?.text == "trykk Søk" && command?.source == .keyboard)
        try expect(command?.binding == bench.sample.binding)
        try expect(await bench.runs() == 1)
        try expect(await bench.speech.starts == 0)
        await bench.agent.end(.cancelled)
    }
    await suite.check("An empty command stays in the field with an explanation") {
        let bench = Bench()
        try await bench.write(" \n\t ")
        try expect(bench.model.overlay.hint == AppStrings.emptyCommand)
        try expect(bench.phase == .composing(ready: true))
        try await bench.settle()
        try expect(await bench.runs() == 0)
        try expect(await bench.store.entries().isEmpty)
    }
    await suite.check("With our own window in front, opening something runs and a window command is explained") {
        let own = Bench(ownPID: 42, anywhere: { $0 == "åpne YouTube" })
        try await own.write("trykk Søk")
        try await own.until("the answer is shown") { own.note?.title == AppStrings.ownWindow }
        try expect(await own.runs() == 0)
        try await own.start("åpne YouTube")
        try expect(await own.runs() == 1)
        await own.agent.end(.cancelled)
    }
    await suite.check("A missing permission stops before the field opens") {
        let denied = Bench()
        await denied.desktop.bring(.failure(.permissionDenied))
        denied.model.compose()
        try await denied.until("the answer is shown") { denied.note?.remedy == .permissions }
        for bench in [denied] {
            try expect(!bench.surface.states.contains { $0.takesKeyboard })
            try expect(await bench.runs() == 0)
        }
    }
    await suite.check("Events from a foreign or finished run are not shown") {
        let bench = Bench()
        try await bench.start()
        let before = bench.model.overlay
        let foreign = UUID()
        await bench.agent.send(.preview(bench.sample.proposal, .green), as: foreign)
        await bench.agent.send(.phase(.executing), as: foreign)
        await bench.agent.send(.approval(bench.approval(run: foreign)), as: foreign)
        try expect(bench.model.overlay == before)
        try expect(bench.marker.shown.isEmpty)

        bench.model.handle(.escape)
        let stopped = bench.model.overlay
        await bench.agent.send(.preview(bench.sample.proposal, .green))
        await bench.agent.send(.verified(.confirmed))
        try expect(bench.model.overlay == stopped)
        try expect(bench.marker.shown.isEmpty)
        await bench.agent.end(.cancelled)
    }
    await suite.check("The interrupt stops the signal without waiting for the main thread") {
        let bench = Bench()
        let command = try await bench.start()
        let handler = bench.model.interruptHandler
        guard let signal = await bench.agent.signal else { throw FreeglideError.unavailable }
        // This blocks the main actor for the whole call, so only the synchronous part can have run.
        DispatchQueue.global().sync { handler() }
        try expect(signal.isStopped)
        try expect(bench.note == nil)
        try await bench.until("the panel shows stop") { bench.note?.kind == .stopped }
        try await bench.until("the agent is cancelled") { await bench.agent.cancelled == [command.id] }
        await bench.agent.end(.cancelled)
    }
    await suite.check("Esc before and after highlighting removes the frame and stops the run") {
        let before = Bench()
        let first = try await before.start()
        before.marker.isHeld = true
        let preview = Task { await before.agent.send(.preview(before.sample.proposal, .green)) }
        try await before.until("the frame is on its way") { before.marker.visible != nil }
        before.model.handle(.escape)
        try expect(before.marker.visible == nil)
        before.marker.release()
        await preview.value
        try expect(before.marker.visible == nil)
        try await before.until("the agent is cancelled") { await before.agent.cancelled == [first.id] }

        let after = Bench()
        let second = try await after.start()
        await after.agent.send(.preview(after.sample.proposal, .green))
        try expect(after.marker.visible == after.sample.button.frame)
        after.model.handle(.escape)
        try expect(after.marker.visible == nil)
        try expect(after.note?.kind == .stopped)
        try await after.until("the agent is cancelled") { await after.agent.cancelled == [second.id] }
        for bench in [before, after] {
            try expect(await bench.agent.signal?.isStopped == true)
            await bench.agent.end(.cancelled)
        }
    }
    await suite.check("The Return key that sent the command does not stop it") {
        let bench = Bench()
        bench.model.compose()
        try await bench.until("the field is ready") { bench.phase == .composing(ready: true) }
        // The key is seen globally before the field submits. Its event is handled afterwards.
        bench.model.interruptHandler()
        bench.model.submit("trykk Søk")
        bench.model.handle(.takeover)
        try await bench.until("the agent has received the command") { await bench.runs() == 1 }
        try await bench.settle()
        try expect(await bench.agent.signal?.isStopped == false)
        // The next one belongs to this run.
        bench.model.interruptHandler()
        bench.model.handle(.takeover)
        try expect(bench.note?.kind == .stopped)
        await bench.agent.end(.cancelled)
    }
    await suite.check("The talk key used as an ordinary key leaves no message") {
        let bench = Bench()
        try await bench.speak()
        bench.model.interruptHandler()
        bench.model.handle(.takeover)
        try expect(bench.phase == .hidden)
        bench.model.handle(.up)
        try await bench.settle()
        try expect(bench.phase == .hidden)
        try expect(await bench.runs() == 0)

        var timing = Bench.steady
        timing.tap = .milliseconds(40)
        let missing = Bench(timing: timing)
        missing.model.speechEntry = { .problem(ResultNote(.noModel)) }
        missing.model.handle(.down)
        missing.model.interruptHandler()
        missing.model.handle(.takeover)
        try await Task.sleep(for: .milliseconds(80))
        try expect(missing.surface.states.allSatisfy { $0.phase == .hidden })
        missing.model.handle(.down)
        try await missing.until("the explanation is shown while the key is held") { missing.note != nil }
        try expect(await missing.speech.starts == 0)
    }
    await suite.check("Late text after Esc starts nothing") {
        let bench = Bench()
        try await bench.speak()
        bench.model.handle(.up)
        bench.model.handle(.escape)
        await bench.speech.yield(.final("slett alt"))
        try await bench.until("the microphone is closed") { await bench.speech.cancels == 1 }
        try await bench.settle()
        try expect(await bench.runs() == 0)
    }
    await suite.check("Targets that cannot be shown are not pressed") {
        let bench = Bench()
        let command = try await bench.start()
        bench.marker.presents = false
        await bench.agent.send(.preview(bench.sample.proposal, .green))
        try expect(await bench.agent.signal?.isStopped == true)
        try expect(await bench.agent.cancelled == [command.id])
        await bench.agent.end(.cancelled)
        try await bench.until("the explanation is shown") { bench.note?.title == AppStrings.targetHidden }

        let scroll = Bench()
        try await scroll.start("rull ned")
        scroll.marker.presents = false
        let step = PlanStep(.scroll(.down, count: 3), expecting: .scrolled)
        await scroll.agent.send(.preview(PreparedAction(step: step, snapshot: scroll.sample.screen,
                                                        target: scroll.sample.button), .green))
        try expect(await scroll.agent.signal?.isStopped == false, "Scrolling has no target of its own to show")
        await scroll.agent.end(.cancelled)
    }
    await suite.check("Done is shown only after a confirmed result") {
        let bench = Bench()
        try await bench.start()
        await bench.agent.send(.preview(bench.sample.proposal, .green))
        await bench.agent.send(.phase(.executing))
        try expect(bench.model.overlay.steps.map(\.status) == [.active])
        try expect(!bench.surface.states.contains { if case .result = $0.phase { true } else { false } })
        await bench.agent.send(.verified(.confirmed))
        try expect(bench.model.overlay.steps.map(\.status) == [.confirmed])
        try expect(bench.note == nil)
        await bench.agent.end(.completed(steps: 1))
        try await bench.until("the result is shown") { bench.note?.kind == .done }

        // The agent says completed, but nothing was seen confirmed here.
        let unseen = Bench()
        try await unseen.start()
        await unseen.agent.send(.preview(unseen.sample.proposal, .green))
        await unseen.agent.end(.completed(steps: 1))
        try await unseen.until("the result is shown") { unseen.note != nil }
        try expect(unseen.note?.kind == .uncertain)
    }
    await suite.check("An uncertain result is shown as possibly done, also after stop and a new command") {
        var brief = Bench.steady
        brief.note = .milliseconds(10)
        let plain = Bench(timing: brief)
        try await plain.start()
        await plain.agent.end(.uncertain)
        try await plain.until("the result is shown") { plain.note?.kind == .uncertain }
        try await Task.sleep(for: .milliseconds(40))
        try expect(plain.note?.kind == .uncertain, "Must stay until the user closes it")
        plain.model.escape()
        try expect(plain.phase == .hidden)

        let stopped = Bench()
        try await stopped.start()
        stopped.model.handle(.escape)
        try expect(stopped.note?.kind == .stopped)
        await stopped.agent.end(.uncertain)
        try await stopped.until("the result is shown") { stopped.note?.kind == .uncertain }

        // A newer command has the panel. The warning stays through all of its states.
        let newer = Bench()
        try await newer.start()
        newer.model.compose()
        try await newer.until("the field is ready") { newer.phase == .composing(ready: true) }
        await newer.agent.end(.uncertain)
        try await newer.until("the notice is shown") { newer.model.overlay.hint == AppStrings.earlierUncertain }
        newer.model.submit("rull ned")
        try expect(newer.model.overlay.hint == AppStrings.earlierUncertain)
        try await newer.until("the next run has started") { await newer.runs() == 2 }
        await newer.agent.end(.failed(.noMatch))
        try await newer.until("the answer is shown") { newer.note != nil }
        try expect(newer.model.overlay.hint == AppStrings.earlierUncertain)

        // The newer session is already closed. The warning gets its own message.
        let closed = Bench()
        try await closed.start()
        closed.model.compose()
        closed.model.escape()
        try expect(closed.phase == .hidden)
        await closed.agent.end(.uncertain)
        try await closed.until("the result is shown") { closed.note?.kind == .uncertain }
    }
    await suite.check("The next run waits for the previous one, and gives up instead of running in parallel") {
        var timing = Bench.steady
        timing.handoff = .milliseconds(60)
        let bench = Bench(timing: timing)
        try await bench.start()
        try await bench.write("rull ned")
        try await bench.until("busy is shown") { bench.note?.title == ResultNote(.busy).title }
        try expect(await bench.runs() == 1)
        await bench.agent.end(.cancelled)
        try await bench.settle()
        try await bench.start("rull opp")
        try expect(await !bench.agent.overlapped)
        await bench.agent.end(.cancelled)
    }
    await suite.check("A missing language model is explained with the right cause") {
        let bench = Bench()
        bench.model.planningNote = { AppStrings.explanation(.disabled) }
        try await bench.start("rydd opp i dokumentet")
        await bench.agent.end(.ask(.noModel))
        try await bench.until("the answer is shown") { bench.note != nil }
        try expect(bench.note?.detail == AppStrings.explanation(.disabled))
        try expect(bench.note?.remedy == .rewrite)
        bench.model.follow(.rewrite)
        try expect(bench.model.draft.text == "rydd opp i dokumentet")
        bench.model.escape()
        try expect(bench.phase == .hidden)
    }
    await suite.check("The log gets only the times of release and finished text") {
        let bench = Bench()
        let command = try await bench.start("skriv hemmelig tekst")
        try await bench.until("the log is written") { await bench.store.entries().count == 2 }
        let entries = await bench.store.entries()
        try expect(entries.map(\.milestone) == [.release, .transcript])
        try expect(entries.allSatisfy { $0.runID == command.id && $0.step == 0 && $0.uptimeNS > 0 })
        let raw = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        try expect(!raw.contains("hemmelig") && !raw.contains(bench.sample.binding.bundleID))
        await bench.agent.end(.cancelled)
    }
    await suite.check("The message disappears by itself, but not for a newer session") {
        var timing = Bench.steady
        timing.stopped = .milliseconds(30)
        let bench = Bench(timing: timing)
        try await bench.start()
        bench.model.stop()
        await bench.agent.end(.cancelled)
        try await bench.until("the panel is gone") { bench.phase == .hidden }
        try await bench.start()
        try await Task.sleep(for: .milliseconds(60))
        try expect(bench.phase != .hidden)
        await bench.agent.end(.cancelled)
    }
    await suite.check("The whole run with a real coordinator") {
        for (accept, verification) in [(true, Verification.confirmed), (false, .confirmed), (true, .unknown)] {
            let sample = Sample(), input = FakeInput(), store = MemoryStore()
            let desktop = FakeAccessibility(screen: sample.screen, verification: verification)
            let agent = Coordinator(language: FakeLanguage(.look(sample.step), risk: .yellow), desktop: desktop,
                                    input: input, planner: FakePlanner([]), recipes: store, log: store)
            let bench = Bench(sample, agent: agent)
            try await bench.write("trykk Søk")
            try await bench.until("the card is shown") { bench.card != nil }
            try expect(await input.attempts.isEmpty)
            guard let card = bench.card else { throw FreeglideError.unavailable }
            if accept { try bench.approve(card.id) } else { bench.model.decline(card.id) }
            try await bench.until("the result is shown") { bench.note != nil }
            try expect(await input.attempts.count == (accept ? 1 : 0))
            let expected: ResultNote.Kind = !accept ? .stopped : verification == .confirmed ? .done : .uncertain
            try expect(bench.note?.kind == expected, "Got \(String(describing: bench.note))")
        }
    }
    await checkPreciseNotes(suite)
}

// MARK: The message names the real cause

@MainActor private func checkPreciseNotes(_ suite: CheckSuite) async {
    await suite.check("Too long speech and a missing microphone have their own explanations, not a too large task") {
        let long = Bench()
        try await long.speak()
        await long.speech.fail(.limitExceeded)
        try await long.until("the explanation is shown") { long.note != nil }
        try expect(long.note?.title == AppStrings.speechTooLong, "Got \(String(describing: long.note))")
        try expect(long.note?.title != AppStrings.problem(.limitExceeded).title)

        let deaf = Bench()
        try await deaf.speak()
        await deaf.speech.fail(.unsupported)
        try await deaf.until("the explanation is shown") { deaf.note != nil }
        try expect(deaf.note?.title == AppStrings.noMicrophone, "Got \(String(describing: deaf.note))")
        for bench in [long, deaf] { try expect(await bench.runs() == 0) }
    }
    await suite.check("«Hjelp» opens Help without controlling the window, «trykk Hjelp» does not") {
        let bench = Bench()
        var opened = 0
        bench.model.openHelp = { opened += 1 }
        for text in ["Hjelp", "hva kan du gjøre?", "Kva kan du gjere", "hjelp meg."] {
            try await bench.write(text)
            try await bench.until("Help is open") { bench.note?.title == AppStrings.helpOpened }
            bench.model.dismiss()
        }
        let runs = await bench.runs()
        try expect(opened == 4 && runs == 0)
        try await bench.start("trykk Hjelp")
        try expect(opened == 4)
        await bench.agent.end(.cancelled)
    }
    await suite.check("An unknown command points to Help, and unsupported does not blame the app") {
        let unsupported = AppStrings.problem(.unsupported)
        try expect(!unsupported.title.hasPrefix("Appen"), unsupported.title)
        try expect(unsupported.detail.contains("hjelp") && AppStrings.problem(.invalidCommand).detail.contains("hjelp"))
    }
}
