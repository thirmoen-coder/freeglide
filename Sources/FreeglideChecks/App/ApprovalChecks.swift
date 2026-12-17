import AppKit
import Foundation
import FreeglideCore
import FreeglideSpeech
import FreeglideUI

@MainActor func checkApproval(_ suite: CheckSuite) async {
    await suite.check("One answer per card, also on a double click") {
        let bench = Bench()
        let command = try await bench.start()
        let approval = bench.approval(run: command.id)
        await bench.agent.send(.preview(bench.sample.proposal, .yellow))
        await bench.agent.send(.approval(approval))
        try expect(bench.card?.id == approval.id)
        try expect(bench.model.overlay.steps.count == 1, "The card must not add a step")
        try expect(!bench.model.overlay.takesKeyboard, "A card with the keyboard would let Return answer")
        for _ in 0..<3 { try bench.approve(approval.id) }
        bench.model.decline(approval.id)
        try await bench.until("the answer is sent") { await !bench.agent.responses.isEmpty }
        try await bench.settle()
        try expect(await bench.agent.responses == [ApprovalResponse(id: approval.id, runID: command.id, accepted: true)])
        try expect(bench.marker.visible != nil, "The target must still be shown while the step runs")
        await bench.agent.send(.phase(.executing))
        try expect(bench.phase == .working(.executing))
        await bench.agent.end(.cancelled)
    }
    await suite.check("A wrong card and a foreign run cannot be approved") {
        let bench = Bench()
        let command = try await bench.start()
        // The envelope belongs to this run, but the card inside does not.
        let foreign = bench.approval(run: UUID())
        await bench.agent.send(.approval(foreign))
        try expect(bench.card == nil)
        try await bench.until("the foreign card is rejected") { await bench.agent.responses.count == 1 }
        try expect(await bench.agent.responses.first
            == ApprovalResponse(id: foreign.id, runID: foreign.runID, accepted: false))

        let approval = bench.approval(run: command.id), second = bench.approval(run: command.id)
        await bench.agent.send(.approval(approval))
        try bench.approve(UUID())
        bench.model.decline(UUID())
        try await bench.settle()
        try expect(await bench.agent.responses.count == 1)
        await bench.agent.send(.approval(second))
        try await bench.until("the second card is rejected") { await bench.agent.responses.count == 2 }
        try expect(await bench.agent.responses.last == ApprovalResponse(id: second.id, runID: command.id, accepted: false))
        try expect(bench.card?.id == approval.id)
        await bench.agent.end(.cancelled)
    }
    await suite.check("An expired card is rejected once and cannot be approved afterwards") {
        let bench = Bench()
        let command = try await bench.start()
        let late = bench.approval(run: command.id, expiresIn: .milliseconds(-1))
        await bench.agent.send(.approval(late))
        try expect(bench.card == nil)
        try await bench.until("the card is rejected") { await bench.agent.responses.count == 1 }

        let short = bench.approval(run: command.id, expiresIn: .milliseconds(80))
        await bench.agent.send(.approval(short))
        try await bench.until("the card has expired") { await bench.agent.responses.count == 2 }
        try bench.approve(short.id)
        try await bench.settle()
        let responses = await bench.agent.responses
        try expect(responses.count == 2 && responses.allSatisfy { !$0.accepted })
        try expect(bench.card == nil && bench.marker.visible == nil)
        await bench.agent.end(.failed(.approvalDenied))
        try await bench.until("the explanation is shown") { bench.note?.title == AppStrings.expired }
    }
    await suite.check("A click after the deadline does not count, even if the app hung when time ran out") {
        let bench = Bench()
        let command = try await bench.start()
        let approval = bench.approval(run: command.id, expiresIn: .milliseconds(300))
        await bench.agent.send(.approval(approval))
        try expect(bench.card != nil)
        // No suspension here, so the expiry timer cannot get in first.
        while approval.expiresAt > .now { usleep(1_000) }
        try bench.approve(approval.id)
        try await bench.until("the answer is sent") { await !bench.agent.responses.isEmpty }
        try expect(await bench.agent.responses == [ApprovalResponse(id: approval.id, runID: command.id, accepted: false)])
        await bench.agent.end(.cancelled)
    }
    await suite.check("Esc, no and a new run reject the card") {
        for way in 0..<3 {
            let bench = Bench()
            let command = try await bench.start()
            let screen = ScreenSnapshot(binding: bench.sample.binding, elements: [bench.sample.button],
                                        focusedID: bench.sample.button.id, warnings: ["Slette 3 filer?"])
            let red = bench.approval(PreparedAction(step: bench.sample.step, snapshot: screen,
                                                    target: bench.sample.button), run: command.id, risk: .yellow)
            await bench.agent.send(.approval(red))
            try expect(bench.card?.content.notices == ["Slette 3 filer?"])
            switch way {
            case 0: bench.model.handle(.escape)
            case 1: bench.model.decline(red.id)
            default: bench.model.compose()
            }
            try await bench.until("the answer is sent") { await !bench.agent.responses.isEmpty }
            try bench.approve(red.id)
            try await bench.settle()
            try expect(await bench.agent.responses == [ApprovalResponse(id: red.id, runID: command.id, accepted: false)])
            try expect(bench.card == nil)
            await bench.agent.end(.cancelled)
        }
    }
    await suite.check("A click already on its way before the card appeared does not count") {
        var timing = Bench.steady
        timing.arming = .seconds(60)
        let bench = Bench(timing: timing)
        let command = try await bench.start()
        let approval = bench.approval(run: command.id)
        await bench.agent.send(.approval(approval))
        try bench.approve(approval.id)
        try await bench.settle()
        try expect(await bench.agent.responses.isEmpty)
        try expect(bench.card?.id == approval.id)
        bench.model.escape()
        await bench.agent.end(.cancelled)
    }
    await suite.check("A card without complete grounds is rejected without asking") {
        let bench = Bench()
        let command = try await bench.start()
        let approval = bench.approval(run: command.id, risk: .red)
        await bench.agent.send(.approval(approval))
        try expect(bench.card == nil)
        try await bench.until("the card is rejected") { await bench.agent.responses.first?.accepted == false }
        await bench.agent.end(.failed(.approvalDenied))
        try await bench.until("the explanation is shown") { bench.note?.title == AppStrings.missingBasis }
    }
    await suite.check("The black level never gets a card") {
        let bench = Bench()
        let command = try await bench.start("logg inn med BankID")
        await bench.agent.send(.preview(bench.sample.proposal, .black))
        await bench.agent.send(.approval(bench.approval(run: command.id, risk: .black)))
        try expect(bench.card == nil && bench.marker.shown.isEmpty)
        await bench.agent.end(.failed(.restricted))
        try await bench.until("the block is shown") { bench.note?.kind == .blocked }
    }
    await suite.check("The card content is complete, or there is no card") {
        let sample = Sample(), run = UUID()
        func content(_ action: Action, _ effect: ExpectedEffect, _ item: ScreenElement?, risk: RiskLevel = .yellow,
                     warnings: [String] = [], restricted: Bool = false, app: String = "Mail") -> ApprovalContent? {
            let screen = ScreenSnapshot(binding: sample.binding, elements: item.map { [$0] } ?? [],
                                        focusedID: item?.id, warnings: warnings, isRestricted: restricted)
            let proposal = PreparedAction(step: PlanStep(action, expecting: effect), snapshot: screen, target: item)
            return ApprovalContent(Approval(runID: run, proposal: proposal, risk: risk, expiresAt: .now + .seconds(9)), app: app)
        }
        func item(_ label: String, _ role: ElementRole = .button, enabled: Bool = true, secret: Bool = false) -> ScreenElement {
            ScreenElement(role: role, label: label, frame: CGRect(x: 0, y: 0, width: 9, height: 9),
                          isEnabled: enabled, isProtected: secret)
        }
        func press(_ label: String) -> Action { .press(.init(label: label)) }

        let full = content(press("Send"), .activationObserved, item("Send"), risk: .red, warnings: ["Send", "Til: Kari"])
        try expect(full == nil, "Free notices are not proof of a recipient")
        let text = content(.write(text: "Hei\nKari", field: nil), .textInserted, item("Melding", .textArea))
        try expect(text?.text == "Hei⏎\nKari")
        let window = content(.shortcut(.closeWindow), .windowClosed, item("Brødtekst", .textArea))
        try expect(window?.title == "Lukke vinduet i Mail?")
        try expect(window?.target == "Vinduet foran i Mail", "The focused field is not what gets closed")

        try expect(content(press("Send"), .activationObserved, item("Send"), risk: .red) == nil, "Red without details")
        try expect(content(press("Slett"), .disappeared(.init(label: "Rapport")), item("Slett"), risk: .red) == nil)
        for level in [RiskLevel.green, .black] {
            try expect(content(press("Send"), .activationObserved, item("Send"), risk: level) == nil)
        }
        try expect(content(press("Søk"), .focused, item("Søk"), restricted: true) == nil)
        try expect(content(press("Søk"), .focused, item("Søk", enabled: false)) == nil)
        try expect(content(press("Søk"), .focused, item("Søk", secret: true)) == nil)
        try expect(content(press("Søk"), .focused, nil) == nil)
        try expect(content(press("Søk"), .focused, item("Søk"), app: " ") == nil)
        try expect(content(press("x"), .focused, item("\u{200B}\u{202E}")) == nil, "Invisible name")
        try expect(content(.shortcut(.enter), .activationObserved, item("")) == nil, "Return on an unknown target")
        try expect(content(press("x"), .focused, item(String(repeating: "a", count: 301))) == nil)
        try expect(content(.write(text: String(repeating: "a", count: 2_001), field: nil), .textInserted, item("F", .textArea)) == nil)
        try expect(content(press("Søk"), .focused, item("Søk"), warnings: (0..<13).map { "Varsel \($0)" }) == nil)
    }
    await suite.check("Hidden characters cannot change what you read") {
        try expect(SafeText.label("Av\u{202E}bryt\u{200B}\n  nå") == "Avbryt nå")
        try expect(SafeText.content("a\u{202E}b\tc") == "a[U+202E]b⇥ c")
        try expect(SafeText.label("👩‍👩‍👧 Familie") == "👩‍👩‍👧 Familie")
        try expect(AppStrings.quoted("Slett «Rapport»") == "Slett «Rapport»")
    }
    await suite.check("Only physical mouse clicks can approve") {
        try expect(PhysicalClick(sourcePIDs: [0, 0], markers: [0, 0]) != nil)
        try expect(PhysicalClick(sourcePIDs: [0, 812], markers: [0, 0]) == nil)
        try expect(PhysicalClick(sourcePIDs: [0, 0], markers: [InputMarker.synthetic, 0]) == nil)
        try expect(PhysicalClick(sourcePIDs: [0], markers: [0]) == nil)

        // Made, never posted. Our own events carry our PID, like those of any other program.
        func mouse(_ type: CGEventType) throws -> NSEvent {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left),
                  let value = NSEvent(cgEvent: event) else { throw FreeglideError.unavailable }
            return value
        }
        let down = try mouse(.leftMouseDown), up = try mouse(.leftMouseUp)
        try expect(PhysicalClick(down: down, up: up) == nil)
        try expect(PhysicalClick(down: up, up: down) == nil)

        var clicks = 0
        let view = ClickCatcherView(frame: CGRect(x: -5_000, y: -5_000, width: 10_000, height: 10_000))
        view.action = { _ in clicks += 1 }
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        view.mouseUp(with: up)
        try expect(!view.accessibilityPerformPress(), "An AX press must explain, not approve")
        try expect(clicks == 0)
        try expect(view.acceptsFirstMouse(for: nil) && !view.acceptsFirstResponder)
        try expect(!view.performKeyEquivalent(with: down))
        try expect(!OverlayWindow().canBecomeKey && !OverlayWindow().canBecomeMain)
    }
    await checkKeyboardApproval(suite)
}

// MARK: A safe way to answer without a mouse

@MainActor private func checkKeyboardApproval(_ suite: CheckSuite) async {
    await suite.check("Holding space can approve only once the card has the keyboard, and only for long enough") {
        var timing = Bench.steady
        timing.keyboard = .milliseconds(150)
        timing.hold = .milliseconds(300)
        let bench = Bench(timing: timing)
        let command = try await bench.start()
        let approval = bench.approval(run: command.id)
        await bench.agent.send(.approval(approval))
        guard let shown = bench.card else { throw CheckFailure(description: "The card is not shown") }
        try expect(!shown.keyboard && !bench.model.overlay.takesKeyboard, "The keyboard is not taken at once")
        // A hold made before the card had the keyboard is not an answer, even if long enough.
        if let early = Bench.hold(startedAt: .now - .seconds(2), for: .seconds(2)) {
            bench.model.approve(approval.id, with: early)
        }
        try await bench.settle()
        try expect(await bench.agent.responses.isEmpty)
        try await bench.until("the card has the keyboard") { bench.card?.keyboard == true }
        try expect(bench.model.overlay.takesKeyboard && bench.card?.hold == .milliseconds(300))
        try expect(bench.surface.spoken.contains(AppStrings.holdToApprove), "VoiceOver is told how")
        let start = ContinuousClock.now
        if let short = Bench.hold(startedAt: start, for: .milliseconds(120)) {
            bench.model.approve(approval.id, with: short)
        }
        try await bench.settle()
        try expect(await bench.agent.responses.isEmpty, "A short press is not a yes")
        guard let held = Bench.hold(startedAt: start, for: .milliseconds(320)) else {
            throw CheckFailure(description: "The hold was not measured")
        }
        bench.model.approve(UUID(), with: held)
        bench.model.approve(approval.id, with: held)
        bench.model.approve(approval.id, with: held)
        try await bench.until("the answer is sent") { await !bench.agent.responses.isEmpty }
        try await bench.settle()
        try expect(await bench.agent.responses == [ApprovalResponse(id: approval.id, runID: command.id, accepted: true)])
        try expect(!bench.model.overlay.takesKeyboard, "The keyboard is returned before the step runs")
        await bench.agent.end(.cancelled)
    }
    await suite.check("Only a held, physical space counts. Return, repeats, programs and VoiceOver do not approve") {
        let start = ContinuousClock.now
        func proof(key: UInt16 = PhysicalHold.key, pid: Int64 = 0, marker: Int64 = 0, repeated: Bool = false,
                   modified: Bool = false, stillDown: Bool = true) -> PhysicalHold? {
            var tracker = KeyHold()
            tracker.press(key: key, sourcePID: pid, marker: marker, repeated: repeated, modified: modified, at: start)
            return tracker.proof(now: start + .seconds(2), stillDown: stillDown)
        }
        try expect(proof() != nil && proof()?.held == .seconds(2))
        try expect(proof(key: 36) == nil, "Return")
        try expect(proof(key: 76) == nil, "Enter")
        try expect(proof(pid: 812) == nil, "Another program, such as remote control or Voice Control")
        try expect(proof(marker: InputMarker.synthetic) == nil, "Freeglide's own keys")
        try expect(proof(repeated: true) == nil, "A repeat cannot start a hold")
        try expect(proof(modified: true) == nil, "Command-space and other shortcuts")
        try expect(proof(stillDown: false) == nil, "The key must still be down")

        var tracker = KeyHold()
        tracker.press(key: PhysicalHold.key, sourcePID: 0, marker: 0, repeated: false, modified: false, at: start)
        tracker.press(key: PhysicalHold.key, sourcePID: 0, marker: 0, repeated: true, modified: false, at: start)
        try expect(tracker.isHolding, "A repeat of the same held key keeps the hold")
        tracker.press(key: 0, sourcePID: 0, marker: 0, repeated: false, modified: false, at: start)
        try expect(!tracker.isHolding, "Another key interrupts")
        tracker.press(key: PhysicalHold.key, sourcePID: 0, marker: 0, repeated: false, modified: false, at: start)
        tracker.release()
        try expect(tracker.proof(now: start + .seconds(2), stillDown: true) == nil, "Released key")

        // Real key events made by this process carry its PID, like those of any other program.
        func key(_ code: UInt16, down: Bool) throws -> NSEvent {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down),
                  let value = NSEvent(cgEvent: event) else { throw FreeglideError.unavailable }
            return value
        }
        var answers = 0
        let view = ClickCatcherView(frame: CGRect(x: 0, y: 0, width: 80, height: 30))
        view.action = { _ in answers += 1 }
        view.holdFor = .milliseconds(30)
        try expect(!view.acceptsFirstResponder, "No keyboard focus before the card is ready")
        view.keyDown(with: try key(PhysicalHold.key, down: true))
        view.keyboard = true
        try expect(view.acceptsFirstResponder)
        view.keyDown(with: try key(PhysicalHold.key, down: true))
        view.keyDown(with: try key(36, down: true))
        try await Task.sleep(for: .milliseconds(80))
        try expect(!view.performKeyEquivalent(with: try key(36, down: true)))
        try expect(!view.accessibilityPerformPress(), "An AX press moves focus and explains, but does not answer")
        try expect(answers == 0, "Synthetic keys approved the card")
    }
    await suite.check("The card tells the keyboard thread while it waits, and only then") {
        let bench = Bench()
        let wait = ApprovalWait()
        let services = AppServices(agent: bench.agent, desktop: bench.desktop, speech: bench.speech, hotkey: FakeSpeech(),
                                   planner: FakePlanner([]), permissions: bench.permissions, log: bench.store,
                                   recipes: bench.store)
        var shared = services
        shared.approvalWait = wait
        let surface = RecordingSurface()
        let model = SessionModel(services: shared, surface: surface, marker: bench.marker, announcer: surface,
                                 names: AppNames(running: { _ in "Testappen" }, installed: { _ in "Kalkulator" }),
                                 timing: Bench.steady, ownPID: 1)
        model.compose()
        try await bench.until("the field is ready") { model.overlay.phase == .composing(ready: true) }
        model.submit("trykk Søk")
        try await bench.until("the agent has the command") { await bench.agent.commands.count == 1 }
        guard let command = await bench.agent.commands.last else { throw FreeglideError.unavailable }
        try expect(!wait.isOpen)
        let approval = bench.approval(run: command.id)
        await bench.agent.send(.approval(approval))
        try expect(wait.isOpen, "The card is waiting")
        model.decline(approval.id)
        try expect(!wait.isOpen, "The answer is given")
        await bench.agent.end(.cancelled)
    }
}
