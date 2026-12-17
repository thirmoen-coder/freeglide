import CoreGraphics
import Foundation
import FreeglideCore

/// Reads one real window with the same code as the app, and reports counts and times.
/// Used by Tools/Probe. The transport refuses every action, and no text leaves this type.
package struct WindowProbe: Sendable {
    package struct Report: Sendable {
        package fileprivate(set) var error: FreeglideError?
        package fileprivate(set) var milliseconds = 0.0
        package fileprivate(set) var stats = ReadStatistics()
        /// Nothing was read on purpose: a blocked app, or no window.
        package fileprivate(set) var sealed = false
        package fileprivate(set) var hasWindow = true
        package fileprivate(set) var restricted = false
        package fileprivate(set) var incomplete = false
        package fileprivate(set) var focusKnown = false
        /// Named controls that a command can reach, and how many have a name of their own.
        package fileprivate(set) var controls = 0
        package fileprivate(set) var unique = 0
        package fileprivate(set) var scrollAreas = 0
        /// The check right before a press. Nil when the window has no unique control.
        package fileprivate(set) var recheck: FreeglideError??
        package fileprivate(set) var recheckMilliseconds = 0.0
        /// macOS finds elements by position only in windows on the desktop that is shown.
        package fileprivate(set) var onScreen = false
        /// The check right before scrolling, with a lookup in the middle of the area.
        package fileprivate(set) var scroll: FreeglideError??

        package var succeeded: Bool { error == nil && !sealed && !restricted }
    }

    private let pid: pid_t
    package init(pid: pid_t) { self.pid = pid }

    /// Blocks. Call off the main thread.
    package func read() -> Report {
        let session = Session(SystemAX(observing: pid), lifetime: .seconds(25))
        var report = Report()
        func gate() -> AXDeadline { AXDeadline(.milliseconds(1_400)) }
        func timed(_ body: () throws -> Void) -> (FreeglideError?, Double) {
            let start = ContinuousClock.now
            var failure: FreeglideError?
            do { try body() } catch { failure = error as? FreeglideError ?? .unavailable }
            return (failure, start.duration(to: .now) / .milliseconds(1))
        }
        var screen: ScreenSnapshot?
        let reading = timed { screen = try session.snapshot(session.frontmost(), gate()) }
        (report.error, report.milliseconds) = reading
        guard let screen, let tree = session.record?.before else { return report }
        report.stats = tree.stats
        report.sealed = tree.seal != nil
        report.hasWindow = tree.seal != .noWindow
        report.restricted = tree.restricted
        report.incomplete = tree.incomplete
        report.focusKnown = tree.focus != nil
        report.scrollAreas = screen.elements.count { $0.role == .scrollArea }
        guard report.succeeded else { return report }

        let names = screen.elements.filter {
            [.button, .link, .checkbox, .tab].contains($0.role) && !$0.isProtected && $0.isEnabled
                && !Matching.key($0.label).isEmpty
        }
        report.controls = names.count
        let alone = names.filter {
            Matching.find(ElementQuery(label: $0.label), in: screen) == .unique($0)
        }
        report.unique = alone.count
        if let first = alone.first(where: { !Restrictions.sensitive($0.label) }) {
            let step = PlanStep(.press(ElementQuery(label: first.label)), expecting: .activationObserved)
            (report.recheck, report.recheckMilliseconds) = timed {
                let proposal = try session.prepare(step, screen, gate())
                guard proposal.consequence == nil else { return }
                try session.validate(proposal, nil, gate())
            }
        }
        report.onScreen = isShown(tree.nodes[tree.front.window]?.facts.frame)
        if report.scrollAreas > 0, report.onScreen {
            report.scroll = timed {
                let again = try session.snapshot(session.frontmost(), gate())
                let step = PlanStep(.scroll(.down, count: 1), expecting: .scrolled)
                let proposal = try session.prepare(step, again, gate())
                guard let frame = proposal.target?.frame else { throw FreeglideError.noMatch }
                try session.validate(proposal, CGPoint(x: frame.midX, y: frame.midY), gate())
            }.0
        }
        return report
    }

    /// Compares sizes and positions only. Needs no permission to record the screen.
    private func isShown(_ frame: CGRect?) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let shown = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.map { abs($0.minX - shown.minX) < 2 && abs($0.minY - shown.minY) < 2
                && abs($0.width - shown.width) < 2 && abs($0.height - shown.height) < 2 } ?? false
        }
    }
}
