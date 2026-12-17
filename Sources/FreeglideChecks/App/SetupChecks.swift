import Foundation
import FreeglideCore
import FreeglideSkills
import FreeglideSpeech
import FreeglideUI
import Synchronization

/// The whole app controller with every system boundary replaced.
@MainActor
private final class AppBench {
    let bench = Bench()
    let permissions: CountingPermissions
    let planner: StatusPlanner
    let hotkey = FakeSpeech()
    let store = MemoryStore()
    let preferences: MemoryPreferences
    let shortcuts = RecordingShortcuts()
    let app: AppController

    init(mode: InputMode = .voice, welcomed: Bool = true, access: [Permission: PermissionState] = [:],
         planner status: ModelStatus = .available, speech: SpeechStatus = .ready, selectFails: Bool = false,
         skillAccess: SkillAccessControl? = nil) async {
        permissions = CountingPermissions(access)
        planner = StatusPlanner(status)
        preferences = MemoryPreferences(mode: mode, welcomed: welcomed)
        await bench.speech.set(speech)
        var services = AppServices(agent: bench.agent, desktop: bench.desktop, speech: bench.speech, hotkey: hotkey,
                                   planner: planner, permissions: permissions, log: store, recipes: store)
        let chosen = Chosen()
        services.speechModels = SpeechModelControl { model in
            if selectFails { throw FreeglideError.storageFailed }
            chosen.values.withLock { $0.append(model) }
        }
        services.skillAccess = skillAccess
        self.chosen = chosen
        app = AppController(services: services, preferences: preferences, surface: bench.surface, marker: bench.marker,
                            announcer: bench.surface, shortcuts: shortcuts, timing: Bench.steady)
    }

    final class Chosen: Sendable { let values = Mutex<[SpeechModel]>([]) }
    let chosen: Chosen
}

@MainActor func checkSetup(_ suite: CheckSuite) async {
    await suite.check("The chosen talk key is saved") {
        let test = await AppBench()
        try expect(test.app.setup.talkKey == .rightOption)
        for key in TalkKey.allCases {
            test.app.setup.talkKey = key
            try expect(test.preferences.talkKey == key && !AppStrings.talkKeyName(key).isEmpty)
        }
        await test.app.shutDown()
    }
    await suite.check("Launch is passive: no dialog, microphone, download or screen reading") {
        let test = await AppBench(speech: .modelMissing)
        await test.app.start()
        try await test.bench.settle()
        try expect(await test.permissions.requested.isEmpty)
        try expect(await test.bench.speech.starts == 0)
        try expect(await test.bench.speech.downloads == 0)
        try expect(await test.bench.speech.prepared == 0)
        try expect(await test.bench.desktop.reads == 0)
        try expect(await test.bench.runs() == 0)
        try expect(await test.store.entries().isEmpty)
        try expect(test.bench.surface.states.isEmpty && test.bench.marker.shown.isEmpty)
        try expect(!test.app.setup.keyboardWatched, "The keyboard is not followed without permission")
        try expect(test.app.setup.speech == .modelMissing)
        await test.app.shutDown()
    }
    await suite.check("Permissions are read passively, and one button asks for one permission") {
        let test = await AppBench(access: [.accessibility: .undecided, .microphone: .denied])
        await test.app.start()
        let setup = test.app.setup
        try expect(setup.permissions[.microphone] == .denied && !setup.canAct)
        await setup.refreshPermissions()
        try expect(await test.permissions.requested.isEmpty)
        await test.permissions.set(.accessibility, .granted)
        await setup.request(.accessibility)
        try expect(await test.permissions.requested == [.accessibility])
        try expect(setup.canAct && setup.permissions[.microphone] == .denied)

        // The system layer: asking is separate from reading, and a granted permission is never asked for.
        let asked = Mutex<[Permission]>([])
        let system = SystemPermissions(gateway: PermissionGateway(read: { $0 == .microphone ? .granted : .undecided },
                                                                  ask: { value in asked.withLock { $0.append(value) } }))
        try expect(await system.status(.accessibility) == .undecided)
        try expect(asked.withLock { $0.isEmpty })
        try expect(await system.request(.microphone) == .granted)
        try expect(asked.withLock { $0.isEmpty })
        try expect(await system.request(.accessibility) == .denied, "After a no, help for the settings must be shown")
        try expect(await system.status(.accessibility) == .denied)
        try expect(await system.status(.inputMonitoring) == .undecided)
        try expect(asked.withLock { $0 } == [.accessibility])
        await test.app.shutDown()
    }
    await suite.check("New permission starts listening without a restart, and Esc reaches the run") {
        let test = await AppBench(access: [.accessibility: .granted, .microphone: .granted])
        await test.app.start()
        try expect(!test.app.setup.keyboardWatched)
        await test.permissions.set(.inputMonitoring, .granted)
        await test.app.setup.refreshPermissions()
        try await test.bench.until("the keyboard is followed") { test.app.setup.keyboardWatched }
        await test.hotkey.yield(.down)
        try await test.bench.until("the app is listening") { test.app.session.overlay.phase == .listening }
        try expect(!test.shortcuts.escape, "Esc must not be taken from other apps when the keyboard is already followed")
        await test.hotkey.stopListening()
        try await test.bench.until("Esc is taken over when monitoring is lost") { test.shortcuts.escape }
        test.shortcuts.onEscape()
        try expect(!test.app.session.overlay.canStop && !test.shortcuts.escape)
        await test.app.setup.refreshPermissions()
        test.app.setup.choose(.text)
        try await test.bench.until("the keyboard is followed again") { test.app.setup.keyboardWatched }
        test.app.setup.choose(.voice)
        await test.hotkey.yield(.down)
        try await test.bench.until("the app is listening again") { test.app.session.overlay.phase == .listening }
        await test.hotkey.yield(.escape)
        try await test.bench.until("the session is stopped") { !test.app.session.overlay.canStop }
        await test.app.shutDown()
        try await test.bench.until("listening has ended") { !test.app.setup.keyboardWatched }
    }
    await suite.check("Without input monitoring, Esc is taken only while something is running") {
        let test = await AppBench(mode: .text, access: [.accessibility: .granted])
        await test.app.start()
        try expect(test.shortcuts.write && !test.shortcuts.escape)
        test.shortcuts.onWrite()
        try await test.bench.until("the field is ready") { test.app.session.overlay.takesKeyboard }
        try expect(!test.shortcuts.escape)
        test.app.session.submit("rull ned")
        try expect(test.shortcuts.escape)
        try await test.bench.until("the agent has received the command") { await test.bench.runs() == 1 }
        test.shortcuts.onEscape()
        try expect(!test.shortcuts.escape)
        try expect(await test.bench.agent.signal?.isStopped == true)
        await test.bench.agent.end(.cancelled)
        await test.app.shutDown()
    }
    await suite.check("The shortcut works only after the welcome, and says so when it is taken") {
        let test = await AppBench(mode: .text)
        try expect(!test.shortcuts.write)
        await test.app.start()
        try expect(test.shortcuts.write && test.app.setup.writeShortcutActive)
        test.shortcuts.isTaken = true
        test.app.setup.writeShortcut = false
        try expect(!test.app.setup.writeShortcutActive && !test.preferences.writeShortcut)
        test.app.setup.writeShortcut = true
        try expect(!test.app.setup.writeShortcutActive && !test.shortcuts.write)
        await test.app.shutDown()

        let fresh = await AppBench(mode: .text, welcomed: false)
        fresh.app.setup.choose(.voice)
        try expect(!fresh.shortcuts.write && fresh.preferences.mode == .voice)
        fresh.app.closeWelcome()
        try expect(fresh.shortcuts.write && fresh.preferences.welcomed)
    }
    await suite.check("Speech without its prerequisites gives the right explanation and way forward") {
        @MainActor func entry(_ mode: InputMode, _ microphone: PermissionState, _ speech: SpeechStatus, read: Bool = true) async -> SessionModel.SpeechEntry {
            let test = await AppBench(mode: mode, access: [.microphone: microphone], speech: speech)
            await test.app.setup.refreshPermissions()
            if read { await test.app.setup.refreshModels() }
            return test.app.setup.speechEntry
        }
        func note(_ entry: SessionModel.SpeechEntry) -> ResultNote? { if case .problem(let note) = entry { note } else { nil } }
        let text = await entry(.text, .granted, .ready), voice = await entry(.voice, .granted, .ready)
        if case .off = text {} else { try expect(false, "Choosing text must turn the talk key off") }
        if case .ready = voice {} else { try expect(false, "Everything is in place") }
        try expect(note(await entry(.voice, .denied, .ready))?.remedy == .permissions)
        try expect(note(await entry(.voice, .granted, .modelMissing))?.remedy == .speechModel)
        try expect(note(await entry(.voice, .granted, .backendMissing))?.remedy == .rewrite)
        try expect(note(await entry(.voice, .granted, .ready, read: false))?.detail == AppStrings.speechChecking)
    }
    await suite.check("A disabled language model does not stop simple commands, and a late model is discovered") {
        let test = await AppBench(mode: .text, access: [.accessibility: .granted], planner: .disabled)
        await test.app.start()
        try expect(test.app.setup.planningNote == AppStrings.explanation(.disabled))
        try expect(await test.planner.warmed == 0)
        test.app.session.compose()
        try await test.bench.until("the field is ready") { test.app.session.overlay.takesKeyboard }
        try expect(test.app.session.overlay.hint == AppStrings.explanation(.disabled))
        test.app.session.submit("rull ned")
        try await test.bench.until("the agent has received the command") { await test.bench.runs() == 1 }
        await test.bench.agent.end(.cancelled)
        await test.planner.set(.available)
        // The next command reads the status again, so no restart is needed.
        test.app.session.compose()
        try await test.bench.until("the model is discovered") { test.app.setup.planningNote == nil }
        await test.app.shutDown()
    }
    await suite.check("A download starts only from the button, only moves forward and can be cancelled") {
        let test = await AppBench(speech: .modelMissing)
        await test.app.start()
        let setup = test.app.setup, speech = test.bench.speech
        setup.startDownload()
        setup.startDownload()
        try await test.bench.until("the download has started") { await speech.downloads == 1 }
        await speech.report(.downloading(received: 80, total: 100))
        try await test.bench.until("the progress is shown") { setup.speech == .downloading(received: 80, total: 100) }
        await speech.report(.downloading(received: 20, total: 100))
        try await test.bench.settle()
        try expect(setup.speech == .downloading(received: 80, total: 100))
        setup.cancelDownload()
        try await test.bench.until("the download is cancelled") { !setup.isDownloading && setup.speech == .modelMissing }
        try expect(setup.downloadProblem == nil)
        await speech.report(.downloading(received: 90, total: 100))
        try await test.bench.settle()
        try expect(setup.speech == .modelMissing)

        setup.startDownload()
        try await test.bench.until("the next attempt has started") { await speech.downloads == 2 }
        await speech.endDownload(.invalidChecksum)
        try await test.bench.until("the error is shown") { setup.downloadProblem == .invalidChecksum }

        setup.startDownload()
        try await test.bench.until("the last attempt has started") { await speech.downloads == 3 }
        await speech.set(.ready)
        await speech.endDownload(nil)
        try await test.bench.until("the model is ready") { setup.speech == .ready }
        try expect(setup.downloadProblem == nil)
        setup.startDownload()
        try await test.bench.settle()
        try expect(await speech.downloads == 3)
        await test.app.shutDown()
    }
    await suite.check("Speech is prepared after a download, a model change and a change to voice, without a microphone") {
        let test = await AppBench(speech: .modelMissing)
        await test.app.start()
        let setup = test.app.setup, speech = test.bench.speech
        try expect(await speech.prepared == 0)
        setup.startDownload()
        try await test.bench.until("the download has started") { await speech.downloads == 1 }
        await speech.set(.ready)
        await speech.endDownload(nil)
        try await test.bench.until("the model loads after the download") { await speech.prepared == 1 }
        await setup.choose(SpeechModel.large)
        try await test.bench.until("the new model loads") { await speech.prepared == 2 }
        setup.choose(.text)
        try await test.bench.settle()
        try expect(await speech.prepared == 2, "Writing needs no speech model")
        setup.choose(.voice)
        try await test.bench.until("changing to voice loads the model") { await speech.prepared == 3 }
        try expect(await speech.starts == 0, "The warm-up does not open the microphone")
        await test.app.shutDown()
    }
    await suite.check("A talk key that does not start is explained and can be retried without changing the setup") {
        let bench = Bench()
        let keys = FlakyKeys()
        let services = AppServices(agent: bench.agent, desktop: bench.desktop, speech: bench.speech, hotkey: keys,
                                   planner: StatusPlanner(.available),
                                   permissions: CountingPermissions(CountingPermissions.all),
                                   log: bench.store, recipes: bench.store)
        let app = AppController(services: services, preferences: MemoryPreferences(mode: .voice, welcomed: true),
                                surface: bench.surface, marker: bench.marker, announcer: bench.surface,
                                shortcuts: RecordingShortcuts(), timing: Bench.steady)
        await app.start()
        try await bench.until("the error is shown") { app.setup.keyboardProblem == .permissionDenied }
        try expect(!app.setup.keyboardWatched)
        let text = AppStrings.monitoringProblem(app.setup.keyboardProblem)
        try expect(text != AppStrings.monitoringOff && text.contains("på nytt"), text)
        await app.retryKeyboard()
        try await bench.until("the talk key is followed") { app.setup.keyboardWatched }
        try expect(app.setup.keyboardProblem == nil && keys.attempts.withLock { $0 } == 2)
        await app.shutDown()
    }
    await suite.check("Access to the calendar and others is read without a dialog and asked for only from the button, never during a command") {
        let skills = FakeSkillAccess([.calendar: .notDetermined, .reminders: .denied, .automation: .granted,
                                      .screenRecording: .notDetermined])
        let test = await AppBench(skillAccess: skills.control)
        await test.app.start()
        try await test.bench.settle()
        let setup = test.app.setup
        try expect(skills.reads == 0 && skills.asked.isEmpty, "Launch does not read or ask")
        await setup.refreshSkillAccess()
        try expect(setup.skillAccess[.calendar] == .notDetermined && setup.skillAccess[.reminders] == .denied)
        try expect(skills.reads == 4 && skills.asked.isEmpty, "Reading never shows a dialog")

        // Denied or granted is never asked again. Only System Settings can change it.
        await test.app.request(.reminders)
        await test.app.request(.automation)
        try expect(skills.asked.isEmpty)

        // A system prompt during a command would take a click from the person and stop the run.
        test.app.session.compose()
        try await test.bench.until("the field is ready") { test.app.session.overlay.phase == .composing(ready: true) }
        test.app.session.submit("trykk Søk")
        try await test.bench.until("the command is running") { await test.bench.runs() == 1 }
        try expect(test.app.session.isWorking)
        await test.app.request(.calendar)
        try expect(skills.asked.isEmpty && setup.skillAccess[.calendar] == .notDetermined)
        await test.bench.agent.end(.cancelled)
        try await test.bench.until("the command is done") { !test.app.session.isWorking }

        await test.app.request(.calendar)
        try expect(skills.asked == [.calendar] && setup.skillAccess[.calendar] == .granted)
        try expect(setup.askingSkill == nil)

        // The old promise was wrong: screen recording is used, for «ta et skjermbilde».
        try expect(!AppStrings.screenRecordingUse.contains("aldri"))
        try expect(SkillPermission.allCases.allSatisfy { !AppStrings.reason($0).isEmpty })
        await test.app.shutDown()
    }

    await suite.check("The chosen speech model is remembered only when the change succeeds") {
        let test = await AppBench()
        await test.app.start()
        await test.app.setup.choose(SpeechModel.large)
        try expect(test.preferences.speechModel == .large && test.app.setup.speechModel == .large)
        try expect(test.chosen.values.withLock { $0 } == [.small, .large])
        await test.app.shutDown()
        let failing = await AppBench(selectFails: true)
        await failing.app.setup.choose(SpeechModel.large)
        try expect(failing.preferences.speechModel == .small && failing.app.setup.speechModel == .small)
        try expect(failing.app.setup.downloadProblem == .storageFailed)
    }
    await suite.check("The welcome shows the model page only for voice, and quitting stops everything") {
        try expect(!WelcomeModel.pages(for: .text).contains(.speech) && WelcomeModel.pages(for: .voice).contains(.speech))
        let model = WelcomeModel()
        for _ in 0..<9 { model.move(1, in: .text) }
        try expect(model.page == .ready)
        model.move(-1, in: .text)
        try expect(model.page == .permissions)

        let test = await AppBench(access: CountingPermissions.all)
        await test.app.start()
        try await test.bench.until("the keyboard is followed") { test.app.setup.keyboardWatched }
        await test.hotkey.yield(.down)
        try await test.bench.until("the microphone is open") { await test.bench.speech.starts == 1 }
        await test.app.shutDown()
        try expect(await test.bench.speech.cancels >= 1)
        try expect(!test.shortcuts.write && !test.shortcuts.escape)
        try expect(!test.app.session.overlay.canStop)
    }
}

/// Fails the first time, like a tap that macOS has not yet allowed for this process.
private final class FlakyKeys: HotkeySource {
    let attempts = Mutex(0)
    let fake = FakeSpeech()
    func listen(interrupt: @escaping @Sendable () -> Void) async throws -> AsyncStream<HotkeyEvent> {
        let attempt = attempts.withLock { $0 += 1; return $0 }
        if attempt == 1 { throw FreeglideError.permissionDenied }
        return try await fake.listen(interrupt: interrupt)
    }
    func stopListening() async { await fake.stopListening() }
}

/// Skill permissions without macOS. Every read and every request is counted.
private final class FakeSkillAccess: Sendable {
    private let state: Mutex<(states: [SkillPermission: SkillAccessState], reads: Int, asked: [SkillPermission])>
    init(_ states: [SkillPermission: SkillAccessState]) { state = Mutex((states, 0, [])) }
    var reads: Int { state.withLock { $0.reads } }
    var asked: [SkillPermission] { state.withLock { $0.asked } }

    var control: SkillAccessControl {
        SkillAccessControl(state: { [self] permission in
            state.withLock { value in
                value.reads += 1
                return value.states[permission] ?? .notDetermined
            }
        }, request: { [self] permission in
            state.withLock { value in
                value.asked.append(permission)
                value.states[permission] = .granted
                return .granted
            }
        })
    }
}
