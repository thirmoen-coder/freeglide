import AppKit
import SwiftUI
import FreeglideCore
import FreeglideSkills

package struct SettingsView: View {
    private let app: AppController
    @ObservedObject private var router: SettingsRouter

    package init(app: AppController) {
        self.app = app
        router = app.router
    }

    package var body: some View {
        NavigationSplitView {
            List(selection: Binding<SettingsSection?>(get: { router.section }, set: { router.section = $0 ?? .general })) {
                ForEach(SettingsSection.allCases) { section in
                    Label(AppStrings.section(section), systemImage: symbol(section)).tag(section)
                }
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            SettingsPage(app: app, section: router.section)
        }
    }

    private func symbol(_ section: SettingsSection) -> String {
        switch section {
        case .general: "switch.2"
        case .permissions: "lock.shield"
        case .models: "cpu"
        case .recipes: "list.bullet.rectangle"
        case .activity: "clock.arrow.circlepath"
        case .help: "questionmark.circle"
        }
    }
}

/// One settings page with a title. Also rendered on its own in checks.
package struct SettingsPage: View {
    private let app: AppController
    private let section: SettingsSection

    package init(app: AppController, section: SettingsSection) {
        self.app = app
        self.section = section
    }

    @Environment(\.flatSurfaces) private var flat

    package var body: some View {
        Group {
            // A scroll view has no content to draw outside a window.
            if flat { page.frame(maxHeight: .infinity, alignment: .top) } else { ScrollView { page } }
        }
        .background(Theme.page)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(verbatim: AppStrings.section(section)).font(.system(size: 22, weight: .bold)).tracking(-0.3)
                .accessibilityAddTraits(.isHeader)
            switch section {
            case .general: GeneralPage(setup: app.setup, app: app)
            case .permissions: PermissionsPage(app: app, setup: app.setup)
            case .models: ModelsPage(setup: app.setup)
            case .recipes: RecipesPage(library: app.library)
            case .activity: ActivityPage(library: app.library, session: app.session)
            case .help: HelpPage()
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(28)
        .frame(maxWidth: 620, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TitledGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(verbatim: title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            content
        }
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(verbatim: text).font(.system(size: 13)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralPage: View {
    @ObservedObject var setup: SetupModel
    var app: AppController?

    var body: some View {
        TitledGroup(title: AppStrings.inputMode) { InputModePicker(setup: setup) }
        TitledGroup(title: AppStrings.keys) {
            Picker(AppStrings.talkKey, selection: $setup.talkKey) {
                ForEach(TalkKey.allCases, id: \.self) { key in
                    Text(verbatim: AppStrings.talkKeyName(key)).tag(key)
                }
            }
            KeyHelp(setup: setup)
            Toggle(AppStrings.writeShortcut, isOn: $setup.writeShortcut).padding(.top, 4)
            if setup.writeShortcut, !setup.writeShortcutActive { ProblemLine(text: AppStrings.writeShortcutTaken) }
            if setup.mode == .voice, !setup.keyboardWatched {
                ProblemLine(text: setup.permissions[.inputMonitoring] == .granted
                    ? AppStrings.monitoringProblem(setup.keyboardProblem) : AppStrings.talkKeyOff)
                if setup.permissions[.inputMonitoring] == .granted, setup.keyboardProblem != nil, let app {
                    Button(AppStrings.retryKeyboard) { Task { await app.retryKeyboard() } }
                }
            }
        }
    }
}

private struct PermissionsPage: View {
    let app: AppController
    @ObservedObject var setup: SetupModel

    var body: some View {
        Note(AppStrings.permissionBody)
        VStack(alignment: .leading, spacing: 22) {
            ForEach(setup.relevantPermissions, id: \.self) { permission in
                PermissionRow(permission: permission, setup: setup, openSystemSettings: app.openSystemSettings)
            }
        }
        if setup.offersSkillAccess {
            TitledGroup(title: AppStrings.skillAccessTitle) {
                Note(AppStrings.skillAccessBody)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(SkillPermission.allCases, id: \.self) { permission in
                        SkillAccessRow(permission: permission, app: app, setup: setup)
                    }
                }
            }
            .task { await setup.refreshSkillAccess() }
        } else {
            Note(AppStrings.screenRecordingUse)
        }
    }
}

/// Asked only from this button, never during a command.
private struct SkillAccessRow: View {
    let permission: SkillPermission
    let app: AppController
    @ObservedObject var setup: SetupModel
    private var state: SkillAccessState? { setup.skillAccess[permission] }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(verbatim: AppStrings.permission(permission)).font(.system(size: 14, weight: .semibold))
                Label(AppStrings.skillAccessState(state), systemImage: state == .granted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(state == .granted ? Theme.accent : Theme.muted)
            }
            .accessibilityElement(children: .combine)
            Note(AppStrings.reason(permission))
            switch state {
            case .notDetermined:
                if permission == .screenRecording { Note(AppStrings.screenRecordingHint) }
                HStack(spacing: 8) {
                    Button(AppStrings.grant) { Task { await app.request(permission) } }
                        .buttonStyle(PillStyle())
                        .disabled(setup.asking != nil || setup.askingSkill != nil)
                        .accessibilityLabel("\(AppStrings.grant) \(AppStrings.permission(permission))")
                    if permission == .screenRecording {
                        Button(AppStrings.openSystemSettings) { app.openSystemSettings(for: permission) }
                            .buttonStyle(PillStyle())
                    }
                }
                .padding(.top, 4)
            case .denied:
                Note(AppStrings.deniedHint)
                Button(AppStrings.openSystemSettings) { app.openSystemSettings(for: permission) }
                    .buttonStyle(PillStyle()).padding(.top, 4)
            case .granted, .unavailable, nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ModelsPage: View {
    @ObservedObject var setup: SetupModel

    var body: some View {
        TitledGroup(title: AppStrings.speechModel) { SpeechModelView(setup: setup) }
        TitledGroup(title: AppStrings.think) {
            Text(verbatim: AppStrings.thinkSource).font(.system(size: 14, weight: .semibold))
            Label(setup.planner.map { AppStrings.explanation($0) } ?? AppStrings.checking,
                  systemImage: setup.planner == .available ? "checkmark.circle.fill" : "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(setup.planner == .available ? Theme.accent : Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await setup.refreshModels() }
    }
}

private struct HelpPage: View {
    var body: some View {
        TitledGroup(title: AppStrings.commandsTitle) {
            Note(AppStrings.commandsBody)
            ForEach(Array(AppStrings.commandGroups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: group.title).font(.system(size: 13, weight: .semibold))
                    Text(verbatim: group.examples.map { "«\($0)»" }.joined(separator: "  ·  "))
                        .font(.system(size: 13)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 2)
            }
            Text(verbatim: AppStrings.notYetTitle).font(.system(size: 13, weight: .semibold)).padding(.top, 4)
            Note(AppStrings.notYet)
        }
        TitledGroup(title: AppStrings.undoTitle) {
            Note(AppStrings.undoBody)
            ForEach(Array(AppStrings.undoSteps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: "\(index + 1).").font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
                    Text(verbatim: step).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
            }
            Note(AppStrings.undoLimit)
        }
        TitledGroup(title: AppStrings.stopHelpTitle) { Note(AppStrings.stopHelpBody) }
        TitledGroup(title: AppStrings.approvalHelpTitle) {
            ForEach(Array(AppStrings.approvalHelp.enumerated()), id: \.offset) { _, line in Note(line) }
        }
        TitledGroup(title: AppStrings.levelsTitle) {
            ForEach(RiskLevel.allCases, id: \.self) { level in
                VStack(alignment: .leading, spacing: 5) {
                    RiskBadge(level: level)
                    Note(AppStrings.levelHelp(level))
                }
                .padding(.bottom, 4)
            }
        }
    }
}

private struct EmptyNote: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text(verbatim: title).font(.system(size: 14, weight: .semibold))
            Note(detail)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ActivityPage: View {
    @ObservedObject var library: LibraryModel
    @ObservedObject var session: SessionModel

    var body: some View {
        Note(AppStrings.activityIntro)
        if let problem = library.activityProblem { ProblemLine(text: problem) }
        if library.runs.isEmpty {
            EmptyNote(symbol: "clock", title: AppStrings.activityEmpty, detail: AppStrings.activityEmptyBody)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(library.runs) { run in
                    ActivityRow(run: run, startedAt: run.startedAt ?? session.startTimes[run.id])
                    if run.id != library.runs.last?.id { Divider() }
                }
            }
        }
        HStack(spacing: 10) {
            if library.confirmingClear {
                Text(verbatim: AppStrings.clearQuestion).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(AppStrings.cancel) { library.confirmingClear = false }.buttonStyle(PillStyle())
                Button(AppStrings.delete) { Task { await library.clearActivity() } }.buttonStyle(PillStyle(kind: .primary))
            } else {
                // Also available when the log cannot be read, since clearing is what repairs it.
                Button(AppStrings.clearActivity) { library.confirmingClear = true }.buttonStyle(PillStyle())
                    .disabled(library.runs.isEmpty && library.activityProblem == nil)
                Button(AppStrings.reload) { Task { await library.reloadActivity() } }.buttonStyle(PillStyle())
            }
        }
        .task { await library.reloadActivity() }
    }
}

private struct ActivityRow: View {
    let run: ActivityRun
    let startedAt: Date?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(run.outcome == .confirmed ? Theme.accent : Theme.ink)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: run.route.map(AppStrings.route) ?? AppStrings.commands)
                        .font(.system(size: 14, weight: .medium))
                    if let risk = run.risk, risk > .green { RiskBadge(level: risk) }
                }
                Text(verbatim: summary).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: AppStrings.outcome(run.outcome)).font(.system(size: 13, weight: .medium))
                Text(verbatim: startedAt.map(AppStrings.clock) ?? AppStrings.earlier)
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let actions = run.actions.map(AppStrings.action).joined(separator: ", ")
        return [actions, run.seconds.map(AppStrings.duration) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var symbol: String {
        switch run.outcome {
        case .confirmed: "checkmark.circle.fill"
        case .stopped: "stop.circle"
        case .declined: "hand.thumbsdown"
        case .blocked: "lock.fill"
        case .uncertain: "questionmark.diamond"
        case .notDone, .unfinished: "minus.circle"
        }
    }
}

private struct RecipesPage: View {
    @ObservedObject var library: LibraryModel

    var body: some View {
        if let draft = library.draft {
            RecipeEditor(library: library, draft: Binding(get: { library.draft ?? draft },
                                                          set: { if library.draft != nil { library.draft = $0 } }))
        } else {
            Note(AppStrings.recipesIntro)
            if let problem = library.recipeProblem { ProblemLine(text: problem) }
            if library.recipes.isEmpty {
                EmptyNote(symbol: "list.bullet.rectangle", title: AppStrings.recipesEmpty,
                          detail: AppStrings.recipesEmptyBody)
            } else {
                VStack(spacing: 0) {
                    ForEach(library.recipes) { recipe in
                        row(recipe)
                        if recipe.id != library.recipes.last?.id { Divider() }
                    }
                }
            }
            Button(AppStrings.newRecipe) { library.edit(RecipeDraft()) }.buttonStyle(PillStyle(kind: .primary))
                .task { await library.reloadRecipes() }
        }
    }

    private func row(_ recipe: Recipe) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                CommandText(text: AppStrings.recipeStart(SafeText.label(recipe.name)), size: 16)
                Text(verbatim: AppStrings.recipeSummary(app: AppNames.system.name(of: recipe.bundleID),
                                                        steps: recipe.steps.count))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            if library.deleting == recipe.id {
                Text(verbatim: AppStrings.deleteRecipe).font(.system(size: 13))
                Button(AppStrings.cancel) { library.deleting = nil }.buttonStyle(PillStyle())
                Button(AppStrings.delete) { Task { await library.deleteRecipe(recipe.id) } }
                    .buttonStyle(PillStyle(kind: .primary))
            } else {
                Button(AppStrings.edit) { library.edit(RecipeDraft(recipe)) }.buttonStyle(PillStyle())
                    .disabled(RecipeDraft(recipe).isReadOnly)
                Button(AppStrings.delete) { library.deleting = recipe.id }.buttonStyle(PillStyle())
            }
        }
        .padding(.vertical, 10)
    }
}

private struct RecipeEditor: View {
    @ObservedObject var library: LibraryModel
    @Binding var draft: RecipeDraft

    var body: some View {
        Note(AppStrings.recipeNoText)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                Text(verbatim: AppStrings.recipeName)
                TextField(AppStrings.recipeName, text: $draft.name, prompt: Text(verbatim: AppStrings.recipeNamePrompt))
                    .labelsHidden()
            }
            GridRow {
                Text(verbatim: AppStrings.recipeApp)
                Picker(AppStrings.recipeApp, selection: $draft.bundleID) {
                    Text(verbatim: AppStrings.chooseApp).tag("")
                    ForEach(apps, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .font(.system(size: 13))
        TitledGroup(title: AppStrings.steps) {
            ForEach($draft.steps) { $step in
                StepEditor(number: (draft.steps.firstIndex { $0.id == step.id } ?? 0) + 1, step: $step,
                           remove: draft.steps.count > 1 ? { draft.steps.removeAll { $0.id == step.id } } : nil)
            }
            if draft.steps.count < 8 {
                Button(AppStrings.addStep) { draft.steps.append(StepDraft()) }.buttonStyle(PillStyle())
            }
        }
        Note(AppStrings.recipeSafety)
        if let problem = library.recipeProblem { ProblemLine(text: problem) }
        HStack(spacing: 10) {
            Button(AppStrings.cancel) { library.edit(nil) }.buttonStyle(PillStyle())
            Button(AppStrings.save) { Task { await library.saveDraft() } }.buttonStyle(PillStyle(kind: .primary))
        }
    }

    /// Open apps, plus the one already chosen even if it is closed.
    private var apps: [(id: String, name: String)] {
        var seen = Set<String>()
        var result = NSWorkspace.shared.runningApplications.compactMap { app -> (id: String, name: String)? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, let name = app.localizedName,
                  seen.insert(id).inserted else { return nil }
            return (id, name)
        }
        if !draft.bundleID.isEmpty, !seen.contains(draft.bundleID) {
            result.append((draft.bundleID, AppNames.system.name(of: draft.bundleID)))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct StepEditor: View {
    let number: Int
    @Binding var step: StepDraft
    let remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(number).").font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
            Picker(AppStrings.steps, selection: $step.kind) {
                ForEach(StepDraft.Kind.allCases, id: \.self) { Text(verbatim: AppStrings.draftKind($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            switch step.kind {
            case .press, .focus, .menu:
                TextField(AppStrings.draftKind(step.kind), text: $step.text,
                          prompt: Text(verbatim: AppStrings.draftPrompt(step.kind))).labelsHidden()
            case .shortcut:
                Picker(AppStrings.draftKind(.shortcut), selection: $step.shortcut) {
                    ForEach(StepDraft.shortcuts, id: \.self) { Text(verbatim: AppStrings.shortcut($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
            case .scroll:
                Picker(AppStrings.draftKind(.scroll), selection: $step.direction) {
                    ForEach([Direction.up, .down, .left, .right], id: \.self) {
                        Text(verbatim: AppStrings.direction($0)).tag($0)
                    }
                }
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
            }
            if let remove {
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(AppStrings.removeStep) \(number)")
            }
        }
    }
}
