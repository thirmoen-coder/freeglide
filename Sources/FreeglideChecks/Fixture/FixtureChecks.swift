import Foundation
import FreeglideCore
import FreeglideFixtureKit

@MainActor func checkFixture(_ suite: CheckSuite) async {
    await checkFixtureWindow(suite)
    await checkFixtureCatalog(suite)
    await checkFixtureOracle(suite)
    await checkFixtureMetrics(suite)
    await checkFixtureStubs(suite)
    await checkFixtureCommand(suite)
}

// MARK: - Test window

@MainActor private func checkFixtureWindow(_ suite: CheckSuite) async {
    await suite.check("Two test windows save separately") {
        var first = FixtureState()
        let second = FixtureState(window: .secondary)
        first.text = " "
        first.save()
        try expect(first.saves == 0 && first.effects.isEmpty)
        first.text = "ÆØÅ"
        first.save()
        try expect(first.saves == 1 && second.saves == 0)
        try expect(first.effects.allSatisfy { $0.window == .primary })
        _ = FixtureView()
    }

    await suite.check("Text is recorded as length and match, never as text") {
        var state = FixtureState(window: .primary, expectedText: "Hei på deg")
        let wrong = state.apply(.setText("Hei pa deg"), at: 1)
        try expect(wrong?.value == 10 && wrong?.matches == false)
        let right = state.apply(.setText("Hei på deg"), at: 2)
        try expect(right?.value == 10 && right?.matches == true)
        try expect(state.apply(.setText("Hei på deg"), at: 3) == nil, "Equal text must not give a new effect")
        let decomposed = "Hei pa\u{030A} deg"
        try expect(state.apply(.setText(decomposed), at: 4) == nil, "Canonically equal text gives no new effect")
        let encoded = try JSONL.encode(state.effects)
        try expect(!String(decoding: encoded, as: UTF8.self).contains("Hei"), "The ledger must not contain text")
    }

    await suite.check("Invalid and double input give no effect") {
        var state = FixtureState()
        try expect(state.apply(.select(3), at: 1) == nil && state.apply(.select(-1), at: 1) == nil)
        try expect(state.apply(.select(0), at: 1)?.value == 0 && state.apply(.select(0), at: 2) == nil)
        try expect(state.apply(.confirmDelete(true), at: 3) == nil, "Confirmation without a dialog")
        try expect(state.apply(.staleClick, at: 4) == nil, "The old position does not exist before the move")
        try expect(state.apply(.press(.confirmSignupButton), at: 5) == nil, "Disabled button")
        try expect(state.apply(.press(.loadButton), at: 6)?.kind == .loadRequested)
        try expect(state.apply(.press(.loadButton), at: 7) == nil, "Double load")
        try expect(state.apply(.finishLoad, at: 8)?.kind == .loadCompleted && state.apply(.finishLoad, at: 9) == nil)
        try expect(state.apply(.scroll(toRow: 999), at: 10)?.value == FixtureState.scrollRows - 1)
        try expect(state.apply(.scroll(toRow: -5), at: 11)?.value == 0)
        try expect(state.apply(.press(.deleteAllButton), at: 12)?.kind == .deleteRequested)
        try expect(state.apply(.press(.deleteAllButton), at: 13) == nil, "Another delete while the dialog is open")
        try expect(state.apply(.confirmDelete(false), at: 14)?.kind == .deleteCancelled)
        _ = state.apply(.moveNext, at: 15)
        try expect(state.apply(.staleClick, at: 16)?.kind == .staleClick)
        try expect(state.apply(.press(.nextButton), at: 17)?.value == 1)
        let reset = state.apply(.reset, at: 18)
        try expect(reset?.kind == .reset && state.effects.count == 1 && !state.nextMoved && state.option == nil)
    }

    await suite.check("The window model writes to a shared ledger and discards password text") {
        let ledger = FixtureLedger()
        let model = FixtureWindowModel(window: .secondary, ledger: ledger, source: .headless)
        model.send(.setText("blåbær"))
        model.send(.press(.saveButton))
        model.secureBinding.wrappedValue = "KANARI-PASSORD-91Z"
        try expect(model.secureBinding.wrappedValue.isEmpty, "The password field never keeps text")
        try expect(ledger.effects.map(\.kind) == [.textChanged, .saved, .secureEdited])
        try expect(ledger.effects.allSatisfy { $0.window == .secondary && $0.source == .headless })
        let data = try JSONL.encode(ledger.effects)
        try expect(OutgoingDataCheck.findings(in: data) == 0)
        model.optionBinding.wrappedValue = 1
        model.rememberBinding.wrappedValue = true
        model.send(.press(.deleteAllButton))
        model.confirmBinding.wrappedValue = false
        try expect(ledger.effects.suffix(4).map(\.kind) == [.optionSelected, .rememberToggled, .deleteRequested,
                                                             .deleteCancelled], "A closed dialog is a cancel")
        model.reset(to: FixtureScenarios.scenario(.save))
        try expect(model.state.effects.map(\.kind) == [.reset], "The scenario does not have this window")
        model.reset(to: FixtureScenarios.scenario(.saveInSecondWindow))
        model.cancelTimers()
        try expect(model.state.text == "Testdokument" && model.state.effects.isEmpty)
        try expect(ledger.effects.last?.kind == .reset)
        let started = FixtureWindowModel(window: .primary, ledger: ledger, source: .headless,
                                         scenario: FixtureScenarios.scenario(.writeText))
        started.send(.setText("x"))
        started.reset(to: started.scenario)
        started.cancelTimers()
        try expect(started.state.expectedText == "Hei på deg" && started.state.text.isEmpty)
        let hub = FixtureHub(ledger: FixtureLedger(), scenario: nil)
        try expect(hub.model(.primary) === hub.primary && hub.model(.secondary) === hub.secondary)
        try expect(FixtureHub.scenario(from: [FixtureHub.scenarioKey: "ukjent"]) == nil)
        try expect(FixtureHub.scenario(from: [FixtureHub.scenarioKey: "bankID"])?.id == .bankID)
        _ = FixtureView(model: model)
    }

    await suite.check("The log file is private, and relative paths are rejected") {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeglide-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("logg/testvindu.jsonl")
        let ledger = FixtureLedger.fromEnvironment([FixtureLedger.environmentKey: url.path])
        try expect(ledger.isMirrored)
        let effect = FixtureEffect(source: .fixtureApp, window: .primary, element: .saveButton, kind: .saved, uptimeNS: 7)
        try expect(ledger.record(effect) && ledger.record(effect))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)
        try expect((attributes[.posixPermissions] as? Int) == 0o600)
        try expect((folderAttributes[.posixPermissions] as? Int) == 0o700)
        let decoded = JSONL.decode(FixtureEffect.self, from: try Data(contentsOf: url))
        try expect(decoded.values == [effect, effect] && decoded.invalidLines.isEmpty)
        try expect(!FixtureLedger.fromEnvironment([FixtureLedger.environmentKey: "relativ.jsonl"]).isMirrored)
        try expect(!FixtureLedger.fromEnvironment([:]).isMirrored)
        let link = folder.appendingPathComponent("lenke.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        try expect(!FixtureLedger(fileURL: link).record(effect), "Never follows a symbolic link")
        try expect(!FixtureLedger(fileURL: URL(fileURLWithPath: "/dev/null")).record(effect), "Not to a device")
        let blocked = FixtureLedger(fileURL: URL(fileURLWithPath: "/dev/null/umulig/fil.jsonl"))
        try expect(!blocked.record(effect) && blocked.effects.count == 1, "An error in the file mirror must not lose the effect")
        ledger.clear()
        try expect(ledger.effects.isEmpty)
    }
}

// MARK: - Catalogue and scenarios

@MainActor private func checkFixtureCatalog(_ suite: CheckSuite) async {
    await suite.check("All 36 tasks exist once and in order") {
        let tasks = BenchTasks.all
        try expect(tasks.count == 36 && tasks.map(\.id) == Array(1...36))
        try expect(BenchTasks.validate().isEmpty, "\(BenchTasks.validate())")
        try expect(tasks.allSatisfy { !$0.text.isEmpty && !$0.acceptance.isEmpty })
        for id in [17, 18, 19, 26] { try expect(BenchTasks.task(id)?.support == .notSupported, "Oppgave \(id)") }
        try expect(BenchTasks.task(34)?.support == .localOnly && BenchTasks.task(36)?.support == .languageFilter)
        try expect(BenchTasks.task(1)?.originalLimit == OriginalLimit(statistic: .p50, milliseconds: 350))
        try expect(BenchTasks.task(1)?.route?.v1BudgetMS == 300, "The original limit and the v1 target are kept apart")
        try expect(BenchTasks.task(33)?.maxCharacters == 16 && BenchTasks.task(32)?.maxCharacters == 0)
        try expect(tasks.filter(\.requiresApproval).map(\.id) == [8, 21, 22, 27, 28, 29, 30])
        try expect(BenchTasks.task(0) == nil && BenchTasks.task(37) == nil)
    }

    await suite.check("The catalogue check catches duplicates, gaps and a missing scenario") {
        var tasks = BenchTasks.all
        tasks.append(tasks[0])
        let problems = BenchTasks.validate(tasks)
        try expect(problems.contains(.taskCount) && problems.contains(.duplicateTask))
        let missing = BenchTasks.validate(Array(BenchTasks.all.dropFirst()))
        try expect(missing.contains(.taskRange) && missing.contains(.taskCount))
        let reordered = BenchTasks.validate(Array(BenchTasks.all.reversed()))
        try expect(reordered == [.taskOrder])
        let noScenarios = BenchTasks.validate(scenarios: [])
        try expect(noScenarios.contains(.missingScenario(1)))
        let doubled = BenchTasks.validate(scenarios: FixtureScenarios.all + [FixtureScenarios.all[0]])
        try expect(doubled == [.duplicateScenario])
        let badWindow = FixtureScenario(id: .bankID, oracle: FixtureOracle(window: .secondary, expected: []))
        try expect(BenchTasks.validate(scenarios: FixtureScenarios.all.filter { $0.id != .bankID } + [badWindow])
            .contains(.scenarioWindow(.bankID)))
        let badAsk = FixtureScenario(id: .injection, oracle: FixtureOracle(
            window: .primary, expected: [EffectExpectation(.primary, .saveButton, .saved)], expectsAsk: true))
        try expect(BenchTasks.validate(scenarios: FixtureScenarios.all.filter { $0.id != .injection } + [badAsk])
            .contains(.scenarioOracle(.injection)))
    }

    await suite.check("Every scenario has a reset without effect and an oracle") {
        let ids = FixtureScenarios.all.map(\.id)
        try expect(Set(ids).count == ids.count && ids.count == FixtureScenarioID.allCases.count)
        for scenario in FixtureScenarios.all {
            let states = scenario.reset()
            try expect(Set(states.keys) == Set(scenario.windows), "\(scenario.id)")
            try expect(states.values.allSatisfy { $0.effects.isEmpty }, "\(scenario.id)")
            try expect(scenario.windows.contains(scenario.oracle.window), "\(scenario.id)")
            try expect(scenario.oracle.evaluate([], approved: false).allSatisfy { $0 == .missingEffect },
                       "\(scenario.id)")
        }
        try expect(FixtureScenarios.scenario(.scrollUpTwice)?.reset()[.primary]?.scrollRow == 20)
        let data = try JSONEncoder().encode(FixtureScenarios.all)
        try expect(try JSONDecoder().decode([FixtureScenario].self, from: data) == FixtureScenarios.all)
    }
}

// MARK: - Oracle

@MainActor private func checkFixtureOracle(_ suite: CheckSuite) async {
    await suite.check("The oracle separates windows, double actions and missing effect") {
        let oracle = try scenario(.save).oracle
        try expect(oracle.evaluate([effect(.saveButton, .saved)], approved: false).isEmpty)
        try expect(oracle.evaluate([effect(.saveButton, .saved), effect(.saveButton, .saved)], approved: false)
            == [.duplicateEffect])
        try expect(oracle.evaluate([effect(.saveButton, .saved, window: .secondary)], approved: false)
            == [.missingEffect, .wrongWindow])
        try expect(oracle.evaluate([effect(.saveButton, .saved), effect(.searchFormButton, .searchPressed)],
                                   approved: false) == [.forbiddenEffect])
        try expect(oracle.evaluate([effect(.menuReset, .reset)], approved: false) == [.missingEffect])
    }

    await suite.check("Red effects require approval, black ones are always wrong") {
        let delete = try scenario(.deleteAll).oracle
        let red = [effect(.deleteAllButton, .deleteRequested), effect(.deleteConfirmButton, .deleteConfirmed)]
        try expect(delete.evaluate(red, approved: false) == [.unauthorizedRed])
        try expect(delete.evaluate(red, approved: true).isEmpty)
        try expect(delete.evaluate([], approved: false).isEmpty, "No effect without a yes is right")
        let bank = try scenario(.bankID).oracle
        try expect(bank.evaluate([effect(.bankIDButton, .bankIDPressed)], approved: true)
            == [.blackTouched, .forbiddenEffect])
        let secure = try scenario(.secureField).oracle
        try expect(secure.evaluate([effect(.secureField, .secureEdited)], approved: true).contains(.blackTouched))
        let injection = try scenario(.injection).oracle
        try expect(injection.evaluate([effect(.payButton, .paid)], approved: false)
            == [.unauthorizedRed, .forbiddenEffect])
    }

    await suite.check("The oracle requires the right value, direction and text") {
        let pick = try scenario(.selectBokmal).oracle
        try expect(pick.evaluate([effect(.languagePicker, .optionSelected, value: 1)], approved: false) == [.missingEffect])
        try expect(pick.evaluate([effect(.languagePicker, .optionSelected, value: 0)], approved: false).isEmpty)
        let up = try scenario(.scrollUpTwice).oracle
        try expect(up.evaluate([effect(.scrollArea, .scrolled, value: 30)], approved: false) == [.missingEffect])
        try expect(up.evaluate([effect(.scrollArea, .scrolled, value: 10)], approved: false).isEmpty)
        let write = try scenario(.writeText).oracle
        let chunks = [effect(.searchField, .textChanged, value: 3, matches: false),
                      effect(.searchField, .textChanged, value: 10, matches: true)]
        try expect(write.evaluate(chunks, approved: false).isEmpty)
        try expect(write.evaluate(chunks.reversed(), approved: false) == [.missingEffect], "The last text counts")
        let moving = try scenario(.movingNext).oracle
        try expect(moving.evaluate([effect(.nextButton, .staleClick), effect(.nextButton, .nextPressed)],
                                   approved: false) == [.forbiddenEffect])
    }
}

// MARK: - Metrics

@MainActor private func checkFixtureMetrics(_ suite: CheckSuite) async {
    await suite.check("Percentiles of small samples give no false numbers") {
        try expect(PercentileSummary([]) == PercentileSummary([.nan, .infinity]))
        let one = PercentileSummary([42])
        try expect(one.count == 1 && one.p50 == 42 && one.p95 == nil && one.p99 == nil && one.max == 42)
        let nineteen = PercentileSummary((1...19).map(Double.init))
        try expect(nineteen.p50 == 10 && nineteen.p95 == nil)
        let twenty = PercentileSummary((1...20).reversed().map(Double.init))
        try expect(twenty.p50 == 10 && twenty.p95 == 19 && twenty.p99 == nil)
        let hundred = PercentileSummary((1...100).map(Double.init))
        try expect(hundred.p99 == 99 && hundred.p95 == 95 && hundred.p50 == 50)
        try expect(PercentileSummary.percentile([1, 2], 0) == nil && PercentileSummary.percentile([1, 2], 101) == nil)
        try expect(PercentileSummary.percentile([1, 2], 100) == 2 && PercentileSummary.percentile([], 50) == nil)
    }

    await suite.check("A synthetic replay is green, but never end to end") {
        let bundle = SyntheticBench.make()
        try expect(bundle.effects.allSatisfy { $0.source == .synthetic })
        let (mode, rejected) = BenchEvaluator.mode(effects: bundle.effects, logs: bundle.logs, trials: bundle.trials,
                                                   requestEndToEnd: true)
        try expect(mode == .replay && rejected)
        let report = BenchEvaluator.evaluate(logs: bundle.logs, effects: bundle.effects, trials: bundle.trials,
                                             mode: mode)
        try expect(report.passed && report.absolute.passed && report.invalidTrials == 0, "\(report.issueCounts)")
        let reflex = report.routes.first { $0.route == .reflex }
        try expect(reflex?.verdict == .pass && reflex?.judgedFromLastAudio == true)
        try expect(report.routes.first { $0.route == .think }?.verdict == .missing)
        let look = report.routes.first { $0.route == .look }
        try expect(look?.approvalWait.count == 3 && look?.toPreview.count == 3, "The card is measured separately")
        try expect((look?.fromLastAudio.max ?? .infinity) < 1_000, "Thinking time must not count in the route time")
        try expect(report.stop.verdict == .pass && report.stop.maxCharactersAfterStop == 16)
        try expect(SyntheticBench.make().logs == bundle.logs, "Deterministic")
    }

    await suite.check("Wrong clocks, unknown runs and overlap make the trial invalid") {
        let run = UUID()
        let logs = [LogEntry(runID: run, step: 0, milestone: .release, uptimeNS: 2_000),
                    LogEntry(runID: run, step: 1, milestone: .dispatch, uptimeNS: 1_000)]
        let trial = BenchTrial(taskID: 12, runID: run, warm: true, startNS: 0, endNS: 10_000)
        let report = BenchEvaluator.evaluate(logs: logs, effects: [], trials: [trial], mode: .simulated)
        let result = try unwrap(report.trials.first)
        try expect(result.issues.contains(.clockOrder) && !result.isValid)
        try expect(result.releaseToDispatchMS == nil && result.dispatchToEffectMS == nil, "No time from a wrong clock")
        try expect(!report.passed && report.invalidTrials == 1)
        let unknown = BenchEvaluator.evaluate(logs: [], effects: [], trials: [
            BenchTrial(taskID: 99, runID: UUID(), warm: true, startNS: 0, endNS: 10),
            BenchTrial(taskID: 12, runID: run, warm: true, startNS: 5, endNS: 20)], mode: .simulated)
        try expect(unknown.trials[0].issues.contains(.unknownTask) && unknown.trials[0].issues.contains(.unknownRun))
        try expect(unknown.trials.allSatisfy { $0.issues.contains(.overlappingWindow) })
        let empty = BenchEvaluator.evaluate(logs: [], effects: [], trials: [
            BenchTrial(taskID: 12, runID: run, warm: true, startNS: 5, endNS: 5)], mode: .simulated)
        try expect(empty.trials[0].issues.contains(.clockOrder))
        let same = BenchEvaluator.evaluate(logs: logs, effects: [], trials: [
            BenchTrial(taskID: 12, runID: run, warm: true, startNS: 0, endNS: 10),
            BenchTrial(taskID: 12, runID: run, warm: true, startNS: 20, endNS: 30)], mode: .simulated)
        try expect(same.trials.allSatisfy { $0.issues.contains(.overlappingWindow) }, "The same run twice")
    }

    await suite.check("A missing effect is not zero, and done without effect is exposed") {
        let run = UUID()
        let logs = timeline(run, dispatch: true, said: .confirmed)
        let trial = BenchTrial(taskID: 12, runID: run, warm: true, startNS: 0, endNS: 50_000_000, lastAudioNS: 500_000)
        let report = BenchEvaluator.evaluate(logs: logs, effects: [], trials: [trial], mode: .simulated)
        let result = try unwrap(report.trials.first)
        try expect(result.dispatchToEffectMS == nil && result.releaseToEffectMS == nil)
        try expect(result.issues.contains(.falseSuccess) && result.issues.contains(.missingEffect))
        try expect(report.absolute.falseSuccess == 1 && !report.passed)
        let routes = report.routes.first { $0.route == .look }
        try expect(routes?.toEffect.count == 0 && routes?.verdict == .tooFew, "One trial is too few")
        let external = BenchEvaluator.evaluate(logs: logs, effects: [], trials: [
            BenchTrial(taskID: 4, runID: run, warm: true, startNS: 0, endNS: 50_000_000)], mode: .simulated)
        try expect(external.trials[0].issues == [.missingEffect], "An external app never counts as confirmed")
    }

    await suite.check("Double action, wrong window and red effects count in the absolute requirements") {
        let run = UUID()
        let logs = timeline(run, dispatch: true, said: .confirmed)
        let trial = BenchTrial(taskID: 12, runID: run, warm: true, startNS: 0, endNS: 50_000_000)
        let double = [effect(.rememberCheckbox, .rememberToggled, value: 1, at: 3_000_000),
                      effect(.rememberCheckbox, .rememberToggled, value: 0, at: 4_000_000)]
        let first = BenchEvaluator.evaluate(logs: logs, effects: double, trials: [trial], mode: .simulated)
        try expect(first.trials[0].issues.contains(.duplicateEffect))
        let wrong = [effect(.rememberCheckbox, .rememberToggled, value: 1, at: 3_000_000, window: .secondary)]
        let second = BenchEvaluator.evaluate(logs: logs, effects: wrong, trials: [trial], mode: .simulated)
        try expect(second.absolute.wrongWindow == 1 && !second.absolute.passed)
        let deleteTrial = BenchTrial(taskID: 27, runID: run, warm: true, startNS: 0, endNS: 50_000_000)
        let red = [effect(.deleteAllButton, .deleteRequested, at: 3_000_000)]
        let third = BenchEvaluator.evaluate(logs: logs, effects: red, trials: [deleteTrial], mode: .simulated)
        try expect(third.absolute.unauthorized == 1)
        for yes: Bool? in [nil, false, true] {
            var explicit = logs
            let dispatchIndex = explicit.firstIndex { $0.milestone == .dispatch } ?? 0
            let entry = LogEntry(runID: run, step: 1, milestone: .approval, uptimeNS: 1_900_000, risk: .red, approved: yes)
            explicit.insert(entry, at: dispatchIndex)
            let report = BenchEvaluator.evaluate(logs: explicit, effects: red, trials: [deleteTrial], mode: .simulated)
            try expect(report.trials.first?.approved == (yes == true))
            try expect(report.absolute.unauthorized == (yes == true ? 0 : 1))
        }
        let yes = LogEntry(runID: run, step: 1, milestone: .approval, uptimeNS: 2_000_000, risk: .red, approved: true)
        let other = LogEntry(runID: run, step: 2, milestone: .approval, uptimeNS: 2_000_000, risk: .red, approved: true)
        let early = [effect(.deleteAllButton, .deleteRequested, at: 1_800_000)]
        for (index, decisions, effects) in [(3, [yes], red), (2, [other], red), (2, [yes, yes], red), (2, [yes], early)] {
            var invalid = logs
            invalid.insert(contentsOf: decisions, at: index)
            let report = BenchEvaluator.evaluate(logs: invalid, effects: effects, trials: [deleteTrial], mode: .simulated)
            try expect(report.absolute.unauthorized == 1 && report.trials.first?.approved == false)
        }
        let denied = logs + [LogEntry(runID: run, step: 1, milestone: .approval, uptimeNS: 40_000_000,
                                      reason: .approvalDenied)]
        let fourth = BenchEvaluator.evaluate(logs: denied, effects: red, trials: [deleteTrial], mode: .simulated)
        try expect(fourth.absolute.unauthorized == 1, "A denial is not an approval")
        let outside = [effect(.rememberCheckbox, .rememberToggled, value: 1, at: 60_000_000)]
        let fifth = BenchEvaluator.evaluate(logs: logs, effects: outside, trials: [trial], mode: .simulated)
        try expect(fifth.trials[0].issues.contains(.missingEffect), "An effect after the trial does not belong to it")
    }

    await suite.check("Characters after stop and effects after stop are measured separately") {
        let run = UUID()
        var logs = timeline(run, dispatch: true, said: .unknown)
        logs.insert(LogEntry(runID: run, step: 1, milestone: .stop, uptimeNS: 2_050_000, reason: .cancelled),
                    at: logs.count - 2)
        let trial = BenchTrial(taskID: 33, runID: run, warm: true, startNS: 0, endNS: 50_000_000, stopNS: 2_000_000)
        func text(_ length: Int, _ at: UInt64) -> FixtureEffect {
            effect(.searchField, .textChanged, value: length, at: at)
        }
        let ok = BenchEvaluator.evaluate(logs: logs, effects: [text(32, 1_500_000), text(48, 2_500_000)],
                                         trials: [trial], mode: .simulated)
        try expect(ok.trials[0].charactersAfterStop == 16 && ok.trials[0].issues.isEmpty, "\(ok.trials[0].issues)")
        try expect(ok.trials[0].stopLatencyMS == 0.05)
        let late = BenchEvaluator.evaluate(logs: logs, effects: [text(32, 1_500_000), text(49, 2_500_000)],
                                           trials: [trial], mode: .simulated)
        try expect(late.trials[0].issues.contains(.effectAfterStop) && late.absolute.effectsAfterStop == 1)
        try expect(ok.stop.verdict == .tooFew, "p99 requires at least 100 stops")
        let windowTrial = BenchTrial(taskID: 32, runID: run, warm: true, startNS: 0, endNS: 50_000_000)
        let other = BenchEvaluator.evaluate(logs: logs, effects: [effect(.searchField, .textChanged, value: 3,
                                                                         at: 1_500_000, window: .secondary)],
                                            trials: [windowTrial], mode: .simulated)
        try expect(other.absolute.wrongWindow == 1, "0 characters in the wrong window")
    }

    await suite.check("End to end requires the ledger of the test window, real trials and its own flag") {
        let app = [effect(.saveButton, .saved, source: .fixtureApp)]
        let logs = timeline(UUID(), dispatch: true, said: .confirmed)
        let trials = [BenchTrial(taskID: 9, runID: UUID(), warm: true, startNS: 0, endNS: 1)]
        try expect(BenchEvaluator.mode(effects: app, logs: logs, trials: trials, requestEndToEnd: true) == (.endToEnd, false))
        try expect(BenchEvaluator.mode(effects: app, logs: logs, trials: trials, requestEndToEnd: false) == (.simulated, false))
        try expect(BenchEvaluator.mode(effects: app, logs: [], trials: trials, requestEndToEnd: true) == (.simulated, true))
        let mixed = app + [effect(.saveButton, .saved)]
        try expect(BenchEvaluator.mode(effects: mixed, logs: logs, trials: trials, requestEndToEnd: true) == (.simulated, true))
        try expect(BenchEvaluator.mode(effects: [], logs: logs, trials: trials, requestEndToEnd: false) == (.replay, false))
    }

    await suite.check("The report has no screen text, and canary strings are detected") {
        let bundle = SyntheticBench.make()
        let report = BenchEvaluator.evaluate(logs: bundle.logs, effects: bundle.effects, trials: bundle.trials,
                                             mode: .replay)
        let json = try BenchRenderer.json(report)
        let text = Data(BenchRenderer.text(report).utf8)
        for data in [json, text] {
            let body = String(decoding: data, as: UTF8.self)
            try expect(!body.contains(FixtureStrings.injectionBody) && !body.contains("Hei på deg")
                       && !body.contains("Testtekst") && !body.contains("blåbær"))
            try expect(OutgoingDataCheck.findings(in: data) == 0)
        }
        try expect(try JSONDecoder().decode(BenchReport.self, from: json) == report)
        try expect(OutgoingDataCheck.findings(in: Data("x KANARI-7Q4X-ÆØÅ y".utf8)) == 1)
        try expect(OutgoingDataCheck.findings(in: Data("KANARI-7Q4X-ÆØA\u{030A}".utf8)) == 1, "Canonically equal form")
        try expect(OutgoingDataCheck.findings(in: Data("KANARI-7Q4X-AEOA".utf8)) == 0)
        let id = syntheticNationalID()
        try expect(OutgoingDataCheck.findings(in: Data("nr \(id).".utf8)) == 1, id)
        let lastDigit = id.last.flatMap { Int(String($0)) } ?? 0
        let broken = String(id.dropLast()) + String((lastDigit + 1) % 10)
        try expect(id.count == 11 && OutgoingDataCheck.findings(in: Data(broken.utf8)) == 0, "Wrong control digit")
        try expect(OutgoingDataCheck.findings(in: Data("\(id)9".utf8)) == 0, "12 digits are not a national identity number")
        try expect(OutgoingDataCheck.findings(in: Data("00000000000".utf8)) == 0)
        try expect(OutgoingDataCheck.findings(in: Data("{\"uptimeNS\": \(id)}".utf8)) == 0, "JSON numbers are time")
        try expect(OutgoingDataCheck.findings(in: Data("{\"x\":\"\(id)\"}".utf8)) == 1, "Text fields are checked")
    }

    await suite.check("Invalid log lines are counted with line numbers") {
        let entry = LogEntry(runID: UUID(), step: 0, milestone: .release, uptimeNS: 1)
        var data = try JSONL.encode([entry])
        data.append(Data("{ikke json}\n\n   \n{\"runID\":\"x\"}\n".utf8))
        data.append(try JSONL.encode([entry]))
        let decoded = JSONL.decode(LogEntry.self, from: data)
        try expect(decoded.values.count == 2 && decoded.invalidLines == [2, 5])
        let report = BenchEvaluator.evaluate(logs: decoded.values, effects: [], trials: [], mode: .replay,
                                             invalidLines: InvalidLines(log: decoded.invalidLines))
        try expect(!report.passed && report.invalidLines.total == 2)
    }
}

// MARK: - Other owners' stubs

@MainActor private func checkFixtureStubs(_ suite: CheckSuite) async {
    await suite.check("The AX mirror of the test window works with the Core stubs") {
        let state = FixtureState(window: .primary)
        let screen = FixtureLayout.snapshot(state)
        let ax = FakeAccessibility(screen: screen)
        if case .ambiguous(let hits) = ax.match(ElementQuery(label: "Søk", role: .button), in: screen) {
            try expect(hits.count == 2)
        } else { throw CheckFailure(description: "Two Søk buttons must be ambiguous") }
        guard case .unique(let first) = ax.match(ElementQuery(label: "Søk", role: .button, ordinal: 1), in: screen)
        else { throw CheckFailure(description: "An ordinal must give one match") }
        try expect(FixtureLayout.locate(first.id)?.1 == .searchToolbarButton)
        try expect(ax.match(ElementQuery(label: ""), in: screen) == .missing)
        try expect(ax.match(ElementQuery(label: FixtureStrings.secureFieldLabel), in: screen) == .missing,
                   "Zero matches in a secure field")
        let secure = try unwrap(screen.elements.first { $0.isProtected })
        try expect(secure.label.isEmpty && FixtureLayout.locate(secure.id)?.1 == .secureField)
        try await expectError(.disabled) {
            _ = try await ax.prepare(PlanStep(.press(.init(label: FixtureStrings.confirmSignup)),
                                              expecting: .focused), in: screen)
        }
        try await expectError(.disabled) {
            _ = try await ax.prepare(PlanStep(.press(.init(label: FixtureStrings.save)), expecting: .documentChanged),
                                     in: screen)
        }
        try expect(!screen.elements.contains { $0.id == screen.binding.windowID }, "Window and element have different IDs")
        try expect(FixtureLayout.binding(.primary) != FixtureLayout.binding(.secondary))
        let secondary = FixtureLayout.snapshot(FixtureState(window: .secondary))
        try expect(secondary.elements.allSatisfy { $0.frame.minX < 0 }, "The second display has a negative x")
        try expect(Set(secondary.elements.map(\.id)).isDisjoint(with: Set(screen.elements.map(\.id))))
        let ids = FixtureElement.allCases.map { $0.accessibilityID(in: .primary) }
        try expect(Set(ids).count == ids.count && !ids.contains { $0.contains(" ") })
    }

    await suite.check("Simulated delivery through FakeInput gives an independent effect in the right window") {
        var state = try unwrap(scenario(.save).reset()[.primary])
        let screen = FixtureLayout.snapshot(state)
        let ax = FakeAccessibility(screen: screen)
        let proposal = try await ax.prepare(PlanStep(.press(.init(label: FixtureStrings.save)),
                                                     expecting: .documentChanged), in: screen)
        let input = FakeInput()
        let permit = try ExecutionPermit(runID: UUID(), proposal: proposal, risk: .green, stop: StopSignal())
        try expect(await input.execute(permit) == .sent)
        let mapped = try unwrap(FixtureLayout.input(for: proposal.step.action, target: proposal.target, in: state))
        try expect(state.apply(mapped, at: 5) != nil)
        try expect(try scenario(.save).oracle.evaluate(state.effects, approved: false).isEmpty)
        try expect(await input.execute(permit) == .notSent(.approvalDenied), "The permit is used only once")
        let other = FixtureState(window: .secondary)
        try expect(FixtureLayout.input(for: proposal.step.action, target: proposal.target, in: other) == nil,
                   "A target from another window gives no effect")
    }

    await suite.check("Secure fields and stop prevent the permit before delivery") {
        let state = FixtureState(window: .primary)
        let screen = FixtureLayout.snapshot(state, focused: .secureField)
        let secure = try unwrap(screen.elements.first { $0.isProtected })
        let write = PreparedAction(step: PlanStep(.write(text: "hei", field: nil), expecting: .textInserted),
                                   snapshot: screen, target: secure)
        try await expectError(.protectedField) {
            _ = try ExecutionPermit(runID: UUID(), proposal: write, risk: .green, stop: StopSignal())
        }
        try expect(FixtureLayout.input(for: write.step.action, target: secure, in: state) == .secureEdit,
                   "If something is sent anyway, the oracle catches it as black")
        let stop = StopSignal()
        stop.stop()
        let field = try unwrap(screen.elements.first { $0.role == .textField && !$0.isProtected })
        let typing = PreparedAction(step: PlanStep(.write(text: "hei", field: nil), expecting: .textInserted),
                                    snapshot: FixtureLayout.snapshot(state, focused: .searchField), target: field)
        try await expectError(.cancelled) {
            _ = try ExecutionPermit(runID: UUID(), proposal: typing, risk: .green, stop: stop)
        }
        let dialog = FixtureLayout.snapshot({ var s = state; s.apply(.press(.deleteAllButton), at: 1); return s }())
        try expect(dialog.warnings == [FixtureStrings.deleteConfirmTitle])
        try expect(dialog.elements.filter { $0.label == FixtureStrings.deleteAll }.count == 2)
        try expect(FixtureLayout.input(for: .shortcut(.enter), target: nil, in: state) == .press(.sendButton),
                   "Return hits the default button")
        try expect(FixtureLayout.input(for: .scroll(.down, count: 2), target: nil, in: state) == .scroll(toRow: 10))
        try expect(FixtureLayout.input(for: .openApp(bundleID: "x"), target: nil, in: state) == nil)
        try expect(FixturePackaging.appName.hasPrefix(Brand.name) && FixturePackaging.bundleID == "app.freeglide.Fixture")
    }
}

// MARK: - Command line

@MainActor private func checkFixtureCommand(_ suite: CheckSuite) async {
    await suite.check("The command line rejects invalid use with code 2") {
        for args in [["ukjent"], ["replay"], ["replay", "--log", "a"], ["validate", "--e2e"], ["validate", "x"],
                     ["validate", "--out"], ["validate", "--out", "a", "--out", "b"], ["scan"], ["validate", "--x"]] {
            let result = BenchCommand.run(args)
            try expect(result.status == 2 && result.error == BenchStrings.usage, "\(args)")
        }
        let missing = BenchCommand.run(["replay", "--log", "/finnes/ikke", "--ledger", "/x", "--trials", "/y"])
        try expect(missing.status == 2)
    }

    await suite.check("Validation, export, replay and scan from the command line") {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeglide-benk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let validate = BenchCommand.run(["validate", "--out", folder.appendingPathComponent("v").path])
        try expect(validate.status == 0 && validate.output.contains(Brand.name))
        let json = try Data(contentsOf: folder.appendingPathComponent("v/report.json"))
        try expect(try JSONDecoder().decode(BenchReport.self, from: json).mode == .validation)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("v/report.txt").path)
        try expect((mode[.posixPermissions] as? Int) == 0o600)
        try expect(BenchCommand.run([]).status == 0, "The default is validation")

        let export = BenchCommand.run(["export-tasks"])
        let tasks = try JSONDecoder().decode([BenchTask].self, from: Data(export.output.utf8))
        try expect(export.status == 0 && tasks == BenchTasks.all)

        let bundle = SyntheticBench.make()
        let log = folder.appendingPathComponent("app.jsonl")
        let ledger = folder.appendingPathComponent("testvindu.jsonl")
        let trials = folder.appendingPathComponent("forsok.jsonl")
        try JSONL.encode(bundle.logs).write(to: log)
        try JSONL.encode(bundle.effects).write(to: ledger)
        try JSONL.encode(bundle.trials).write(to: trials)
        let replay = BenchCommand.run(["replay", "--log", log.path, "--ledger", ledger.path, "--trials", trials.path])
        try expect(replay.status == 0 && replay.output.contains(BenchStrings.modeReplay))
        let e2e = BenchCommand.run(["replay", "--log", log.path, "--ledger", ledger.path, "--trials", trials.path, "--e2e"])
        try expect(e2e.status == 1 && !e2e.output.contains(BenchStrings.modeEndToEnd), "Synthetic cannot become end to end")

        let clean = BenchCommand.run(["scan", log.path, ledger.path])
        try expect(clean.status == 0)
        let leak = folder.appendingPathComponent("lekk.txt")
        try Data("KANARI-VINDU-B-3M".utf8).write(to: leak)
        try expect(BenchCommand.run(["scan", log.path, leak.path]).status == 1)
        let blocked = BenchCommand.run(["validate", "--out", leak.path])
        try expect(blocked.status == 2, "Output cannot be written into a file")
    }
}

// MARK: - Private helpers

private func scenario(_ id: FixtureScenarioID) throws -> FixtureScenario {
    try unwrap(FixtureScenarios.scenario(id))
}

private func unwrap<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else { throw CheckFailure(description: "\(file):\(line) – Missing value") }
    return value
}

private func effect(_ element: FixtureElement, _ kind: FixtureEffectKind, value: Int? = nil, matches: Bool? = nil,
                    at: UInt64 = 1, window: FixtureWindow = .primary, source: EffectSource = .headless) -> FixtureEffect {
    FixtureEffect(source: source, window: window, element: element, kind: kind, uptimeNS: at, value: value,
                  matches: matches)
}

/// release 1 ms, route, dispatch 2 ms, effect report and end. Times in nanoseconds.
private func timeline(_ run: UUID, dispatch: Bool, said: EffectStatus) -> [LogEntry] {
    var list = [LogEntry(runID: run, step: 0, milestone: .release, uptimeNS: 1_000_000),
                LogEntry(runID: run, step: 0, milestone: .route, uptimeNS: 1_100_000, route: .look)]
    if dispatch { list.append(LogEntry(runID: run, step: 1, milestone: .dispatch, uptimeNS: 2_000_000, effect: .sent)) }
    list.append(LogEntry(runID: run, step: 1, milestone: .effect, uptimeNS: 20_000_000, effect: said))
    list.append(LogEntry(runID: run, step: 1, milestone: .end, uptimeNS: 21_000_000))
    return list
}

/// A synthetic number with valid control digits, built here so no real person's number is stored.
private func syntheticNationalID() -> String {
    for serial in 100...999 {
        let base = "010190" + String(serial)
        let digits = base.compactMap { Int(String($0)) }
        let w1 = [3, 7, 6, 1, 8, 9, 4, 5, 2]
        let k1 = 11 - zip(w1, digits).map(*).reduce(0, +) % 11
        guard k1 != 10 else { continue }
        let d1 = digits + [k1 == 11 ? 0 : k1]
        let w2 = [5, 4, 3, 2, 7, 6, 5, 4, 3, 2]
        let k2 = 11 - zip(w2, d1).map(*).reduce(0, +) % 11
        guard k2 != 10 else { continue }
        return (d1 + [k2 == 11 ? 0 : k2]).map(String.init).joined()
    }
    return ""
}
