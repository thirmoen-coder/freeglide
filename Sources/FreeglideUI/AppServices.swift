import FreeglideCore
import FreeglideLanguage
import FreeglideAccessibility
import FreeglideInput
import FreeglideSpeech
import FreeglideThink
import FreeglideAgent
import FreeglideSkills

/// Optional control over which local speech model is used. Never starts a download.
package struct SpeechModelControl: Sendable {
    package let select: @Sendable (SpeechModel) async throws -> Void
    package init(select: @escaping @Sendable (SpeechModel) async throws -> Void) { self.select = select }
}

/// Access that skills need: calendar, reminders, automation and screen recording.
/// `state` never shows a prompt. `request` may, and is called only from a named button
/// in settings, never while a command runs, because a click in a system prompt is input
/// in another app and would stop the run.
package struct SkillAccessControl: Sendable {
    package let state: @Sendable (SkillPermission) async -> SkillAccessState
    package let request: @Sendable (SkillPermission) async -> SkillAccessState
    package init(state: @escaping @Sendable (SkillPermission) async -> SkillAccessState,
                 request: @escaping @Sendable (SkillPermission) async -> SkillAccessState) {
        self.state = state
        self.request = request
    }

    /// Apple Events consent can block, so it is read off the main thread.
    package static let live = Self(state: { permission in await Task.detached { SkillAccess.state(permission) }.value },
                                   request: { await SkillAccess.request($0) })
}

/// Composition root. All services have injectable protocol boundaries.
public struct AppServices: Sendable {
    public let agent: any AgentService
    public let desktop: any AccessibilityService
    public let speech: any SpeechService
    public let hotkey: any HotkeySource
    public let planner: any Planner
    public let permissions: any PermissionService
    public let log: any ActivityLog
    public let recipes: any RecipeStore
    package var speechModels: SpeechModelControl?
    /// Shared with the keyboard thread, so a modifier while a card waits is not taken as a takeover.
    package var approvalWait = ApprovalWait()
    /// Nil in tests that do not care. Settings then shows no skill rows.
    package var skillAccess: SkillAccessControl?
    /// True for commands that do not depend on the window in front, such as «åpne YouTube».
    package var worksAnywhere: @Sendable (String) -> Bool = { _ in false }

    public init(agent: any AgentService, desktop: any AccessibilityService, speech: any SpeechService,
                hotkey: any HotkeySource, planner: any Planner, permissions: any PermissionService,
                log: any ActivityLog, recipes: any RecipeStore) {
        self.agent = agent
        self.desktop = desktop
        self.speech = speech
        self.hotkey = hotkey
        self.planner = planner
        self.permissions = permissions
        self.log = log
        self.recipes = recipes
    }

    /// Construct exactly one desktop and share the planner and local store.
    /// Nothing here reads the screen, opens a device, asks for access or touches the network.
    public static func live() -> Self {
        let desktop = Desktop()
        let planner = LocalPlanner()
        let store = LocalStore()
        let speech = LocalSpeech()
        let agent = Coordinator(language: NorwegianLanguage(), desktop: desktop,
                                input: DesktopInput(desktop: desktop), planner: planner,
                                recipes: store, log: store, skills: .live(desktop: desktop))
        let wait = ApprovalWait()
        var services = Self(agent: agent, desktop: desktop, speech: speech, hotkey: GlobalHotkey(waiting: wait),
                            planner: planner, permissions: SystemPermissions(), log: store, recipes: store)
        services.speechModels = SpeechModelControl { try await speech.select($0) }
        services.approvalWait = wait
        services.skillAccess = .live
        services.worksAnywhere = { NorwegianLanguage().worksAnywhere($0) }
        return services
    }
}
