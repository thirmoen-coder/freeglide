import Combine
import Foundation
import FreeglideCore

/// One editable step. Only named targets and closed commands, no free text to type or app to launch.
package struct StepDraft: Sendable, Equatable, Identifiable {
    package enum Kind: String, Sendable, CaseIterable { case press, focus, menu, shortcut, scroll }
    /// Return, space and quit depend on what has focus, so they are not offered as stored steps.
    package static let shortcuts: [Shortcut] = [.nextTab, .previousTab, .back, .forward, .zoomIn, .zoomOut,
                                                .undo, .closeWindow]
    package let id = UUID()
    package var kind: Kind = .press
    package var text = ""
    package var shortcut = Shortcut.nextTab
    package var direction = Direction.down

    package init() {}

    package init?(_ step: PlanStep) {
        switch step.action {
        case .press(let query): (kind, text) = (.press, query.label)
        case .focus(let query): (kind, text) = (.focus, query.label)
        case .menu(let path): (kind, text) = (.menu, path.joined(separator: " › "))
        case .shortcut(let key): (kind, shortcut) = (.shortcut, key)
        case .scroll(let direction, _): (kind, self.direction) = (.scroll, direction)
        case .openApp, .write: return nil
        }
        // Editing must not silently drop a role, a position or a custom effect.
        guard step == plan else { return nil }
    }

    package var plan: PlanStep? {
        let label = SafeText.label(text)
        switch kind {
        case .press: return label.isEmpty ? nil : PlanStep(.press(.init(label: label)), expecting: .activationObserved)
        case .focus: return label.isEmpty ? nil : PlanStep(.focus(.init(label: label)), expecting: .focused)
        case .menu:
            let path = text.split(omittingEmptySubsequences: false) { "›>".contains($0) }.map { SafeText.label(String($0)) }
            guard path.count > 1, !path.contains("") else { return nil }
            return PlanStep(.menu(path: path), expecting: .activationObserved)
        case .scroll: return PlanStep(.scroll(direction, count: 3), expecting: .scrolled)
        case .shortcut:
            let effect: ExpectedEffect
            switch shortcut {
            case .nextTab, .previousTab: effect = .tabChanged
            case .back, .forward: effect = .navigationChanged
            case .zoomIn, .zoomOut: effect = .zoomChanged
            case .undo: effect = .documentChanged
            case .closeWindow: effect = .windowClosed
            case .enter, .commandEnter, .space, .tab, .quit: return nil
            }
            return PlanStep(.shortcut(shortcut), expecting: effect)
        }
    }
}

package struct RecipeDraft: Sendable, Equatable, Identifiable {
    package enum Problem: Error, Sendable, Equatable { case name, duplicateName, app, stepCount, step(Int) }
    package let id: UUID
    package var name = ""
    package var bundleID = ""
    package var steps = [StepDraft()]
    /// Steps made elsewhere that this editor cannot express. They are shown, not changed.
    package let isReadOnly: Bool

    package init() {
        id = UUID()
        isReadOnly = false
    }

    package init(_ recipe: Recipe) {
        id = recipe.id
        name = recipe.name
        bundleID = recipe.bundleID
        steps = recipe.steps.compactMap(StepDraft.init)
        isReadOnly = steps.count != recipe.steps.count
    }

    /// Completeness only. The store and agent still validate, and every run is checked step by step.
    package func recipe(among existing: [Recipe]) throws(Problem) -> Recipe {
        let title = SafeText.label(name)
        guard !title.isEmpty, title.count <= 80 else { throw .name }
        let key = title.lowercased(with: Locale(identifier: "nb_NO"))
        guard !existing.contains(where: {
            $0.id != id && $0.name.lowercased(with: Locale(identifier: "nb_NO")) == key
        }) else { throw .duplicateName }
        guard !bundleID.isEmpty else { throw .app }
        guard (1...8).contains(steps.count), !isReadOnly else { throw .stepCount }
        var plan: [PlanStep] = []
        for (index, step) in steps.enumerated() {
            guard let value = step.plan else { throw .step(index + 1) }
            plan.append(value)
        }
        return Recipe(id: id, name: title, bundleID: bundleID, steps: plan)
    }
}

/// One run, rebuilt from redacted entries. There is no command or label to show.
package struct ActivityRun: Sendable, Equatable, Identifiable {
    package enum Outcome: Sendable, Equatable { case confirmed, stopped, declined, blocked, uncertain, notDone, unfinished }
    package let id: UUID
    package let route: Route?
    package let actions: [ActionKind]
    package let risk: RiskLevel?
    package let outcome: Outcome
    package let startedAt: Date?
    package let seconds: Double?

    /// Newest first. Log order is the only order that survives a restart, since the clock does not.
    package static func runs(from entries: [LogEntry]) -> [ActivityRun] {
        var order: [UUID] = []
        var groups: [UUID: [LogEntry]] = [:]
        for entry in entries {
            if groups[entry.runID] == nil { order.append(entry.runID) }
            groups[entry.runID, default: []].append(entry)
        }
        return order.reversed().compactMap { id in groups[id].map { ActivityRun(id: id, entries: $0) } }
    }

    private init(id: UUID, entries: [LogEntry]) {
        self.id = id
        route = entries.lazy.compactMap(\.route).first
        risk = entries.compactMap(\.risk).max()
        var steps = Set<Int>()
        actions = entries.compactMap { entry in
            guard let action = entry.action, steps.insert(entry.step).inserted else { return nil }
            return action
        }
        outcome = Self.outcome(entries)
        startedAt = entries.lazy.compactMap(\.wallTimeMS).first.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        let times = entries.map(\.uptimeNS)
        if let first = times.min(), let last = times.max(), last > first {
            seconds = Double(last - first) / 1_000_000_000
        } else {
            seconds = nil
        }
    }

    private static func outcome(_ entries: [LogEntry]) -> Outcome {
        let effects = entries.compactMap(\.effect)
        guard let end = entries.last(where: { $0.milestone == .end }) else {
            return entries.contains { $0.milestone == .stop } ? .stopped : .unfinished
        }
        // A possible delivery outranks every other explanation.
        if end.effect == .unknown || end.effect == .sent || effects.last == .unknown { return .uncertain }
        switch end.reason {
        case .cancelled?: return .stopped
        case .approvalDenied?: return .declined
        case .restricted?, .protectedField?: return .blocked
        case nil: return end.effect == .confirmed ? .confirmed : .notDone
        default: return .notDone
        }
    }
}

/// Recipes and redacted history. Both are local and can be deleted separately.
@MainActor
public final class LibraryModel: ObservableObject {
    @Published package private(set) var recipes: [Recipe] = []
    @Published package private(set) var runs: [ActivityRun] = []
    @Published package private(set) var recipeProblem: String?
    @Published package private(set) var activityProblem: String?
    @Published package var draft: RecipeDraft?
    @Published package var deleting: UUID?
    @Published package var confirmingClear = false
    package var activityCleared: @MainActor () -> Void = {}

    private let store: any RecipeStore
    private let log: any ActivityLog

    package init(store: any RecipeStore, log: any ActivityLog) {
        self.store = store
        self.log = log
    }

    package func reloadRecipes() async {
        do {
            recipes = try await store.list().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            recipeProblem = nil
        } catch { recipeProblem = Self.explain(error, recipes: true) }
    }

    package func saveDraft() async {
        guard let draft else { return }
        do {
            try await store.save(draft.recipe(among: recipes))
            self.draft = nil
            await reloadRecipes()
        } catch let problem as RecipeDraft.Problem { recipeProblem = AppStrings.draftProblem(problem) }
        catch { recipeProblem = Self.explain(error, recipes: true) }
    }

    package func edit(_ draft: RecipeDraft?) {
        recipeProblem = nil
        self.draft = draft
    }

    package func deleteRecipe(_ id: UUID) async {
        deleting = nil
        do {
            try await store.remove(id: id)
            await reloadRecipes()
        } catch { recipeProblem = Self.explain(error, recipes: true) }
    }

    package func reloadActivity() async {
        do {
            runs = ActivityRun.runs(from: try await log.entries())
            activityProblem = nil
        } catch { activityProblem = Self.explain(error) }
    }

    /// Recipes live in their own file and are not affected.
    package func clearActivity() async {
        confirmingClear = false
        do {
            try await log.clear()
            runs = []
            activityCleared()
            activityProblem = nil
        } catch { activityProblem = Self.explain(error) }
    }

    /// Recipes live in their own file. A storage problem there is not the activity log's.
    private static func explain(_ error: any Error, recipes: Bool = false) -> String {
        let error = error as? FreeglideError ?? .storageFailed
        if recipes, error == .storageFailed { return AppStrings.recipesStorageFailed }
        let text = AppStrings.problem(error)
        return "\(text.title). \(text.detail)"
    }
}
