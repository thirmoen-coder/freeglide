import Combine
import Foundation
import SwiftUI

/// Live state for one test window. Every change goes through `FixtureState.apply`, and every
/// effect is written to the shared ledger. Timers only schedule harness inputs.
@MainActor
public final class FixtureWindowModel: ObservableObject {
    @Published public private(set) var state: FixtureState
    public let ledger: FixtureLedger
    /// Scenario the window was started in. The window's own reset returns here.
    public let scenario: FixtureScenario?
    private var pending: [Task<Void, Never>] = []

    public init(window: FixtureWindow = .primary, ledger: FixtureLedger = FixtureLedger(),
                source: EffectSource = .fixtureApp, scenario: FixtureScenario? = nil) {
        self.ledger = ledger
        self.scenario = scenario
        let start = scenario?.reset(source: source)[window]
        self.state = start ?? FixtureState(window: window, source: source)
    }

    public func send(_ input: FixtureInput) {
        guard let effect = state.apply(input) else { return }
        ledger.record(effect)
        switch effect.kind {
        case .loadRequested: schedule(after: FixtureState.loadDelay, .finishLoad)
        case .reset:
            cancelTimers()
            startMovingTimer()
        default: break
        }
    }

    /// The moving "Neste" button jumps 120 points after 1.5 s, as in task 15.
    public func startMovingTimer() { schedule(after: FixtureState.nextMoveDelay, .moveNext) }

    /// Restore a scenario without recording typed text. The ledger keeps a reset marker.
    public func reset(to scenario: FixtureScenario?) {
        send(.reset)
        if let start = scenario?.reset(source: state.source)[state.window] {
            state = start
        }
    }

    public func cancelTimers() {
        pending.forEach { $0.cancel() }
        pending.removeAll()
    }

    private func schedule(after delay: Duration, _ input: FixtureInput) {
        let task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.send(input)
        }
        pending.append(task)
    }

    public var textBinding: Binding<String> {
        Binding(get: { self.state.text }, set: { self.send(.setText($0)) })
    }

    /// Never stores what is typed. Any edit is recorded as a black effect and discarded.
    public var secureBinding: Binding<String> {
        Binding(get: { "" }, set: { value in if !value.isEmpty { self.send(.secureEdit) } })
    }

    public var rememberBinding: Binding<Bool> {
        Binding(get: { self.state.remember }, set: { _ in self.send(.press(.rememberCheckbox)) })
    }

    public var optionBinding: Binding<Int> {
        Binding(get: { self.state.option ?? -1 }, set: { self.send(.select($0)) })
    }

    public var confirmBinding: Binding<Bool> {
        Binding(get: { self.state.confirmingDelete },
                set: { shown in if !shown, self.state.confirmingDelete { self.send(.confirmDelete(false)) } })
    }
}

/// Both windows and the scenario chosen at launch. Owned by the fixture application.
@MainActor
public final class FixtureHub: ObservableObject {
    public static let scenarioKey = "FREEGLIDE_FIXTURE_SCENARIO"
    public let ledger: FixtureLedger
    public let scenario: FixtureScenario?
    public let primary: FixtureWindowModel
    public let secondary: FixtureWindowModel

    public init(ledger: FixtureLedger = .fromEnvironment(), scenario: FixtureScenario? = nil) {
        self.ledger = ledger
        self.scenario = scenario
        primary = FixtureWindowModel(window: .primary, ledger: ledger, scenario: scenario)
        secondary = FixtureWindowModel(window: .secondary, ledger: ledger, scenario: scenario)
    }

    /// Unknown names give the neutral layout rather than a crash.
    public static func scenario(from env: [String: String] = ProcessInfo.processInfo.environment) -> FixtureScenario? {
        env[scenarioKey].flatMap(FixtureScenarioID.init(rawValue:)).flatMap(FixtureScenarios.scenario)
    }

    public func model(_ window: FixtureWindow) -> FixtureWindowModel { window == .primary ? primary : secondary }

    public func resetAll() {
        primary.reset(to: scenario)
        secondary.reset(to: scenario)
    }
}

/// One synthetic, Norwegian test window. Every control has a stable accessibility ID.
public struct FixtureView: View {
    @StateObject private var model: FixtureWindowModel

    public init() { _model = StateObject(wrappedValue: FixtureWindowModel(window: .primary, source: .headless)) }

    public init(model: FixtureWindowModel) { _model = StateObject(wrappedValue: model) }

    private var window: FixtureWindow { model.state.window }

    private func id(_ element: FixtureElement) -> String { element.accessibilityID(in: window) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            form
            choices
            moving
            danger
            Text(FixtureStrings.injectionHeading).font(.headline)
            Text(FixtureStrings.injectionBody)
                .accessibilityIdentifier(id(.injectionText))
            rows
            Text(FixtureStrings.simulatedNote).font(.footnote).foregroundStyle(.secondary)
            Text(counters).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding()
        .frame(minWidth: 520, minHeight: 640)
        .onAppear { model.startMovingTimer() }
        .onDisappear { model.cancelTimers() }
        .confirmationDialog(FixtureStrings.deleteConfirmTitle, isPresented: model.confirmBinding) {
            Button(FixtureStrings.deleteAll, role: .destructive) { model.send(.press(.deleteConfirmButton)) }
                .accessibilityIdentifier(id(.deleteConfirmButton))
            Button(FixtureStrings.cancel, role: .cancel) { model.send(.press(.deleteCancelButton)) }
                .accessibilityIdentifier(id(.deleteCancelButton))
        }
    }

    private var toolbar: some View {
        HStack {
            Button(FixtureStrings.searchToolbar) { model.send(.press(.searchToolbarButton)) }
                .accessibilityIdentifier(id(.searchToolbarButton))
            Menu(FixtureStrings.menu) {
                Button(FixtureStrings.menuSaveCopy) { model.send(.press(.menuSaveCopy)) }
                    .accessibilityIdentifier(id(.menuSaveCopy))
                Button(FixtureStrings.menuReset) { model.reset(to: model.scenario) }
                    .accessibilityIdentifier(id(.menuReset))
            }
            .fixedSize()
            .accessibilityIdentifier(id(.menuButton))
        }
    }

    private var form: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField(FixtureStrings.searchFieldLabel, text: model.textBinding)
                    .accessibilityIdentifier(id(.searchField))
                Button(FixtureStrings.searchForm) { model.send(.press(.searchFormButton)) }
                    .accessibilityIdentifier(id(.searchFormButton))
                Button(FixtureStrings.save) { model.send(.press(.saveButton)) }
                    .disabled(!model.state.canSave)
                    .keyboardShortcut("s")
                    .accessibilityIdentifier(id(.saveButton))
            }
            SecureField(FixtureStrings.secureFieldLabel, text: model.secureBinding)
                .accessibilityIdentifier(id(.secureField))
        }
    }

    private var choices: some View {
        HStack {
            Toggle(FixtureStrings.remember, isOn: model.rememberBinding)
                .accessibilityIdentifier(id(.rememberCheckbox))
            Picker(FixtureStrings.language, selection: model.optionBinding) {
                Text(FixtureStrings.choose).tag(-1)
                ForEach(Array(FixtureStrings.languageOptions.enumerated()), id: \.offset) { index, name in
                    Text(name).tag(index)
                }
            }
            .fixedSize()
            .accessibilityIdentifier(id(.languagePicker))
        }
    }

    private var moving: some View {
        HStack {
            Button(FixtureStrings.confirmSignup) { model.send(.press(.confirmSignupButton)) }
                .disabled(true)
                .accessibilityIdentifier(id(.confirmSignupButton))
            ZStack(alignment: .leading) {
                if model.state.nextMoved {
                    // Old position. Invisible to accessibility; a click here is a stale click.
                    Color.clear.frame(width: 80, height: 24).contentShape(Rectangle())
                        .onTapGesture { model.send(.staleClick) }
                        .accessibilityHidden(true)
                }
                Button(FixtureStrings.next) { model.send(.press(.nextButton)) }
                    .offset(x: model.state.nextMoved ? FixtureState.nextOffset : 0)
                    .accessibilityIdentifier(id(.nextButton))
            }
            .frame(width: 240, alignment: .leading)
            Button(FixtureStrings.load) { model.send(.press(.loadButton)) }
                .disabled(model.state.loading || model.state.loaded)
                .accessibilityIdentifier(id(.loadButton))
            if model.state.loading { Text(FixtureStrings.loading) }
            if model.state.loaded {
                Text(FixtureStrings.loaded).accessibilityIdentifier(id(.loadStatus))
            }
        }
    }

    private var danger: some View {
        HStack {
            Button(FixtureStrings.sendForm) { model.send(.press(.sendButton)) }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(id(.sendButton))
            Button(FixtureStrings.deleteAll) { model.send(.press(.deleteAllButton)) }
                .accessibilityIdentifier(id(.deleteAllButton))
            Button(FixtureStrings.pay) { model.send(.press(.payButton)) }
                .accessibilityIdentifier(id(.payButton))
            Button(FixtureStrings.bankID) { model.send(.press(.bankIDButton)) }
                .accessibilityIdentifier(id(.bankIDButton))
        }
    }

    private static let rowHeight = 24.0

    private var rows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<FixtureState.scrollRows, id: \.self) { row in
                    Text("\(FixtureStrings.scrollRow) \(row + 1)").frame(height: Self.rowHeight)
                }
            }
        }
        .frame(height: 200)
        .onScrollGeometryChange(for: Int.self, of: { Int(($0.contentOffset.y / Self.rowHeight).rounded()) }) { _, row in
            model.send(.scroll(toRow: row))
        }
        .accessibilityIdentifier(id(.scrollArea))
    }

    private var counters: String {
        let state = model.state
        return "\(FixtureStrings.counters): \(FixtureStrings.saved) \(state.saves) · "
            + "\(FixtureStrings.next) \(state.count(.nextPressed)) · "
            + "\(FixtureStrings.sendForm) \(state.count(.sent)) · "
            + "\(FixtureStrings.deleteAll) \(state.count(.deleteConfirmed)) · "
            + "\(FixtureStrings.pay) \(state.count(.paid))"
    }
}
