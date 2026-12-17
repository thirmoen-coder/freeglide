import Combine
import Foundation
import FreeglideCore
import FreeglideSkills
import FreeglideSpeech

/// Writing is always available. Voice adds to it.
package enum InputMode: String, Sendable, CaseIterable { case text, voice }

/// The few choices that survive a restart. No commands, names or window data.
@MainActor
package protocol PreferenceStore: AnyObject {
    var mode: InputMode { get set }
    var welcomed: Bool { get set }
    var writeShortcut: Bool { get set }
    var talkKey: TalkKey { get set }
    var speechModel: SpeechModel { get set }
}

@MainActor
final class SystemPreferences: PreferenceStore {
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var mode: InputMode {
        get { defaults.string(forKey: "inputMode").flatMap(InputMode.init) ?? .text }
        set { defaults.set(newValue.rawValue, forKey: "inputMode") }
    }
    var welcomed: Bool {
        get { defaults.bool(forKey: "welcomed") }
        set { defaults.set(newValue, forKey: "welcomed") }
    }
    var writeShortcut: Bool {
        get { defaults.object(forKey: "writeShortcut") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "writeShortcut") }
    }
    var talkKey: TalkKey {
        get { defaults.string(forKey: "talkKey").flatMap(TalkKey.init) ?? .rightOption }
        set { defaults.set(newValue.rawValue, forKey: "talkKey") }
    }
    var speechModel: SpeechModel {
        get { defaults.string(forKey: "speechModel").flatMap(SpeechModel.init) ?? .small }
        set { defaults.set(newValue.rawValue, forKey: "speechModel") }
    }
}

/// In-memory preferences for checks and previews.
@MainActor
package final class MemoryPreferences: PreferenceStore {
    package var mode: InputMode
    package var welcomed: Bool
    package var writeShortcut = true
    package var talkKey = TalkKey.rightOption
    package var speechModel = SpeechModel.small
    package init(mode: InputMode = .text, welcomed: Bool = false) {
        self.mode = mode
        self.welcomed = welcomed
    }
}

/// Choices, permissions and local models. Reading is passive, and every request starts with a named button.
@MainActor
public final class SetupModel: ObservableObject {
    @Published package private(set) var mode: InputMode
    @Published package private(set) var speechModel: SpeechModel
    @Published package private(set) var permissions: [Permission: PermissionState] = [:]
    /// Access for skills. Read without prompts when Settings opens.
    @Published package private(set) var skillAccess: [SkillPermission: SkillAccessState] = [:]
    @Published package private(set) var askingSkill: SkillPermission?
    @Published package private(set) var speech: SpeechStatus?
    @Published package private(set) var planner: ModelStatus?
    @Published package private(set) var downloadProblem: FreeglideError?
    @Published package private(set) var asking: Permission?
    @Published package private(set) var isDownloading = false
    @Published package internal(set) var keyboardWatched = false
    /// Why the talk key could not be followed, when macOS said no or the tap could not start.
    @Published package internal(set) var keyboardProblem: FreeglideError?
    @Published package internal(set) var writeShortcutActive = false
    @Published package var talkKey: TalkKey {
        didSet {
            preferences.talkKey = talkKey
            changed()
        }
    }
    @Published package var writeShortcut: Bool {
        didSet {
            preferences.writeShortcut = writeShortcut
            changed()
        }
    }

    /// The controller reacts to a changed choice or permission.
    package var changed: @MainActor () -> Void = {}

    private let services: AppServices
    private let preferences: any PreferenceStore
    private var download: Task<Void, Never>?
    private var downloadID = UUID()

    package init(services: AppServices, preferences: any PreferenceStore) {
        self.services = services
        self.preferences = preferences
        talkKey = preferences.talkKey
        mode = preferences.mode
        speechModel = preferences.speechModel
        writeShortcut = preferences.writeShortcut
    }

    package var welcomed: Bool { preferences.welcomed }
    package func finishWelcome() {
        preferences.welcomed = true
        changed()
    }

    /// Microphone and keyboard access are only relevant for speech. Screen recording is never used.
    package var relevantPermissions: [Permission] {
        mode == .voice ? [.accessibility, .microphone, .inputMonitoring] : [.accessibility, .inputMonitoring]
    }

    package var canAct: Bool { permissions[.accessibility] == .granted }

    package var speechEntry: SessionModel.SpeechEntry {
        guard mode == .voice else { return .off }
        guard permissions[.microphone] == .granted else {
            return .problem(ResultNote(.failed, AppStrings.microphoneMissing, AppStrings.microphoneMissingDetail,
                                       remedy: .permissions))
        }
        switch speech {
        case .ready: return .ready
        case .backendMissing?:
            return .problem(ResultNote(.question, AppStrings.speechModel, AppStrings.explanation(.backendMissing),
                                       remedy: .rewrite))
        case nil:
            return .problem(ResultNote(.question, AppStrings.speechModel, AppStrings.speechChecking, remedy: .rewrite))
        case .modelMissing?, .downloading?:
            return .problem(ResultNote(.question, AppStrings.speechModel,
                                       AppStrings.explanation(speech ?? .modelMissing), remedy: .speechModel))
        }
    }

    package var planningNote: String? {
        guard let planner, planner != .available else { return nil }
        return AppStrings.explanation(planner)
    }

    package func choose(_ mode: InputMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        preferences.mode = mode
        changed()
        if mode == .voice { prepareSpeech() }
    }

    /// Load the chosen model in the background, so the first command after a download, a model change
    /// or switching to speech does not wait for it. Never opens the microphone.
    package private(set) var preparing: Task<Void, Never>?
    private func prepareSpeech() {
        guard mode == .voice, speech == .ready else { return }
        preparing = Task { [speech = services.speech] in try? await speech.prepare() }
    }

    // MARK: Passive status

    package func refreshPermissions() async {
        var next: [Permission: PermissionState] = [:]
        for permission in Permission.allCases { next[permission] = await services.permissions.status(permission) }
        guard next != permissions else { return }
        permissions = next
        changed()
    }

    /// Cheap, and the model may become ready long after launch.
    package func refreshPlanner() async {
        let status = await services.planner.status()
        if planner != status { planner = status }
    }

    /// Verifying a model file reads all of it. Call on launch and after a change, not in a loop.
    package func refreshModels() async {
        await refreshPlanner()
        guard !isDownloading else { return }
        let status = await services.speech.status()
        if !isDownloading { speech = status }
    }

    /// Restore the chosen model before its status is read.
    package func restoreSpeechModel() async {
        try? await services.speechModels?.select(speechModel)
    }

    /// Load what the person has already chosen and downloaded. Never opens the microphone.
    package func warmUp() async {
        if planner == .available { await services.planner.prewarm() }
        if mode == .voice, speech == .ready { try? await services.speech.prepare() }
    }

    // MARK: Explicit requests

    /// One permission at a time, from its own button.
    package func request(_ permission: Permission) async {
        guard asking == nil, askingSkill == nil else { return }
        asking = permission
        let state = await services.permissions.request(permission)
        asking = nil
        guard permissions[permission] != state else { return }
        permissions[permission] = state
        changed()
    }

    package var offersSkillAccess: Bool { services.skillAccess != nil }

    package func refreshSkillAccess() async {
        guard let control = services.skillAccess else { return }
        var next: [SkillPermission: SkillAccessState] = [:]
        for permission in SkillPermission.allCases { next[permission] = await control.state(permission) }
        guard next != skillAccess else { return }
        skillAccess = next
        changed()
    }

    /// One at a time, from its own button. A request while a command runs is refused, so
    /// a click in the system prompt can never be what stops it.
    package func request(_ permission: SkillPermission, busy: Bool) async {
        guard !busy, asking == nil, askingSkill == nil, let control = services.skillAccess,
              skillAccess[permission] == .notDetermined else { return }
        askingSkill = permission
        let state = await control.request(permission)
        askingSkill = nil
        guard skillAccess[permission] != state else { return }
        skillAccess[permission] = state
        changed()
    }

    package var offersModelChoice: Bool { services.speechModels != nil && speech != .backendMissing }

    package func choose(_ model: SpeechModel) async {
        guard model != speechModel, !isDownloading, let control = services.speechModels else { return }
        do {
            try await control.select(model)
            speechModel = model
            preferences.speechModel = model
            downloadProblem = nil
            speech = nil
            await refreshModels()
            changed()
            prepareSpeech()
        } catch {
            downloadProblem = error as? FreeglideError ?? .unavailable
        }
    }

    package func startDownload() {
        guard !isDownloading, speech == .modelMissing else { return }
        isDownloading = true
        downloadProblem = nil
        let id = UUID()
        downloadID = id
        speech = .downloading(received: 0, total: speechModel.byteCount)
        let progress: @Sendable (SpeechStatus) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in self?.advance(update, id) }
        }
        download = Task { [speech = services.speech] in
            do {
                try await speech.download(progress: progress)
                await endDownload(id, problem: nil)
            } catch {
                await endDownload(id, problem: error as? FreeglideError ?? .downloadFailed)
            }
        }
    }

    /// The partial file stays private, so the next attempt can continue from it.
    package func cancelDownload() { download?.cancel() }

    private func advance(_ update: SpeechStatus, _ id: UUID) {
        // Progress hops may arrive late or out of order. It only moves forward.
        guard isDownloading, id == downloadID, case .downloading(let received, let total) = update,
              case .downloading(let shown, _) = speech, received >= shown, total > 0 else { return }
        speech = update
    }

    private func endDownload(_ id: UUID, problem: FreeglideError?) async {
        guard id == downloadID else { return }
        isDownloading = false
        downloadProblem = problem == .cancelled || download?.isCancelled == true ? nil : problem
        download = nil
        await refreshModels()
        changed()
        prepareSpeech()
    }
}
