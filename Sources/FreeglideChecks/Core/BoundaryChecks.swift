import Foundation
import FreeglideCore

@MainActor func checkBoundaries(_ suite: CheckSuite) async {
    await suite.check("One card cannot issue two permits at the same time") {
        let s = Sample()
        let id = UUID()
        let card = Approval(runID: id, proposal: s.proposal, risk: .yellow, expiresAt: .now + .seconds(15))
        let reply = ApprovalResponse(id: card.id, runID: id, accepted: true)
        let wins = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    do {
                        _ = try ExecutionPermit(runID: id, proposal: card.proposal, risk: .yellow,
                                                stop: StopSignal(), approval: card, response: reply)
                        return 1
                    } catch { return 0 }
                }
            }
            var count = 0
            for await value in group { count += value }
            return count
        }
        try expect(wins == 1)
    }
    await suite.check("Stop after the last check revokes dispatch") {
        let permit = try ExecutionPermit(runID: UUID(), proposal: Sample().proposal, risk: .green, stop: StopSignal())
        try permit.claim()
        permit.stop.stop()
        permit.stop.stop()
        try await expectError(.cancelled) { try permit.beginDispatch() }
        try expect(permit.dispatchNS == nil)
    }
    await suite.check("Only app launch can lack an element") {
        let s = Sample()
        let empty = PreparedAction(step: s.step, snapshot: s.screen, target: nil)
        try await expectError(.noMatch) {
            _ = try ExecutionPermit(runID: UUID(), proposal: empty, risk: .green, stop: StopSignal())
        }
        let open = PlanStep(.openApp(bundleID: s.binding.bundleID), expecting: .frontmost(bundleID: s.binding.bundleID))
        let fake = FakeAccessibility(screen: s.screen)
        let prepared = try await fake.prepare(open, in: s.screen)
        try expect(prepared.target == nil)
        let permit = try ExecutionPermit(runID: UUID(), proposal: prepared, risk: .green, stop: StopSignal())
        try expect(await FakeInput().execute(permit) == .sent)
        try expect(permit.dispatchNS != nil)
    }
    await suite.check("Ambiguous button, number and blocked screen") {
        let s = Sample()
        let other = ScreenElement(role: .button, label: s.button.label, frame: .zero,
                                  isEnabled: false, isProtected: false)
        let screen = ScreenSnapshot(binding: s.binding, elements: [s.button, other])
        let fake = FakeAccessibility(screen: screen)
        try expect(fake.match(.init(label: "Søk"), in: screen) == .ambiguous(screen.elements))
        try expect(fake.match(.init(label: "Søk", ordinal: 2), in: screen) == .unique(other))
        try expect(fake.match(.init(label: "Søk", ordinal: Int.min), in: screen) == .missing)
        try expect(fake.match(.init(label: "Søk", role: .tab), in: screen) == .missing)
        try await expectError(.ambiguous) { _ = try await fake.prepare(s.step, in: screen) }
        let proposal = PreparedAction(step: s.step, snapshot: screen, target: other)
        try await expectError(.disabled) { try await fake.validate(proposal, at: nil) }
        try await expectError(.disabled) {
            _ = try ExecutionPermit(runID: UUID(), proposal: proposal, risk: .green, stop: StopSignal())
        }
        let restricted = ScreenSnapshot(binding: s.binding, elements: [s.button], isRestricted: true)
        let blocked = PreparedAction(step: s.step, snapshot: restricted, target: s.button)
        try await expectError(.restricted) {
            _ = try ExecutionPermit(runID: UUID(), proposal: blocked, risk: .green, stop: StopSignal())
        }
        let duplicate = ScreenSnapshot(binding: s.binding, elements: [s.button, s.button])
        let stale = PreparedAction(step: s.step, snapshot: duplicate, target: s.button)
        try await expectError(.staleTarget) {
            _ = try ExecutionPermit(runID: UUID(), proposal: stale, risk: .green, stop: StopSignal())
        }
    }
    await suite.check("Norwegian text must still be in the same field") {
        let s = Sample()
        let field = ScreenElement(role: .textField, label: "Søk", frame: s.button.frame,
                                  isEnabled: true, isProtected: false)
        let screen = ScreenSnapshot(binding: s.binding, elements: [field], focusedID: field.id)
        let fake = FakeAccessibility(screen: screen)
        let step = PlanStep(.write(text: "ÆØÅ, søk", field: nil), expecting: .textInserted)
        let proposal = try await fake.prepare(step, in: screen)
        _ = try ExecutionPermit(runID: UUID(), proposal: proposal, risk: .green, stop: StopSignal())
        try expect(await fake.verifyInsertion(proposal, prefix: "ÆØÅ") == .confirmed)
        try expect(await fake.verifyInsertion(proposal, prefix: "Søk") == .failed(.verificationFailed))
        let changed = ScreenSnapshot(binding: s.binding, elements: [field, s.button], focusedID: s.button.id)
        let stale = PreparedAction(step: step, snapshot: changed, target: field)
        try await expectError(.staleTarget) {
            _ = try ExecutionPermit(runID: UUID(), proposal: stale, risk: .green, stop: StopSignal())
        }
        let invalid = PlanStep(.write(text: "", field: nil), expecting: .textInserted)
        let empty = PreparedAction(step: invalid, snapshot: screen, target: field)
        try await expectError(.invalidCommand) {
            _ = try ExecutionPermit(runID: UUID(), proposal: empty, risk: .green, stop: StopSignal())
        }
    }
    await suite.check("A hang and missing AX support can be told apart without a click") {
        let s = Sample()
        let timeout = FakeAccessibility(screen: s.screen, failure: .timeout)
        try await expectError(.timeout) { _ = try await timeout.frontmost() }
        try await expectError(.timeout) { _ = try await timeout.snapshot(for: s.binding) }
        try await expectError(.timeout) { _ = try await timeout.prepare(s.step, in: s.screen) }
        try expect(await timeout.verify(s.proposal) == .unknown)
        let permit = try ExecutionPermit(runID: UUID(), proposal: s.proposal, risk: .green, stop: StopSignal())
        try permit.claim()
        try expect(await timeout.performNative(permit) == .result(.notSent(.timeout)))
        let unsupported = FakeAccessibility(screen: s.screen, pressResult: .unsupportedBeforeDispatch)
        try expect(await unsupported.performNative(permit) == .unsupportedBeforeDispatch)
        try expect(permit.dispatchNS == nil)
    }
    await suite.check("Routing and a cancelled planner need no system model") {
        let s = Sample()
        let language = FakeLanguage(.look(s.step), risk: .yellow)
        let command = s.command
        try expect(language.parse(command.text) == .look(s.step))
        try expect(language.risk(for: s.proposal, command: command.text) == .yellow)
        let planner = FakePlanner([.done])
        try expect(await planner.status() == .available)
        await planner.prewarm()
        let signal = StopSignal()
        signal.stop()
        let request = PlanRequest(command: command, snapshot: s.screen)
        try expect(await planner.next(request, stop: signal) == .ask(.cancelled))
        try expect(await planner.next(request, stop: StopSignal()) == .done)
    }
    await suite.check("Denied recording and a cancelled audio stream") {
        let denied = FakeSpeech(failure: .permissionDenied)
        try expect(await denied.status() == .modelMissing)
        try await expectError(.permissionDenied) { try await denied.prepare() }
        try await expectError(.permissionDenied) { try await denied.download { _ in } }
        try await expectError(.permissionDenied) { _ = try await denied.start() }
        try await expectError(.permissionDenied) { _ = try await denied.listen {} }
        let active = FakeSpeech()
        let downloaded = StopSignal()
        try await active.download { if $0 == .ready { downloaded.stop() } }
        try expect(downloaded.isStopped)
        try expect(await active.status() == .ready)
        let stream = try await active.start()
        await active.cancel()
        var updates: [TranscriptUpdate] = []
        for try await item in stream { updates.append(item) }
        try expect(updates == [.stopped])
        for permission in Permission.allCases {
            try expect(await FakePermissions(.granted).request(permission) == .granted)
            try expect(await FakePermissions().request(permission) == .denied)
        }
    }
}
