import Foundation
import FreeglideCore

@MainActor func checkCore(_ suite: CheckSuite) async {
    await checkBoundaries(suite)
    await suite.check("Protected fields never reveal their label") {
        let hidden = ScreenElement(role: .textField, label: "Hemmelig", frame: .zero,
                                   isEnabled: true, isProtected: true)
        try expect(hidden.label.isEmpty)
        let s = Sample()
        let target = PreparedAction(step: s.step, snapshot: s.screen, target: hidden)
        try await expectError(.protectedField) {
            _ = try ExecutionPermit(runID: s.command.id, proposal: target, risk: .green, stop: StopSignal())
        }
    }
    await suite.check("The card must apply to exactly the same proposal, level, session and deadline") {
        let s = Sample()
        let runID = UUID()
        let card = Approval(runID: runID, proposal: s.proposal, risk: .yellow, expiresAt: .now + .seconds(30))
        let answer = ApprovalResponse(id: card.id, runID: runID, accepted: true)
        func make(_ approval: Approval, _ response: ApprovalResponse?, risk: RiskLevel = .yellow,
                  proposal: PreparedAction? = nil) throws -> ExecutionPermit {
            try ExecutionPermit(runID: runID, proposal: proposal ?? s.proposal, risk: risk, stop: StopSignal(),
                                approval: approval, response: response)
        }
        try await expectError(.restricted) { _ = try make(card, answer, risk: .black) }
        try await expectError(.approvalDenied) { _ = try make(card, nil) }
        try await expectError(.approvalDenied) { _ = try make(card, answer, risk: .red) }
        try await expectError(.approvalDenied) { _ = try make(card, answer, proposal: Sample().proposal) }
        let expired = Approval(runID: runID, proposal: s.proposal, risk: .yellow, expiresAt: .now)
        let late = ApprovalResponse(id: expired.id, runID: runID, accepted: true)
        try await expectError(.approvalDenied) { _ = try make(expired, late) }
        try await expectError(.approvalDenied) { _ = try make(card, answer, risk: .green) }
        for bad in [ApprovalResponse(id: card.id, runID: runID, accepted: false),
                    ApprovalResponse(id: UUID(), runID: runID, accepted: true),
                    ApprovalResponse(id: card.id, runID: UUID(), accepted: true)] {
            try await expectError(.approvalDenied) { _ = try make(card, bad) }
        }
        let incomplete = Approval(runID: runID, proposal: s.proposal, risk: .red, expiresAt: .now + .seconds(15))
        try await expectError(.approvalDenied) {
            _ = try make(incomplete, ApprovalResponse(id: incomplete.id, runID: runID, accepted: true), risk: .red)
        }
        let permit = try make(card, answer)
        try await expectError(.approvalDenied) { _ = try make(card, answer) }
        try permit.claim()
        try await expectError(.approvalDenied) { try permit.claim() }
    }
    await suite.check("Only one concurrent attempt may use the permit") {
        let permit = try ExecutionPermit(runID: UUID(), proposal: Sample().proposal, risk: .green, stop: StopSignal())
        let count = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    do { try permit.claim(); return 1 } catch { return 0 }
                }
            }
            var total = 0
            for await n in group { total += n }
            return total
        }
        try expect(count == 1)
    }
    await suite.check("An unknown AX effect never gives an extra delivery") {
        let s = Sample()
        let result = ActionResult.uncertain(axCode: -25204)
        let desktop = FakeAccessibility(screen: s.screen, pressResult: .result(result), verification: .unknown)
        let stop = StopSignal()
        let native = try ExecutionPermit(runID: UUID(), proposal: s.proposal, risk: .green, stop: stop)
        try await expectError(.approvalDenied) { try native.beginDispatch() }
        try native.claim()
        try expect(native.dispatchNS == nil)
        try expect(await desktop.performNative(native) == .result(result))
        try expect(native.dispatchNS != nil)
        try await expectError(.approvalDenied) { try native.beginDispatch() }
        try expect(await desktop.verify(s.proposal) == .unknown)
        let input = FakeInput(result: result)
        let permit = try ExecutionPermit(runID: UUID(), proposal: s.proposal, risk: .green, stop: stop)
        try expect(await input.execute(permit) == result)
        try expect(await input.execute(permit) == .notSent(.approvalDenied))
        try expect(await input.attempts == [s.proposal])
        stop.stop()
        try await expectError(.cancelled) {
            _ = try ExecutionPermit(runID: UUID(), proposal: s.proposal, risk: .green, stop: stop)
        }
    }
    await suite.check("Recipes and activity log are kept apart") {
        let s = Sample()
        let store = MemoryStore()
        let recipe = Recipe(name: "Søk", bundleID: s.binding.bundleID, steps: [s.step])
        let data = try JSONEncoder().encode(recipe)
        try expect(try JSONDecoder().decode(Recipe.self, from: data) == recipe)
        await store.save(recipe)
        await store.save(recipe)
        let entry = LogEntry(runID: UUID(), step: 1, milestone: .dispatch, uptimeNS: 42,
                             route: .look, risk: .yellow)
        await store.append(entry)
        try expect(await store.entries() == [entry])
        try expect(!String(decoding: try JSONEncoder().encode(entry), as: UTF8.self).contains("Søk"))
        await store.clear()
        try expect(await store.entries().isEmpty)
        try expect(await store.list() == [recipe])
        await store.remove(id: recipe.id)
        try expect(await store.list().isEmpty)
    }
}
