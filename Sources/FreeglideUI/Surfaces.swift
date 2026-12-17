import AppKit
import FreeglideCore

/// Where the session model draws. Replaced by recording fakes in checks.
@MainActor
package protocol OverlaySurface: AnyObject {
    /// Apply the state and its keyboard ownership before returning.
    func render(_ state: OverlayState)
}

@MainActor
package protocol MarkerSurface: AnyObject {
    /// Return true only after the frame around this global Quartz rectangle has been presented.
    func show(_ target: CGRect) async -> Bool
    /// Remove at once, without an animation.
    func hide()
}

@MainActor
package protocol Announcer: AnyObject {
    func say(_ text: String, urgent: Bool)
}

/// VoiceOver feedback for a panel that never takes focus.
@MainActor
final class SystemAnnouncer: Announcer {
    func say(_ text: String, urgent: Bool) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: (urgent ? NSAccessibilityPriorityLevel.high : .medium).rawValue
        ])
    }
}

/// Display names come from the system, never from a window title.
package struct AppNames: Sendable {
    package let running: @Sendable (WindowBinding) -> String?
    package let installed: @Sendable (String) -> String?

    package init(running: @escaping @Sendable (WindowBinding) -> String?,
                 installed: @escaping @Sendable (String) -> String?) {
        self.running = running
        self.installed = installed
    }

    package static let system = AppNames(running: { binding in
        guard let app = NSRunningApplication(processIdentifier: binding.pid),
              app.bundleIdentifier == binding.bundleID else { return nil }
        return app.localizedName
    }, installed: { bundleID in
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    })

    /// Fall back to the identifier. It is less friendly, but never wrong.
    func name(for proposal: PreparedAction) -> String {
        if case .openApp(let id) = proposal.step.action { return name(of: id) }
        let binding = proposal.snapshot.binding
        return SafeText.label(running(binding) ?? binding.bundleID)
    }

    func name(of bundleID: String) -> String { SafeText.label(installed(bundleID) ?? bundleID) }
}

/// How a person said yes. Both answers come from hardware that no program can press for them.
package enum HumanAnswer: Sendable {
    case click(PhysicalClick)
    case hold(PhysicalHold)
}

/// Proof that a person used the mouse or trackpad. Events posted by any process carry its PID,
/// and an accessibility press has no mouse event at all. Neither can construct this value.
package struct PhysicalClick: Sendable {
    package init?(sourcePIDs: [Int64], markers: [Int64]) {
        guard sourcePIDs.count == 2, markers.count == 2, sourcePIDs.allSatisfy({ $0 == 0 }),
              !markers.contains(InputMarker.synthetic) else { return nil }
    }

    @MainActor package init?(down: NSEvent, up: NSEvent) {
        guard down.type == .leftMouseDown, up.type == .leftMouseUp,
              let first = down.cgEvent, let second = up.cgEvent else { return nil }
        let events = [first, second]
        self.init(sourcePIDs: events.map { $0.getIntegerValueField(.eventSourceUnixProcessID) },
                  markers: events.map { $0.getIntegerValueField(.eventSourceUserData) })
    }
}

/// Proof that a person held Space on a physical keyboard while the card had the keyboard.
/// Events posted by any process carry its PID, so VoiceOver, Voice Control, remote control and
/// other programs cannot make one. Return and Enter send things in other apps and never answer a card.
package struct PhysicalHold: Sendable {
    package static let key: UInt16 = 49
    package let started: ContinuousClock.Instant
    package let held: Duration

    fileprivate init(started: ContinuousClock.Instant, now: ContinuousClock.Instant) {
        self.started = started
        held = now - started
    }
}

/// Follows one press of Space in the card. Another key, a release, a modifier or a repeat as a start ends it.
package struct KeyHold: Sendable {
    private var started: ContinuousClock.Instant?

    package init() {}

    package var isHolding: Bool { started != nil }

    /// Return true when this press starts a new hold.
    @discardableResult
    package mutating func press(key: UInt16, sourcePID: Int64, marker: Int64, repeated: Bool, modified: Bool,
                                at time: ContinuousClock.Instant) -> Bool {
        // The same key repeating while held keeps the hold. A repeat can never start one.
        if repeated, key == PhysicalHold.key, !modified, started != nil { return false }
        guard !repeated, !modified, key == PhysicalHold.key, sourcePID == 0,
              marker != InputMarker.synthetic else {
            started = nil
            return false
        }
        started = time
        return true
    }

    package mutating func release() { started = nil }

    /// The hardware state is read again at the end, so a lost key-up cannot leave a stale hold behind.
    package func proof(now: ContinuousClock.Instant, stillDown: Bool) -> PhysicalHold? {
        guard let started, stillDown, now >= started else { return nil }
        return PhysicalHold(started: started, now: now)
    }
}
