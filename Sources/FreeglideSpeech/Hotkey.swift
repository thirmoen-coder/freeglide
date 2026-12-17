import CoreGraphics
import Foundation
import FreeglideCore
import Synchronization

/// Only categories cross the tap boundary. No key values or text are retained.
package struct KeyInput: Sendable {
    package enum Kind: Sendable {
        case talk(Bool, TalkKey = .rightOption), escape, external, click(ownWindow: Bool), lostTap
        /// A key, scroll or secondary click aimed at this app's own panel. It cannot change another app.
        case own
        /// A modifier pressed or released alone. It has no effect in another app until a key follows.
        case modifier
    }
    let kind: Kind
    let marker: Int64
    let repeated: Bool
    let uptimeNS: UInt64

    package init(_ kind: Kind, marker: Int64 = 0, repeated: Bool = false, uptimeNS: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        self.uptimeNS = uptimeNS
        self.kind = kind
        self.marker = marker
        self.repeated = repeated
    }
}

extension KeyInput {
    // Device-specific masks distinguish the two sides when both keys are held.
    package static func modifier(_ code: Int64, flags: CGEventFlags) -> Kind {
        let mask: UInt64
        let key: TalkKey
        switch code {
        case 61: mask = 0x40; key = .rightOption
        case 54: mask = 0x10; key = .rightCommand
        case 63: mask = CGEventFlags.maskSecondaryFn.rawValue; key = .function
        default: return .modifier
        }
        let down = flags.rawValue & mask != 0
        let other = flags.rawValue & (0x207f | CGEventFlags.maskSecondaryFn.rawValue) & ~mask
        if down && other != 0 { return .external }
        return .talk(down, key)
    }
}

extension KeyInput {
    /// One event from the session tap as a category. Nil for an auto-repeated key.
    /// Esc is always Esc. Everything aimed at another process, a system dialog included, is that process's input.
    package static func classify(_ type: CGEventType, _ event: CGEvent, own: Int64) -> Kind? {
        let mine = event.getIntegerValueField(.eventTargetUnixProcessID) == own
        switch type {
        case .flagsChanged:
            return modifier(event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
        case .keyDown:
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 { return .escape }
            return mine ? .own : .external
        case .leftMouseDown, .leftMouseDragged: return .click(ownWindow: mine)
        default: return mine ? .own : .external
        }
    }
}

/// Set by the app while an approval card waits for an answer, read on the keyboard thread.
/// While it is set, a modifier alone does not count as the person taking over.
package final class ApprovalWait: Sendable {
    private let open = Mutex(false)
    package init() {}
    package var isOpen: Bool { open.withLock { $0 } }
    package func set(_ value: Bool) { open.withLock { $0 = value } }
}

package typealias KeySink = @Sendable (KeyInput) -> Void
package protocol KeySource: Sendable {
    func register(_ receive: @escaping KeySink) throws -> any KeyRegistration
}

package protocol KeyRegistration: Sendable {
    func close()
}

public actor GlobalHotkey: HotkeySource {
    private let source: any KeySource
    private var key: TalkKey = .rightOption
    public func selectKey(_ key: TalkKey) async {
        self.key = key
        active?.0.select(key)
    }
    private var active: (KeyFilter, any KeyRegistration)?

    private let waiting: ApprovalWait

    public init() { self.init(source: QuartzKeys(), waiting: ApprovalWait()) }
    package init(waiting: ApprovalWait) { self.init(source: QuartzKeys(), waiting: waiting) }
    package init(source: any KeySource, waiting: ApprovalWait = ApprovalWait()) {
        self.source = source
        self.waiting = waiting
    }

    public func listen(interrupt: @escaping @Sendable () -> Void) throws -> AsyncStream<HotkeyEvent> {
        guard active == nil else { throw FreeglideError.busy }
        let pair = AsyncStream<HotkeyEvent>.makeStream(bufferingPolicy: .bufferingNewest(32))
        let filter = KeyFilter(pair.continuation, waiting: waiting, interrupt: interrupt)
        filter.select(key)
        pair.continuation.onTermination = { [weak self, weak filter] _ in
            if let filter { Task { await self?.remove(filter) } }
        }
        do {
            let registration = try source.register { filter.receive($0) }
            active = (filter, registration)
            return pair.stream
        } catch {
            filter.finish()
            throw error
        }
    }

    private func remove(_ filter: KeyFilter) {
        if active?.0 === filter { stopListening() }
    }

    public func stopListening() {
        guard let (filter, registration) = active else { return }
        active = nil
        filter.finish()
        registration.close()
    }

    deinit {
        active?.0.finish()
        active?.1.close()
    }
}

private final class KeyFilter: Sendable {
    private struct State {
        var key = TalkKey.rightOption
        var pending: UUID?
        var held = false
        var speaking = false
        var closed = false
    }
    private let state = Mutex(State())
    private let output: AsyncStream<HotkeyEvent>.Continuation
    private let waiting: ApprovalWait
    private let interrupt: @Sendable () -> Void

    init(_ output: AsyncStream<HotkeyEvent>.Continuation, waiting: ApprovalWait,
         interrupt: @escaping @Sendable () -> Void) {
        self.output = output
        self.waiting = waiting
        self.interrupt = interrupt
    }

    func select(_ key: TalkKey) {
        state.withLock { value in
            guard value.key != key else { return }
            value.key = key
            value.pending = nil
            value.held = false
            if value.speaking {
                value.speaking = false
                interrupt()
                emit(.takeover, &value)
            }
        }
    }

    private func emit(_ event: HotkeyEvent, _ value: inout State) {
        if case .dropped = output.yield(event) {
            interrupt()
            value.closed = true
            output.finish()
        }
    }

    private func activate(_ id: UUID, at time: UInt64) {
        state.withLock { value in
            guard !value.closed, value.pending == id, value.held else { return }
            value.pending = nil
            value.speaking = true
            emit(HotkeyEvent(.down, uptimeNS: time), &value)
        }
    }

    func receive(_ input: KeyInput) {
        guard input.marker != InputMarker.synthetic, !input.repeated else { return }
        state.withLock { value in
            guard !value.closed else { return }
            switch input.kind {
            case .talk(let down, let key) where key == value.key:
                guard down != value.held else { return }
                value.held = down
                value.pending = nil
                if down {
                    let id = UUID()
                    value.pending = id
                    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(250)) {
                        [weak self] in self?.activate(id, at: input.uptimeNS)
                    }
                } else if value.speaking {
                    value.speaking = false
                    emit(HotkeyEvent(.up, uptimeNS: input.uptimeNS), &value)
                }
                return
            // Nothing here can reach another app. While the talk key is held, it still means a chord.
            case .click(ownWindow: true) where !value.held, .own where !value.held: return
            // Reading a card may take Shift, Option or the other talk key. Only a key that follows takes over.
            case .modifier where !value.held && waiting.isOpen, .talk where !value.held && waiting.isOpen: return
            case .lostTap: value.held = false
            default: break
            }
            value.pending = nil
            value.speaking = false
            interrupt()
            let kind: HotkeyEvent.Kind
            if case .escape = input.kind { kind = .escape } else { kind = .takeover }
            emit(HotkeyEvent(kind, uptimeNS: input.uptimeNS), &value)
        }
    }

    func finish() {
        state.withLock { value in
            guard !value.closed else { return }
            value.closed = true
            if value.speaking { interrupt() }
            output.finish()
        }
    }
}

private struct QuartzKeys: KeySource {
    func register(_ receive: @escaping KeySink) throws -> any KeyRegistration {
        guard CGPreflightListenEventAccess() else { throw FreeglideError.permissionDenied }
        let listener = TapLoop(receive)
        try listener.start()
        return listener
    }
}

/// A dedicated run loop keeps Esc independent of MainActor, inference and model IO.
/// The thread retains its callback context until after the port has been invalidated.
private final class TapLoop: KeyRegistration {
    private let receive: KeySink
    private let started = DispatchSemaphore(value: 0)
    private let ended = DispatchSemaphore(value: 0)
    private let loop = Mutex<CFRunLoop?>(nil)
    private let stopped = StopSignal()
    private static let mask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown,
                               .otherMouseDown, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                               .scrollWheel].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

    init(_ receive: @escaping KeySink) { self.receive = receive }

    func start() throws {
        Thread.detachNewThread { [self] in run() }
        started.wait()
        guard loop.withLock({ $0 != nil }) else { throw FreeglideError.unavailable }
    }

    func close() {
        stopped.stop()
        let running = loop.withLock { current in
            guard let current else { return false }
            CFRunLoopStop(current)
            return true
        }
        if running { ended.wait() }
    }

    private func run() {
        defer { ended.signal() }
        // Observe after session annotation so target PID is available for panel clicks.
        guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap,
            options: .listenOnly, eventsOfInterest: Self.mask, callback: { _, type, event, context in
                if let context {
                    Unmanaged<TapLoop>.fromOpaque(context).takeUnretainedValue().handle(type, event)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0), let current = CFRunLoopGetCurrent()
        else { started.signal(); return }
        CFRunLoopAddSource(current, source, .defaultMode)
        CGEvent.tapEnable(tap: port, enable: true)
        loop.withLock { $0 = CFRunLoopGetCurrent() }
        started.signal()
        while !stopped.isStopped {
            autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 0.25, false) }
            if !CGEvent.tapIsEnabled(tap: port), !stopped.isStopped {
                CGEvent.tapEnable(tap: port, enable: true)
            }
        }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(current, source, .defaultMode)
        CFMachPortInvalidate(port)
        loop.withLock { $0 = nil }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            receive(KeyInput(.lostTap))
            return
        }
        let marker = event.getIntegerValueField(.eventSourceUserData)
        guard marker != InputMarker.synthetic,
              let kind = KeyInput.classify(type, event, own: Int64(getpid())) else { return }
        receive(KeyInput(kind, marker: marker, uptimeNS: event.timestamp))
    }
}
