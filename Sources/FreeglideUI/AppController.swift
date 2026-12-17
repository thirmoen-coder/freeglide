import AppKit
import Combine
import SwiftUI
import FreeglideCore
import FreeglideSkills

package enum SettingsSection: String, Sendable, CaseIterable, Identifiable {
    case general, permissions, models, recipes, activity, help
    package var id: Self { self }
}

@MainActor
package final class SettingsRouter: ObservableObject {
    @Published package var section = SettingsSection.general
    package init() {}
}

/// Owns the models and windows, and connects them to injected services. One per app.
@MainActor
public final class AppController: ObservableObject {
    public let session: SessionModel
    public let setup: SetupModel
    public let library: LibraryModel
    package let router = SettingsRouter()

    private let services: AppServices
    private let shortcuts: any ShortcutRegistry
    private let prepareSurfaces: () -> Void
    private var listening: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var opening: [String: Task<Void, Never>] = [:]
    private var closing: [String: AnyCancellable] = [:]
    private var started = false

    public convenience init(services: AppServices) {
        let panel = OverlayPanel()
        let marker = MarkerPresenter()
        self.init(services: services, preferences: SystemPreferences(), surface: panel, marker: marker,
                  announcer: SystemAnnouncer(), shortcuts: SystemShortcuts()) {
            panel.prepare()
            marker.prepare()
        }
        panel.attach(draft: session.draft, actions: session.actions) { [weak session] in session?.keyboardLost() }
    }

    package init(services: AppServices, preferences: any PreferenceStore, surface: any OverlaySurface,
                 marker: any MarkerSurface, announcer: any Announcer, shortcuts: any ShortcutRegistry,
                 names: AppNames = .system, timing: SessionTiming = .init(),
                 prepareSurfaces: @escaping () -> Void = {}) {
        self.services = services
        self.shortcuts = shortcuts
        self.prepareSurfaces = prepareSurfaces
        session = SessionModel(services: services, surface: surface, marker: marker, announcer: announcer,
                               names: names, timing: timing)
        setup = SetupModel(services: services, preferences: preferences)
        library = LibraryModel(store: services.recipes, log: services.log)
        connect()
    }

    private func connect() {
        // A missing permission or model may have arrived since it was last read. Look again for the next attempt.
        session.speechEntry = { [weak setup] in
            guard let setup else { return .off }
            let entry = setup.speechEntry
            if case .problem = entry { Task { await setup.refreshPermissions() } }
            return entry
        }
        session.planningNote = { [weak setup] in
            guard let setup, let note = setup.planningNote else { return nil }
            Task { await setup.refreshPlanner() }
            return note
        }
        session.openSetup = { [weak self] remedy in
            guard let self else { return }
            switch remedy {
            case .permissions: openSettings(.permissions)
            case .clearActivity:
                // The page asks «Slette all aktivitet?» first. Nothing is deleted from the panel itself.
                library.confirmingClear = true
                openSettings(.activity)
            case .speechModel, .rewrite: openSettings(.models)
            }
        }
        session.openHelp = { [weak self] in self?.openSettings(.help) }
        library.activityCleared = { [weak session] in session?.forgetTimes() }
        setup.changed = { [weak self] in self?.applySetup() }
        shortcuts.onWrite = { [weak session] in session?.compose() }
        shortcuts.onEscape = { [weak session] in session?.escape() }
        session.$overlay.map(\.canStop).combineLatest(setup.$keyboardWatched).map { $0 && !$1 }.removeDuplicates()
            .sink { [shortcuts] in shortcuts.setEscape($0) }.store(in: &subscriptions)
        session.$completedRuns.dropFirst().sink { [weak self] _ in
            guard let self, settingsWindow?.isVisible == true else { return }
            Task { await self.library.reloadActivity() }
        }.store(in: &subscriptions)
    }

    /// The menu bar is already visible. Everything here is passive: no dialog, microphone, download or screen read.
    /// `showWindow` is false when macOS starts the app at login, so it stays quiet in the menu bar.
    public func start(showWindow: Bool = false) async {
        guard !started else { return }
        started = true
        prepareSurfaces()
        await setup.refreshPermissions()
        applySetup()
        if showWindow || !setup.welcomed { showMainWindow() }
        await setup.restoreSpeechModel()
        await setup.refreshModels()
        await setup.warmUp()
    }

    /// Stop first, then let go of the keyboard and microphone.
    public func shutDown() async {
        session.stop()
        watching?.cancel()
        listening?.cancel()
        _ = shortcuts.setWrite(false)
        shortcuts.setEscape(false)
        await services.hotkey.stopListening()
        await services.speech.cancel()
    }

    private func applySetup() {
        setup.writeShortcutActive = shortcuts.setWrite(setup.writeShortcut && setup.welcomed) && setup.writeShortcut
        if listening != nil {
            Task { await services.hotkey.selectKey(setup.talkKey) }
        }
        listenIfAllowed()
    }

    /// Start monitoring only when it has a purpose and macOS has already allowed it.
    private func listenIfAllowed() {
        guard listening == nil, setup.welcomed, setup.permissions[.inputMonitoring] == .granted else { return }
        listening = Task { [weak self, hotkey = services.hotkey] in
            guard let handler = self?.session.interruptHandler, let key = self?.setup.talkKey else { return }
            await hotkey.selectKey(key)
            do {
                let events = try await hotkey.listen(interrupt: handler)
                self?.setup.keyboardProblem = nil
                self?.setup.keyboardWatched = true
                for await event in events { self?.session.handle(event) }
            } catch {
                // Say why. The settings page offers another attempt and explains when a restart is needed.
                self?.setup.keyboardProblem = error as? FreeglideError ?? .unavailable
            }
            self?.setup.keyboardWatched = false
            self?.listening = nil
        }
    }

    /// From the button next to the explanation. Reads the permission again first.
    package func retryKeyboard() async {
        await setup.refreshPermissions()
        guard listening == nil else { return }
        setup.keyboardProblem = nil
        listenIfAllowed()
    }

    // MARK: Windows

    /// A click in the Dock or Finder must always show something. The menu bar icon alone is easy to miss.
    public func showMainWindow() {
        if setup.welcomed { openSettings(router.section) } else { openWelcome() }
    }

    package func openSettings(_ section: SettingsSection = .general) {
        router.section = section
        open(AppStrings.settingsTitle, \.settingsWindow) { app in
            app.makeWindow(AppStrings.settingsTitle, size: CGSize(width: 760, height: 560),
                           resizable: true, SettingsView(app: app))
        }
    }

    package func openWelcome() {
        open(AppStrings.welcomeTitle, \.welcomeWindow) { app in
            app.makeWindow(AppStrings.welcomeTitle, size: CGSize(width: 560, height: 560),
                           resizable: false, WelcomeView(app: app, model: WelcomeModel()))
        }
    }

    package func closeWelcome() {
        if let welcomeWindow { welcomeWindow.close() } else { setup.finishWelcome() }
    }

    /// macOS puts the windows of a menu bar app in the space of the app in front, even when that app is in
    /// full screen. An ordinary app gets its windows on the desktop, but only those created after the change
    /// has taken effect. So become ordinary first, wait, and then create the window.
    private func open(_ key: String, _ slot: ReferenceWritableKeyPath<AppController, NSWindow?>,
                      _ make: @escaping @MainActor (AppController) -> NSWindow) {
        if let window = self[keyPath: slot] { return present(window) }
        guard opening[key] == nil else { return }
        let wasOrdinary = NSApplication.shared.activationPolicy() == .regular
        NSApplication.shared.setActivationPolicy(.regular)
        opening[key] = Task { [weak self] in
            if !wasOrdinary { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled, let self else { return }
            opening[key] = nil
            let window = make(self)
            self[keyPath: slot] = window
            closing[key] = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
                .sink { [weak self] _ in self?.closed(key, slot) }
            present(window)
        }
    }

    /// A closed window is let go, so the next one is created on the desktop again.
    private func closed(_ key: String, _ slot: ReferenceWritableKeyPath<AppController, NSWindow?>) {
        closing[key] = nil
        self[keyPath: slot] = nil
        // The close button skips the rest of the welcome, exactly like Ferdig.
        if key == AppStrings.welcomeTitle { setup.finishWelcome() }
        if settingsWindow == nil, welcomeWindow == nil, opening.isEmpty {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    private func makeWindow(_ title: String, size: CGSize, resizable: Bool, _ view: some View) -> NSWindow {
        let host = NSHostingController(rootView: view)
        // The window decides its own size. Otherwise a tall page could stretch it past the screen.
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: resizable ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                                                   : [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(size)
        if resizable { window.contentMinSize = CGSize(width: 660, height: 460) }
        window.center()
        return window
    }

    private func present(_ window: NSWindow) {
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        // macOS may decline the activation at launch. The window should still be visible.
        window.orderFrontRegardless()
        watchPermissions()
    }

    /// macOS does not announce a changed permission. Poll passively, only while a setup window is open.
    private func watchPermissions() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled, let self, settingsWindow?.isVisible == true || welcomeWindow?.isVisible == true {
                await setup.refreshPermissions()
                if settingsWindow?.isVisible == true { await setup.refreshSkillAccess() }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.watching = nil
        }
    }

    /// Opens the right list after a click. The person makes the change.
    package func openSystemSettings(for permission: Permission) {
        let pane = switch permission {
        case .accessibility: "Privacy_Accessibility"
        case .microphone: "Privacy_Microphone"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    package func openSystemSettings(for permission: SkillPermission) {
        let pane = switch permission {
        case .calendar: "Privacy_Calendars"
        case .reminders: "Privacy_Reminders"
        case .automation: "Privacy_Automation"
        case .screenRecording: "Privacy_ScreenCapture"
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Only from the button in Settings, and never while a command runs.
    package func request(_ permission: SkillPermission) async {
        await setup.request(permission, busy: session.isWorking)
    }
}

extension SessionModel {
    /// Connect the panel without giving it access to the rest of the model.
    package var actions: OverlayActions {
        var actions = OverlayActions()
        actions.stop = { [weak self] in self?.stop() }
        actions.submit = { [weak self] in self?.submit($0) }
        actions.dismiss = { [weak self] in self?.escape() }
        actions.approve = { [weak self] in self?.approve($0, answer: $1) }
        actions.decline = { [weak self] in self?.decline($0) }
        actions.follow = { [weak self] in self?.follow($0) }
        return actions
    }

    /// Clicking another window closes the field, since its target may no longer be in front.
    package func keyboardLost() {
        if case .composing(ready: true) = overlay.phase { dismiss() }
    }
}
