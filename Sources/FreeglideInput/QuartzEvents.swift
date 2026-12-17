import AppKit
import CoreGraphics
import Darwin
import FreeglideCore

// A recording transport sees the finished Quartz events, including their flags and marker.
// CGEvent references stay on the main actor and never cross a suspension point.
package protocol EventTransport: Sendable {
    @MainActor func isVisible(_ point: CGPoint) -> Bool
    @MainActor func preflight(_ binding: WindowBinding) throws
    @MainActor func post(_ event: CGEvent, to pid: Int32)
}

struct QuartzEvents: EventTransport {
    @MainActor func isVisible(_ point: CGPoint) -> Bool {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        return CGGetDisplaysWithPoint(point, 1, &display, &count) == .success && count == 1
            && CGDisplayIsActive(display) != 0 && CGDisplayBounds(display).contains(point)
    }

    @MainActor func preflight(_ binding: WindowBinding) throws {
        guard CGPreflightPostEventAccess() else { throw FreeglideError.permissionDenied }
        try checkFrontProcess(binding)
    }

    @MainActor func post(_ event: CGEvent, to pid: Int32) {
        event.postToPid(pid)
    }
}

// Match the kernel start time used by the AX owner, including a reused PID.
@MainActor func checkFrontProcess(_ binding: WindowBinding) throws {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    guard let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated,
          front.processIdentifier == binding.pid, front.bundleIdentifier == binding.bundleID,
          proc_pidinfo(binding.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
          info.pbi_pid == UInt32(binding.pid), info.pbi_start_tvsec > 0,
          info.pbi_start_tvusec < 1_000_000,
          info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec == binding.launchedAt
    else { throw FreeglideError.staleTarget }
}

enum Gesture: Sendable {
    case shortcut(Shortcut)
    case text(String)
    case click(CGPoint)
    case scroll(Direction, CGPoint)

    var point: CGPoint? {
        switch self {
        case .click(let point), .scroll(_, let point): point
        case .shortcut, .text: nil
        }
    }
}

struct EventDelivery: Sendable {
    let events: any EventTransport
    let keyboard: any KeyboardLayout

    @MainActor func send(_ gesture: Gesture, permit: ExecutionPermit, first: Bool) throws {
        try checkRunning(permit)
        guard let source = CGEventSource(stateID: .privateState) else { throw FreeglideError.unavailable }
        let down: CGEvent
        let up: CGEvent?
        var flags: CGEventFlags = []
        switch gesture {
        case .shortcut(let shortcut):
            let key = try keyboard.current().stroke(for: shortcut)
            flags = key.flags
            (down, up) = try keys(source, code: key.code)
        case .text(let chunk):
            let (press, release) = try keys(source, code: 0)
            let units = Array(chunk.utf16)
            press.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            // Abort on any truncation before issuing even the first key down.
            var length = 0
            var actual = [UniChar](repeating: 0, count: units.count)
            press.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length,
                                           unicodeString: &actual)
            guard length == units.count, actual == units else { throw FreeglideError.unsupported }
            // A nil pointer restores the layout's default character on this SDK.
            // Provide a non-null buffer of logical length zero for the release.
            release.keyboardSetUnicodeString(stringLength: 0, unicodeString: [0])
            release.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
            guard length == 0 else { throw FreeglideError.unsupported }
            (down, up) = (press, release)
        case .click(let point):
            guard let press = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                      mouseCursorPosition: point, mouseButton: .left),
                  let release = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                                        mouseCursorPosition: point, mouseButton: .left)
            else { throw FreeglideError.unavailable }
            press.setIntegerValueField(.mouseEventClickState, value: 1)
            release.setIntegerValueField(.mouseEventClickState, value: 1)
            (down, up) = (press, release)
        case .scroll(let direction, let point):
            let vertical: Int32 = direction == .up ? 1 : (direction == .down ? -1 : 0)
            let horizontal: Int32 = direction == .left ? 1 : (direction == .right ? -1 : 0)
            guard let wheel = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                                      wheel1: vertical, wheel2: horizontal, wheel3: 0)
            else { throw FreeglideError.unavailable }
            wheel.location = point
            (down, up) = (wheel, nil)
        }
        for event in [down, up].compactMap({ $0 }) {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: InputMarker.synthetic)
        }
        if let point = gesture.point, !events.isVisible(point) { throw FreeglideError.staleTarget }
        let binding = permit.proposal.snapshot.binding
        try events.preflight(binding)
        try checkRunning(permit)
        if first { try permit.beginDispatch() }
        events.post(down, to: binding.pid)
        // The pair is one synchronous gesture. Cleanup always goes to the original PID,
        // even if cancellation arrives inside post. No modifiers are held separately.
        defer { if let up { events.post(up, to: binding.pid) } }
        try checkRunning(permit)
    }

    @MainActor private func keys(_ source: CGEventSource, code: CGKeyCode) throws -> (CGEvent, CGEvent) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { throw FreeglideError.unavailable }
        return (down, up)
    }
}
