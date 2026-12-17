import AppKit
import CoreGraphics
@preconcurrency import EventKit
import FreeglideCore

/// Native permissions that skills need. A command never shows a system prompt:
/// a click in the prompt is input in another app and would stop the run. The app
/// asks in its own step (settings or onboarding) through `request`, and the
/// command explains what is missing and is given again afterwards.
package enum SkillPermission: String, CaseIterable, Sendable {
    case calendar, reminders, automation, screenRecording
}

package enum SkillAccessState: Sendable, Equatable {
    case granted
    /// macOS has not asked yet. `request` can show the prompt.
    case notDetermined
    /// The user said no, or a profile blocks it. Only System Settings can change it.
    case denied
    /// This build cannot use it, for example because a usage text is missing.
    case unavailable
}

package enum SkillAccess {
    static let usageKeys: [SkillPermission: String] = [
        .calendar: "NSCalendarsFullAccessUsageDescription",
        .reminders: "NSRemindersFullAccessUsageDescription",
        .automation: "NSAppleEventsUsageDescription"
    ]

    static func hasUsageText(_ permission: SkillPermission) -> Bool {
        guard let key = usageKeys[permission] else { return true }
        return (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.isEmpty == false
    }

    /// Never shows a prompt.
    package static func state(_ permission: SkillPermission) -> SkillAccessState {
        guard hasUsageText(permission) else { return .unavailable }
        switch permission {
        case .calendar, .reminders:
            switch EKEventStore.authorizationStatus(for: permission == .calendar ? .event : .reminder) {
            case .fullAccess: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .automation: return SystemAppearance.consent(ask: false)
        case .screenRecording: return CGPreflightScreenCaptureAccess() ? .granted : .notDetermined
        }
    }

    /// The Automation question needs System Events to run. Without it macOS answers -600 and shows nothing,
    /// so `start` runs first. `ask` blocks while the prompt is open and never runs on the main thread.
    package static func askAutomation(start: @Sendable () async -> Void,
                                      ask: @escaping @Sendable () -> SkillAccessState) async -> SkillAccessState {
        await start()
        return await Task.detached { ask() }.value
    }

    /// Shows the system prompt when macOS allows it. Call only from a separate
    /// step in the app, never while a command runs.
    package static func request(_ permission: SkillPermission) async -> SkillAccessState {
        let current = state(permission)
        guard current == .notDetermined else { return current }
        switch permission {
        case .calendar, .reminders:
            let store = EKEventStore()
            let granted = (try? await (permission == .calendar
                ? store.requestFullAccessToEvents() : store.requestFullAccessToReminders())) ?? false
            return granted ? .granted : .denied
        case .automation:
            return await askAutomation(start: { await SystemAppearance.ensureRunning() },
                                       ask: { SystemAppearance.consent(ask: true) })
        case .screenRecording:
            return CGRequestScreenCaptureAccess() ? .granted : .denied
        }
    }
}
