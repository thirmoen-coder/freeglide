import Dispatch
import Foundation
import FoundationModels
import FreeglideCore
import FreeglideThink
import Synchronization

/// Opt-in local measurement. No model outputs, user text or identifiers are logged.
private final class Probe: PlanningModel {
    struct Timing {
        var start: UInt64 = 0
        var stream: UInt64 = 0
        var first: UInt64?
        var end: UInt64 = 0
        var returned: UInt64 = 0
        var checked: UInt64 = 0
        var screen = 0
        var total = 0
    }

    let times = Mutex(Timing())
    private let device = DeviceModel()
    func availability() async -> SystemLanguageModel.Availability { await device.availability() }
    func supportsNorwegian() async -> Bool { await device.supportsNorwegian() }
    func prewarm() async { await device.prewarm() }

    func usage(for input: ModelInput) async throws -> InputUsage {
        let count = try await device.usage(for: input)
        times.withLock { $0.screen = count.screen; $0.total = count.total }
        return count
    }

    func generate(_ input: ModelInput, receive: @Sendable (GeneratedContent) throws -> Void) async throws {
        times.withLock { $0.stream = now() }
        try await device.generate(input) { snapshot in
            if case .structure(_, let keys) = snapshot.kind, !keys.isEmpty {
                times.withLock { if $0.first == nil { $0.first = now() } }
            }
            try receive(snapshot)
        }
        times.withLock { $0.end = now() }
    }
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private func report(_ runs: [Probe.Timing], label: String, attempts: Int) {
    print("  \(label) · \(runs.count)/\(attempts) correct")
    guard let first = runs.first else { return }
    print("  AX \(first.screen), input with margin \(first.total)")
    func metric(_ label: String, _ delta: (Probe.Timing) -> UInt64?) {
        let values = runs.compactMap(delta).map { Double($0) / 1_000_000 }.sorted()
        guard !values.isEmpty else { return }
        func percentile(_ fraction: Double) -> Double { values[Int(ceil(Double(values.count) * fraction)) - 1] }
        print("  \(label) n=\(values.count) " + String(format: "p50 %.2f p90 %.2f p95 %.2f ms",
                                                     percentile(0.5), percentile(0.9), percentile(0.95)))
    }
    metric("Klargjøring") { $0.stream - $0.start }
    metric("Første felt fra strømstart") { run in run.first.map { $0 - run.stream } }
    metric("Strøm fullført") { $0.end - $0.stream }
    metric("Etterkontroll i Tenk") { $0.returned - $0.end }
    metric("Komplett forslag fra next") { $0.returned - $0.start }
    metric("Inkludert syntetisk måloppslag") { $0.checked - $0.start }
}

@MainActor func checkDevicePlanner(_ suite: CheckSuite) async {
    await suite.check("Optional local model trial with ten synthetic buttons") {
        let probe = Probe()
        let planner = LocalPlanner(model: probe)
        try expect(await planner.status() == .available, "Requires an available local model with Bokmål")
        let labels = ["Søk", "Åpne", "Neste", "Forrige", "Rediger", "Lukk", "Lagre", "Vis", "Tilbake", "Fortsett"]
        let attempts = ProcessInfo.processInfo.environment["FREEGLIDE_THINK_TRIALS"].flatMap(Int.init) ?? 30
        try expect((1...100).contains(attempts))
        var warm: [Probe.Timing] = []
        var failures: [String: Int] = [:]
        for index in 0...attempts {
            if index == 1 {
                let start = now()
                await planner.prewarm()
                print("  Prewarm calls " + String(format: "%.2f ms", Double(now() - start) / 1_000_000))
                try await Task.sleep(for: .seconds(1))
            }
            let s = Sample()
            let entries = labels.map {
                ScreenElement(role: .button, label: $0, frame: s.button.frame, isEnabled: true, isProtected: false)
            }
            let screen = ScreenSnapshot(binding: s.binding, elements: entries)
            let command = Command(text: "Trykk Lagre", source: .keyboard, binding: s.binding)
            let turn = PlanRequest(command: command, snapshot: screen)
            probe.times.withLock { $0 = Probe.Timing(start: now()) }
            let decision = await planner.next(turn, stop: StopSignal())
            probe.times.withLock { $0.returned = now() }
            guard case .next(let step, let snapshotID, let id) = decision else {
                if case .ask(let reason) = decision { failures[reason.rawValue, default: 0] += 1 }
                else { failures["unexpected", default: 0] += 1 }
                if index == 0 { print("  The first attempt gave no proposal") }
                continue
            }
            let proposal = try await FakeAccessibility(screen: screen).prepare(step, in: screen)
            let timing = probe.times.withLock { $0.checked = now(); return $0 }
            try expect(snapshotID == screen.id && id == entries[6].id && proposal.target?.id == id)
            if index == 0 { report([timing], label: "Første forsøk", attempts: 1) }
            else { warm.append(timing) }
        }
        report(warm, label: "Varm serie", attempts: attempts)
        if !failures.isEmpty { print("  Deviations in the whole series \(failures)") }
        try expect(warm.count == attempts, "The series lacked valid warm proposals")
    }
}
