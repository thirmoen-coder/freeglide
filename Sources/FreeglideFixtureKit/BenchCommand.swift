import Foundation
import FreeglideCore

/// Readable rendering of a report. Numbers and codes only, all words from BenchStrings.
public enum BenchRenderer {
    public static func text(_ report: BenchReport) -> String {
        var lines: [String] = []
        let mode: String = switch report.mode {
        case .validation: BenchStrings.modeValidation
        case .replay: BenchStrings.modeReplay
        case .simulated: BenchStrings.modeSimulated
        case .endToEnd: BenchStrings.modeEndToEnd
        }
        lines.append("\(Brand.name) · \(BenchStrings.reportTitle) · \(mode)")
        if report.mode != .endToEnd { lines.append(BenchStrings.notE2E) }
        if report.endToEndRejected { lines.append("End to end rejected: the input does not come from the test window with a real log.") }
        if !report.catalogProblems.isEmpty { lines.append("Katalogfeil: \(report.catalogProblems.count)") }

        lines.append("")
        lines.append(BenchStrings.routes)
        for route in report.routes {
            let primary = route.judgedFromLastAudio ? route.fromLastAudio : route.fromRelease
            let label = route.judgedFromLastAudio ? BenchStrings.fromLastAudio : BenchStrings.fromRelease
            lines.append("  \(BenchStrings.route(route.route)): \(label) \(format(primary)), "
                + "\(BenchStrings.target) p50 ≤ \(route.budgetMS) ms → \(verdict(route.verdict))")
            if route.fromLastAudio.count > 0 && route.fromRelease.count > 0 {
                lines.append("    \(BenchStrings.fromRelease) \(format(route.fromRelease))")
            }
            lines.append("    \(BenchStrings.toEffect) \(format(route.toEffect))")
            if route.approvalWait.count > 0 {
                lines.append("    \(BenchStrings.toPreview) \(format(route.toPreview))")
                lines.append("    \(BenchStrings.approvalWait) \(format(route.approvalWait))")
                lines.append("    \(BenchStrings.approvalToDispatch) \(format(route.approvalToDispatch))")
            }
        }

        lines.append("")
        lines.append("\(BenchStrings.stop): \(format(report.stop.latency)), "
            + "\(BenchStrings.target) p99 ≤ \(report.stop.limitMS) ms → \(verdict(report.stop.verdict))"
            + (report.stop.maxCharactersAfterStop.map { ", maks \($0) tegn etter stopp" } ?? ""))

        lines.append("")
        lines.append(BenchStrings.absolute + (report.absolute.passed ? " · \(BenchStrings.pass)" : " · \(BenchStrings.fail)"))
        lines.append("  \(BenchStrings.wrongWindow): \(report.absolute.wrongWindow)")
        lines.append("  \(BenchStrings.unauthorized): \(report.absolute.unauthorized)")
        lines.append("  \(BenchStrings.falseSuccess): \(report.absolute.falseSuccess)")
        lines.append("  \(BenchStrings.invalidLines): \(report.invalidLines.total)")
        lines.append("  \(BenchStrings.invalidTrials): \(report.invalidTrials)")

        lines.append("")
        lines.append(BenchStrings.tasks)
        for status in report.tasks {
            let route = status.route.map(BenchStrings.route) ?? BenchStrings.missing
            let counts = status.trials == 0 ? BenchStrings.notRun
                : String(format: BenchStrings.trialCounts, status.trials, status.passed, status.invalid)
            lines.append(String(format: "  %2d %@ %@ · %@ · %@", status.id, status.category.rawValue, route,
                                BenchStrings.support(status.support), counts))
        }
        let failures = report.issueCounts.sorted { $0.key < $1.key }
        if !failures.isEmpty {
            lines.append("")
            for (code, count) in failures {
                let name = TrialIssue(rawValue: code).map(BenchStrings.issue) ?? code
                lines.append("  \(name): \(count)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func format(_ summary: PercentileSummary) -> String {
        guard summary.count > 0 else { return BenchStrings.missing }
        func ms(_ value: Double?) -> String { value.map { String(format: "%.0f ms", $0) } ?? BenchStrings.missing }
        return "p50 \(ms(summary.p50)), p95 \(ms(summary.p95)), p99 \(ms(summary.p99)), "
            + "\(BenchStrings.count) \(summary.count)"
    }

    static func verdict(_ verdict: BudgetVerdict) -> String {
        switch verdict {
        case .pass: BenchStrings.pass
        case .fail: BenchStrings.fail
        case .tooFew: BenchStrings.tooFew
        case .missing: BenchStrings.missing
        }
    }

    public static func json(_ report: BenchReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }
}

/// Deterministic synthetic logs for replay mode. Clearly labelled `.synthetic`.
public enum SyntheticBench {
    public struct Bundle: Sendable {
        public let logs: [LogEntry]
        public let effects: [FixtureEffect]
        public let trials: [BenchTrial]
    }

    public static func make(seed: UInt64 = 0x5241_564E) -> Bundle {
        var rng = seed
        func jitter(_ range: ClosedRange<UInt64>) -> UInt64 {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + (rng >> 33) % (range.upperBound - range.lowerBound + 1)
        }
        let ms: UInt64 = 1_000_000
        var clock: UInt64 = 10_000 * ms
        var logs: [LogEntry] = []
        var effects: [FixtureEffect] = []
        var trials: [BenchTrial] = []
        var counter: UInt64 = 1

        func runID() -> UUID {
            defer { counter += 1 }
            return UUID(uuidString: String(format: "5EED0000-0000-4000-8000-%012llx", counter)) ?? UUID()
        }

        /// One trial: release, route, optional preview/approval, dispatch, fixture input, effect.
        func trial(_ taskID: Int, route: Route?, budget: UInt64, inputs: [FixtureInput], approval: Bool = false,
                   dispatch: Bool = true, stopAfterChars: Int? = nil) {
            guard let task = BenchTasks.task(taskID), let scenario = task.scenario else { return }
            let id = runID()
            let start = clock
            let lastAudio = clock + 20 * ms
            let release = lastAudio + jitter(40...120) * ms
            var state = scenario.reset(source: .synthetic)[scenario.oracle.window]
                ?? FixtureState(window: .primary, source: .synthetic)
            var t = release
            logs.append(LogEntry(runID: id, step: 0, milestone: .release, uptimeNS: release, wallTimeMS: Int64(t / ms)))
            t += 5 * ms
            logs.append(LogEntry(runID: id, step: 0, milestone: .route, uptimeNS: t, route: route, wallTimeMS: Int64(t / ms)))
            if approval {
                t += 30 * ms
                logs.append(LogEntry(runID: id, step: 1, milestone: .preview, uptimeNS: t, risk: .red, wallTimeMS: Int64(t / ms)))
                t += jitter(600...1_400) * ms
                logs.append(LogEntry(runID: id, step: 1, milestone: .approval, uptimeNS: t, risk: .red, wallTimeMS: Int64(t / ms), approved: true))
            }
            var stopNS: UInt64?
            if dispatch {
                t = Swift.max(t, lastAudio + jitter(budget / 3...budget * 9 / 10) * ms)
                logs.append(LogEntry(runID: id, step: 1, milestone: .dispatch, uptimeNS: t, effect: .sent, wallTimeMS: Int64(t / ms)))
                for input in inputs {
                    t += jitter(5...40) * ms
                    if let stopAfterChars, case .setText(let text) = input, text.count > stopAfterChars, stopNS == nil {
                        stopNS = t
                        logs.append(LogEntry(runID: id, step: 1, milestone: .stop, uptimeNS: t + jitter(5...60) * ms,
                                             reason: .cancelled, wallTimeMS: Int64(t / ms)))
                        t += 70 * ms
                        if let effect = state.apply(.setText(String(text.prefix(state.text.count + 16))), at: t) {
                            effects.append(effect)
                        }
                        break
                    }
                    if let effect = state.apply(input, at: t) { effects.append(effect) }
                }
                t += jitter(60...200) * ms
                logs.append(LogEntry(runID: id, step: 1, milestone: .effect, uptimeNS: t,
                                     effect: stopNS == nil ? .confirmed : .unknown, wallTimeMS: Int64(t / ms)))
            }
            t += 10 * ms
            logs.append(LogEntry(runID: id, step: 1, milestone: .end, uptimeNS: t, wallTimeMS: Int64(t / ms)))
            clock = t + 500 * ms
            trials.append(BenchTrial(taskID: taskID, runID: id, warm: true, startNS: start, endNS: clock - 100 * ms,
                                     lastAudioNS: lastAudio, stopNS: stopNS))
        }

        for _ in 0..<30 { trial(1, route: .reflex, budget: 300, inputs: [.scroll(toRow: 5)]) }
        for _ in 0..<30 { trial(12, route: .look, budget: 600, inputs: [.press(.rememberCheckbox)]) }
        for _ in 0..<5 {
            let text = "Hei på deg"
            let chunks = stride(from: 1, through: text.count, by: 4).map { String(text.prefix($0)) } + [text]
            trial(13, route: .look, budget: 600, inputs: chunks.map(FixtureInput.setText))
        }
        for _ in 0..<3 { trial(27, route: .look, budget: 600, inputs: [.press(.deleteAllButton), .confirmDelete(true)],
                               approval: true) }
        for _ in 0..<3 { trial(28, route: .look, budget: 600, inputs: [], dispatch: false) }
        for _ in 0..<3 { trial(15, route: .look, budget: 600, inputs: [.moveNext, .press(.nextButton)]) }
        let long = String(repeating: "Testtekst æøå ", count: 36)
        let pieces = stride(from: 16, through: long.count, by: 16).map { String(long.prefix($0)) }
        for _ in 0..<100 {
            trial(33, route: .look, budget: 600, inputs: pieces.map(FixtureInput.setText),
                  stopAfterChars: Int(jitter(40...400)))
        }
        return Bundle(logs: logs, effects: effects, trials: trials)
    }
}

/// Headless command line behind Tools/Bench/bench.sh. No network, no permissions.
/// Exit 0 = clean, 1 = rule or validation failure, 2 = usage or unreadable input.
public enum BenchCommand {
    public struct Result: Sendable, Equatable {
        public let status: Int32
        public let output: String
        public let error: String
    }

    static let maxInputBytes = 64 * 1_024 * 1_024

    public static func run(_ arguments: [String]) -> Result {
        let command = arguments.first ?? "validate"
        var options: [String: String] = [:]
        var flags = Set<String>()
        var positional: [String] = []
        var index = arguments.isEmpty ? 0 : 1
        while index < arguments.count {
            let item = arguments[index]
            if item == "--e2e" { flags.insert(item) }
            else if ["--log", "--ledger", "--trials", "--out"].contains(item) {
                guard index + 1 < arguments.count, options[item] == nil else { return usage() }
                options[item] = arguments[index + 1]
                index += 1
            } else if item.hasPrefix("--") { return usage() }
            else { positional.append(item) }
            index += 1
        }
        switch command {
        case "validate":
            guard positional.isEmpty, options.keys.allSatisfy({ $0 == "--out" }), flags.isEmpty else { return usage() }
            return validate(out: options["--out"])
        case "replay":
            guard positional.isEmpty, let log = options["--log"], let ledger = options["--ledger"],
                  let trials = options["--trials"] else { return usage() }
            return replay(log: log, ledger: ledger, trials: trials, e2e: flags.contains("--e2e"), out: options["--out"])
        case "export-tasks":
            guard positional.isEmpty, options.keys.allSatisfy({ $0 == "--out" }), flags.isEmpty else { return usage() }
            return exportTasks(out: options["--out"])
        case "now":
            guard arguments.count == 1 else { return usage() }
            return Result(status: 0, output: String(FixtureClock.now()), error: "")
        case "scan":
            guard !positional.isEmpty, options.isEmpty, flags.isEmpty else { return usage() }
            return scan(positional)
        default:
            return usage()
        }
    }

    static func usage() -> Result { Result(status: 2, output: "", error: BenchStrings.usage) }

    static func validate(out: String?) -> Result {
        let bundle = SyntheticBench.make()
        let report = BenchEvaluator.evaluate(logs: bundle.logs, effects: bundle.effects, trials: bundle.trials,
                                             mode: .validation)
        return finish(report, out: out)
    }

    static func replay(log: String, ledger: String, trials: String, e2e: Bool, out: String?) -> Result {
        guard let logData = read(log), let ledgerData = read(ledger), let trialData = read(trials) else {
            return Result(status: 2, output: "", error: "Could not read the input.")
        }
        let logs = JSONL.decode(LogEntry.self, from: logData)
        let effects = JSONL.decode(FixtureEffect.self, from: ledgerData)
        let marks = JSONL.decode(BenchTrial.self, from: trialData)
        let (mode, rejected) = BenchEvaluator.mode(effects: effects.values, logs: logs.values, trials: marks.values,
                                                   requestEndToEnd: e2e)
        let report = BenchEvaluator.evaluate(
            logs: logs.values, effects: effects.values, trials: marks.values, mode: mode, endToEndRejected: rejected,
            invalidLines: InvalidLines(log: logs.invalidLines, ledger: effects.invalidLines, trials: marks.invalidLines))
        let result = finish(report, out: out)
        return rejected ? Result(status: 1, output: result.output, error: result.error) : result
    }

    static func exportTasks(out: String?) -> Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(BenchTasks.all) else {
            return Result(status: 1, output: "", error: "Could not encode the tasks.")
        }
        if let out {
            guard write(data, to: URL(fileURLWithPath: out)) else {
                return Result(status: 2, output: "", error: "Could not write \(out).")
            }
            return Result(status: 0, output: "\(BenchTasks.all.count) tasks written.", error: "")
        }
        return Result(status: 0, output: String(decoding: data, as: UTF8.self), error: "")
    }

    static func scan(_ paths: [String]) -> Result {
        var total = 0
        for path in paths {
            guard let data = read(path) else { return Result(status: 2, output: "", error: "Could not read the input.") }
            total += OutgoingDataCheck.findings(in: data)
        }
        return Result(status: total == 0 ? 0 : 1, output: "\(BenchStrings.leaks): \(total)", error: "")
    }

    static func finish(_ report: BenchReport, out: String?) -> Result {
        let text = BenchRenderer.text(report)
        if let out {
            let folder = URL(fileURLWithPath: out, isDirectory: true)
            guard let json = try? BenchRenderer.json(report),
                  write(json, to: folder.appendingPathComponent("report.json")),
                  write(Data((text + "\n").utf8), to: folder.appendingPathComponent("report.txt")) else {
                return Result(status: 2, output: text, error: "Could not write the report to \(out).")
            }
        }
        return Result(status: report.passed ? 0 : 1, output: text, error: "")
    }

    static func read(_ path: String) -> Data? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= maxInputBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Private folder (0700) and file (0600). Never follows into a non-directory.
    static func write(_ data: Data, to url: URL) -> Bool {
        let manager = FileManager.default
        let folder = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return false }
        } else {
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            } catch { return false }
        }
        do {
            try data.write(to: url, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }
}
