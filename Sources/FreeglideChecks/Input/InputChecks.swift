import CoreGraphics
import Foundation
import FreeglideCore
import FreeglideInput

private let frame = CGRect(x: -90, y: 40, width: 80, height: 20)
private let query = ElementQuery(label: "Søk")
private let calculator = "com.apple.calculator"
private let installed = URL(fileURLWithPath: "/Test/Kalkulator.app")

private func proposal(_ action: Action, role: ElementRole = .button, label: String = "Søk",
                      rect: CGRect = frame, focused: Bool = true, enabled: Bool = true,
                      protected: Bool = false, expected: ExpectedEffect? = nil,
                      binding: WindowBinding = Sample().binding, others: [ScreenElement] = []) -> PreparedAction {
    let path: [String]
    if case .menu(let values) = action { path = values } else { path = [] }
    let item = ScreenElement(role: role, label: label, frame: rect, isEnabled: enabled,
                             isProtected: protected, menuPath: path)
    let snapshot = ScreenSnapshot(binding: binding, elements: [item] + others,
                                  focusedID: focused ? item.id : nil)
    let effect: ExpectedEffect
    let target: ScreenElement?
    switch action {
    case .openApp(let id): target = nil; effect = .frontmost(bundleID: id)
    case .write: target = item; effect = .textInserted
    case .scroll: target = item; effect = .scrolled
    case .focus: target = item; effect = .focused
    default: target = item; effect = .activationObserved
    }
    return PreparedAction(step: PlanStep(action, expecting: expected ?? effect), snapshot: snapshot, target: target)
}

private func issue(_ proposal: PreparedAction, risk: RiskLevel = .green,
                   expires: ContinuousClock.Instant = .now + .seconds(10)) throws -> ExecutionPermit {
    let id = UUID()
    if risk == .green {
        return try ExecutionPermit(runID: id, proposal: proposal, risk: risk, stop: StopSignal())
    }
    let approval = Approval(runID: id, proposal: proposal, risk: risk, expiresAt: expires)
    let response = ApprovalResponse(id: approval.id, runID: id, accepted: true)
    return try ExecutionPermit(runID: id, proposal: proposal, risk: risk, stop: StopSignal(),
                               approval: approval, response: response)
}

@MainActor private final class ScreenProbe: AccessibilityService {
    nonisolated let base: FakeAccessibility
    var validations: [CGPoint?] = []
    var nativeCalls = 0
    var prefixes: [String] = []
    var beforeCheck: ((Int) async throws -> Void)?
    var afterInsertion: ((Int) -> Verification)?
    var afterNative: ((ExecutionPermit) throws -> Void)?
    var reportedMenu: [String]?

    init(_ screen: ScreenSnapshot, native: PressResult) {
        base = FakeAccessibility(screen: screen, pressResult: native)
    }

    func frontmost() async throws -> WindowBinding { try await base.frontmost() }
    func snapshot(for binding: WindowBinding) async throws -> ScreenSnapshot { try await base.snapshot(for: binding) }
    nonisolated func match(_ query: ElementQuery, in snapshot: ScreenSnapshot) -> Match {
        base.match(query, in: snapshot)
    }
    func prepare(_ step: PlanStep, in snapshot: ScreenSnapshot) async throws -> PreparedAction {
        try await base.prepare(step, in: snapshot)
    }
    func validate(_ proposal: PreparedAction, at point: CGPoint?) async throws {
        validations.append(point)
        try await beforeCheck?(validations.count)
        if case .menu(let path) = proposal.step.action, reportedMenu != path { throw FreeglideError.staleTarget }
        try await base.validate(proposal, at: point)
    }
    func performNative(_ permit: ExecutionPermit) async -> PressResult {
        nativeCalls += 1
        let result = await base.performNative(permit)
        do { try afterNative?(permit) }
        catch { return .result(.notSent(.unavailable)) }
        return result
    }
    func verifyInsertion(_ proposal: PreparedAction, prefix: String) async -> Verification {
        prefixes.append(prefix)
        if let afterInsertion { return afterInsertion(prefixes.count) }
        return await base.verifyInsertion(proposal, prefix: prefix)
    }
    func verify(_ proposal: PreparedAction) async -> Verification { await base.verify(proposal) }
}

private enum Layout {
    case norwegian, us, dead, unknown, duplicate, remapped, shiftedLetter

    func translate(_ code: CGKeyCode, _ flags: CGEventFlags) -> Character? {
        let shift = flags.contains(.maskShift) && !flags.contains(.maskCommand)
        switch code {
        case 6: return shift ? "Z" : "z"
        case 12 where self == .shiftedLetter: return shift ? "q" : "Q"
        case 12: return shift ? "Q" : "q"
        case 13: return shift ? "W" : "w"
        case 24 where self == .us: return shift ? "+" : "="
        case 27 where self == .us: return shift ? "_" : "-"
        case 27 where self == .dead: return nil
        case 27 where self == .remapped && flags.contains(.maskCommand): return "q"
        case 27: return shift ? "?" : "+"
        case 28 where self == .duplicate: return "+"
        case 33: return "å"
        case 39: return "æ"
        case 41: return "ø"
        case 44 where self != .us: return shift ? "_" : "-"
        default: return nil
        }
    }
}

/// Receive the completed events in memory. The double has no route to a system post or launch.
@MainActor private final class Recorder: EventTransport, KeyboardLayout, AppRegistry {
    var events: [CGEvent] = []
    var pids: [Int32] = []
    var bindings: [WindowBinding] = []
    var screens = [CGRect(x: -1440, y: -80, width: 1440, height: 900),
                   CGRect(x: 0, y: 0, width: 1440, height: 900)]
    var layout = Layout.norwegian
    var reads = 0
    var preflightError: FreeglideError?
    var beforePost: (() -> Void)?
    var didPost: ((CGEvent) -> Void)?
    var urls = [installed]
    var lookups: [String] = []
    var launches: [URL] = []
    var launchError: FreeglideError?

    func current() throws -> KeyMap {
        reads += 1
        guard layout != .unknown else { throw FreeglideError.unsupported }
        return KeyMap(translate: layout.translate)
    }
    func isVisible(_ point: CGPoint) -> Bool { screens.contains { $0.contains(point) } }
    func preflight(_ binding: WindowBinding) throws {
        bindings.append(binding)
        if let preflightError { throw preflightError }
        beforePost?()
    }
    func post(_ event: CGEvent, to pid: Int32) {
        events.append(event)
        pids.append(pid)
        didPost?(event)
    }
    func candidates(for bundleID: String) throws -> [URL] {
        lookups.append(bundleID)
        return bundleID == calculator ? urls : []
    }
    func launch(_ url: URL, bundleID: String, from binding: WindowBinding, begin: () throws -> Void) throws {
        bindings.append(binding)
        try begin()
        launches.append(url)
        if let launchError { throw launchError }
    }
    var chunks: [String] {
        events.filter { $0.type == .keyDown }.map { event in
            var length = 0
            var units = [UniChar](repeating: 0, count: 64)
            event.keyboardGetUnicodeString(maxStringLength: 64, actualStringLength: &length,
                                           unicodeString: &units)
            return String(decoding: units.prefix(length), as: UTF16.self)
        }
    }
}

@MainActor private struct Run {
    let screen: ScreenProbe
    let recorder = Recorder()
    let input: DesktopInput
    let permit: ExecutionPermit

    init(_ action: PreparedAction, native: PressResult = .result(.sent), risk: RiskLevel = .green,
         expires: ContinuousClock.Instant = .now + .seconds(10)) throws {
        screen = ScreenProbe(action.snapshot, native: native)
        input = DesktopInput(desktop: screen, events: recorder, keyboard: recorder, apps: recorder)
        permit = try issue(action, risk: risk, expires: expires)
    }

    func check(_ wanted: ActionResult, line: UInt = #line) async throws {
        let result = await input.execute(permit)
        try expect(result == wanted, "Got \(result), expected \(wanted)", line: line)
        if case .notSent = wanted {
            try expect(permit.dispatchNS == nil && recorder.events.isEmpty && recorder.launches.isEmpty, line: line)
        } else {
            try expect(permit.dispatchNS != nil, line: line)
        }
        let binding = permit.proposal.snapshot.binding
        try expect(recorder.pids.allSatisfy { $0 == binding.pid }, line: line)
        try expect(recorder.bindings.allSatisfy { $0 == binding }, line: line)
        try expect(recorder.events.allSatisfy {
            $0.getIntegerValueField(.eventSourceUserData) == InputMarker.synthetic
        }, line: line)
    }
}

@MainActor func checkInput(_ suite: CheckSuite) async {
    await checkPermits(suite)
    await checkNative(suite)
    await checkKeyboard(suite)
    await checkWriting(suite)
    await checkScrolling(suite)
    await checkCoveredScrolling(suite)
    await checkApps(suite)
    await measure(suite)
}

@MainActor private func checkPermits(_ suite: CheckSuite) async {
    await suite.check("Public entry with a shared AX service, single use and stop") {
        let sample = Sample()
        let desktop = FakeAccessibility(screen: sample.screen)
        let input: any InputService = DesktopInput(desktop: desktop)
        let permit = try issue(sample.proposal)
        try expect(await input.execute(permit) == .sent)
        let first = permit.dispatchNS
        try expect(first != nil)
        try expect(await input.execute(permit) == .notSent(.approvalDenied))
        try expect(permit.dispatchNS == first)
        let stopped = try issue(sample.proposal)
        stopped.stop.stop()
        try expect(await input.execute(stopped) == .notSent(.cancelled))
        try expect(await desktop.performNative(stopped) == .result(.notSent(.cancelled)))
        try expect(stopped.dispatchNS == nil)
    }
    await suite.check("Competing calls during validation are rejected and cannot be replayed") {
        let run = try Run(proposal(.shortcut(.zoomIn)))
        let input = run.input
        let second = try issue(run.permit.proposal)
        var result: ActionResult?
        run.screen.beforeCheck = { _ in result = await input.execute(second) }
        try await run.check(.sent)
        try expect(result == .notSent(.busy))
        try expect(await input.execute(second) == .notSent(.approvalDenied))
        try expect(second.dispatchNS == nil && run.recorder.events.count == 2)
        run.screen.beforeCheck = nil
        try expect(await input.execute(try issue(run.permit.proposal)) == .sent)
    }
    await suite.check("Expired card at creation and at the last check") {
        let p = proposal(.shortcut(.commandEnter))
        try await expectError(.approvalDenied) { _ = try issue(p, risk: .yellow, expires: .now) }
        let run = try Run(p, risk: .yellow, expires: .now + .milliseconds(80))
        run.screen.beforeCheck = { _ in try await Task.sleep(for: .milliseconds(95)) }
        try await run.check(.notSent(.approvalDenied))
    }
    await suite.check("Stop during AX, at the last system boundary and on a cancelled task") {
        let p = proposal(.shortcut(.zoomOut))
        let stopped = try Run(p)
        stopped.screen.beforeCheck = { [stop = stopped.permit.stop] _ in stop.stop() }
        try await stopped.check(.notSent(.cancelled))
        let last = try Run(p)
        last.recorder.beforePost = { [stop = last.permit.stop] in stop.stop() }
        try await last.check(.notSent(.cancelled))
        let cancelled = try Run(p)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await cancelled.input.execute(cancelled.permit)
        }
        try expect(await task.value == .notSent(.cancelled))
        try expect(cancelled.permit.dispatchNS == nil && cancelled.recorder.events.isEmpty)
    }
    await suite.check("A wrong app, window and reused process ID send nothing") {
        let p = proposal(.press(query))
        let old = p.snapshot.binding
        for binding in [
            WindowBinding(pid: old.pid, launchedAt: old.launchedAt, bundleID: "test.annen", windowID: old.windowID),
            WindowBinding(pid: old.pid, launchedAt: old.launchedAt, bundleID: old.bundleID, windowID: UUID()),
            WindowBinding(pid: old.pid, launchedAt: old.launchedAt + 1, bundleID: old.bundleID, windowID: old.windowID)
        ] {
            let screen = ScreenSnapshot(id: p.snapshot.id, observedAt: p.snapshot.observedAt, binding: binding,
                                        elements: p.snapshot.elements, focusedID: p.snapshot.focusedID)
            let permit = try issue(p)
            let input = DesktopInput(desktop: FakeAccessibility(screen: screen))
            try expect(await input.execute(permit) == .notSent(.staleTarget))
            try expect(permit.dispatchNS == nil)
        }
        let run = try Run(proposal(.shortcut(.zoomIn)))
        run.recorder.preflightError = .permissionDenied
        try await run.check(.notSent(.permissionDenied))
    }
    await suite.check("Stop ends a waiting AX check before the deadline") {
        var samples = [Double]()
        for _ in 0..<100 {
            let run = try Run(proposal(.shortcut(.zoomOut)))
            var stopped: UInt64?
            var waitedToTimeout = false
            run.screen.beforeCheck = { [stop = run.permit.stop] _ in
                stopped = DispatchTime.now().uptimeNanoseconds
                stop.stop()
                try await Task.sleep(for: .milliseconds(250))
                waitedToTimeout = true
            }
            try await run.check(.notSent(.cancelled))
            guard let stopped else { throw FreeglideError.verificationFailed }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - stopped) / 1e6)
            try expect(!waitedToTimeout)
        }
        printTiming("stopp under AX-venting", samples)
    }
}

@MainActor private func checkNative(_ suite: CheckSuite) async {
    await suite.check("AX performs press and focus without mouse events") {
        for p in [proposal(.press(query)), proposal(.focus(query), role: .textField, focused: false)] {
            let run = try Run(p)
            try await run.check(.sent)
            try expect(run.screen.nativeCalls == 1 && run.recorder.events.isEmpty)
            try expect(run.screen.validations == [nil])
        }
    }
    await suite.check("An uncertain AX return keeps cannotComplete, without another click") {
        for response: ActionResult in [.uncertain(axCode: -25204), .notSent(.timeout),
                                       .notSent(.unsupported), .notSent(.disabled)] {
            let run = try Run(proposal(.press(query)), native: .result(response))
            try await run.check(response)
            try expect(run.screen.nativeCalls == 1 && run.recorder.events.isEmpty)
        }
        let broken = try Run(proposal(.press(query)), native: .unsupportedBeforeDispatch)
        broken.screen.afterNative = { try $0.beginDispatch() }
        try await broken.check(.uncertain(axCode: nil))
        try expect(broken.recorder.events.isEmpty)
    }
    await suite.check("Confirmed missing support gives one click in Quartz points on the left Retina display") {
        for p in [proposal(.press(query)), proposal(.focus(query), role: .textField)] {
            let run = try Run(p, native: .unsupportedBeforeDispatch)
            try await run.check(.sent)
            let point = CGPoint(x: -50, y: 50)
            try expect(run.screen.validations == [nil, point])
            try expect(run.recorder.events.map(\.type) == [.leftMouseDown, .leftMouseUp])
            try expect(run.recorder.events.allSatisfy {
                $0.location == point && $0.flags.isEmpty && $0.getIntegerValueField(.mouseEventClickState) == 1
            })
        }
    }
    await suite.check("Moved window, disabled target, wrong hit and point off screen") {
        for error: FreeglideError in [.staleTarget, .disabled, .noMatch, .timeout, .protectedField] {
            let run = try Run(proposal(.press(query)), native: .unsupportedBeforeDispatch)
            run.screen.beforeCheck = { if $0 == 2 { throw error } }
            try await run.check(.notSent(error))
            try expect(run.screen.validations == [nil, CGPoint(x: -50, y: 50)])
        }
        for rect in [CGRect.zero, CGRect(x: 4000, y: 50, width: 12, height: 20),
                     CGRect(x: -10, y: 40, width: -5, height: 40)] {
            let run = try Run(proposal(.press(query), rect: rect), native: .unsupportedBeforeDispatch)
            try await run.check(.notSent(.staleTarget))
        }
        let button = try Run(proposal(.focus(query)), native: .unsupportedBeforeDispatch)
        try await button.check(.notSent(.unsupported))
        try await expectError(.disabled) { _ = try issue(proposal(.press(query), enabled: false)) }
    }
    await suite.check("Only a visible, complete menu path can get a choice") {
        let path = ["Arkiv", "Eksporter", "PDF"]
        let p = proposal(.menu(path: path), role: .menuItem, label: "PDF")
        let good = try Run(p)
        good.screen.reportedMenu = path
        try await good.check(.sent)
        try expect(good.screen.nativeCalls == 1 && good.recorder.events.isEmpty)
        let wrong = try Run(p)
        wrong.screen.reportedMenu = ["Arkiv", "Skriv ut", "PDF"]
        try await wrong.check(.notSent(.staleTarget))
        try expect(wrong.screen.nativeCalls == 0)
        for invalid in [[], ["PDF"], ["Arkiv", "  ", "PDF"]] {
            let run = try Run(proposal(.menu(path: invalid), role: .menuItem, label: "PDF"))
            try await run.check(.notSent(.invalidCommand))
        }
        let wrongRole = try Run(proposal(.menu(path: path), label: "PDF"))
        try await wrongRole.check(.notSent(.invalidCommand))
        let wrongLabel = try Run(proposal(.menu(path: path), role: .menuItem, label: "Slett"))
        try await wrongLabel.check(.notSent(.staleTarget))
    }
    await suite.check("Stop with the mouse button down releases once to the same process") {
        let run = try Run(proposal(.press(query)), native: .unsupportedBeforeDispatch)
        run.recorder.didPost = { [stop = run.permit.stop] event in
            if event.type == .leftMouseDown { stop.stop() }
        }
        try await run.check(.uncertain(axCode: nil))
        try expect(run.recorder.events.map(\.type) == [.leftMouseDown, .leftMouseUp])
    }
}

@MainActor private func checkKeyboard(_ suite: CheckSuite) async {
    await suite.check("Norwegian and American ⌘ plus/minus, including Shift on the American layout") {
        let cases: [(Layout, Shortcut, Int64, CGEventFlags)] = [
            (.norwegian, .zoomIn, 27, .maskCommand), (.norwegian, .zoomOut, 44, .maskCommand),
            (.us, .zoomIn, 24, [.maskShift, .maskCommand]), (.us, .zoomOut, 27, .maskCommand)
        ]
        for (layout, shortcut, code, flags) in cases {
            let run = try Run(proposal(.shortcut(shortcut)))
            run.recorder.layout = layout
            try await run.check(.sent)
            try expect(run.recorder.reads == 1 && run.screen.validations == [nil])
            try expect(run.recorder.events.map(\.type) == [.keyDown, .keyUp])
            try expect(run.recorder.events.allSatisfy {
                $0.flags == flags && $0.getIntegerValueField(.keyboardEventKeycode) == code
            })
        }
    }
    await suite.check("Rejects unknown layout, ambiguous key, dead key and differing command layer") {
        for layout: Layout in [.unknown, .duplicate, .dead, .remapped] {
            let run = try Run(proposal(.shortcut(.zoomIn)))
            run.recorder.layout = layout
            try await run.check(.notSent(layout == .duplicate ? .ambiguous : .unsupported))
        }
        let noFocus = try Run(proposal(.shortcut(.quit), focused: false))
        try await noFocus.check(.notSent(.staleTarget))
        let editing = try Run(proposal(.shortcut(.back), role: .textField))
        try await editing.check(.notSent(.unsupported))
    }
    await suite.check("A letter that requires Shift cannot give another command") {
        let run = try Run(proposal(.shortcut(.quit)), risk: .yellow)
        run.recorder.layout = .shiftedLetter
        try await run.check(.notSent(.unsupported))
    }
    await suite.check("Physical special keys and other allowed shortcuts") {
        let cases: [(Shortcut, Int64, CGEventFlags)] = [
            (.enter, 36, []), (.commandEnter, 36, .maskCommand), (.space, 49, []), (.tab, 48, []),
            (.nextTab, 48, .maskControl), (.previousTab, 48, [.maskControl, .maskShift]),
            (.back, 123, .maskCommand), (.forward, 124, .maskCommand),
            (.undo, 6, .maskCommand), (.quit, 12, .maskCommand), (.closeWindow, 13, .maskCommand)
        ]
        for (shortcut, code, flags) in cases {
            let p = proposal(.shortcut(shortcut))
            let run = try Run(p, risk: .yellow)
            try await run.check(.sent)
            try expect(run.recorder.events.map(\.type) == [.keyDown, .keyUp])
            try expect(run.recorder.events.allSatisfy {
                $0.flags == flags && $0.getIntegerValueField(.keyboardEventKeycode) == code
            })
            try await expectError(.approvalDenied) {
                _ = try ExecutionPermit(runID: UUID(), proposal: p, risk: .red, stop: StopSignal())
            }
        }
    }
    await suite.check("Cancellation with a key down gives only a release and an uncertain delivery") {
        let run = try Run(proposal(.shortcut(.enter)), risk: .yellow)
        run.recorder.didPost = { [stop = run.permit.stop] event in
            if event.type == .keyDown { stop.stop() }
        }
        try await run.check(.uncertain(axCode: nil))
        try expect(run.recorder.events.map(\.type) == [.keyDown, .keyUp])
    }
}

@MainActor private func checkWriting(_ suite: CheckSuite) async {
    await suite.check("ÆØÅ, emoji and decomposed text are kept at both chunk limits") {
        for text in ["ÆØÅ æøå", String(repeating: "å", count: 15) + "e\u{301}🇳🇴",
                     String(repeating: "🌻", count: 11) + "👩🏽‍💻👨‍👩‍👧‍👦", String(repeating: "ø", count: 500)] {
            let run = try Run(proposal(.write(text: text, field: query), role: .textField))
            try await run.check(.sent)
            let chunks = run.recorder.chunks
            try expect(chunks.flatMap { Array($0) } == Array(text))
            try expect(chunks.joined().utf16.elementsEqual(text.utf16))
            try expect(chunks.allSatisfy { (1...16).contains($0.count) && $0.utf16.count <= 20 })
            try expect(run.screen.prefixes == chunks.indices.map { chunks[...$0].joined() })
            try expect(run.screen.validations.count == chunks.count)
            try expect(run.recorder.events.map(\.type) == chunks.flatMap { _ in [CGEventType.keyDown, .keyUp] })
            try expect(run.recorder.events.allSatisfy { $0.flags.isEmpty })
            for release in run.recorder.events where release.type == .keyUp {
                var length = 0
                release.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length,
                                                 unicodeString: nil)
                try expect(length == 0)
            }
            if text.count == 500 { try expect(chunks.count == 32 && chunks.last?.count == 4) }
        }
    }
    await suite.check("Empty text, control characters, newlines and too long graphemes are rejected before the first chunk") {
        try await expectError(.invalidCommand) {
            _ = try issue(proposal(.write(text: "", field: nil), role: .textArea))
        }
        for end in ["\r", "\n", "\r\n", "\u{2028}", "\u{2029}", "\u{85}", "\t", "\u{0}", "\u{1b}"] {
            let text = String(repeating: "a", count: 32) + end
            try await Run(proposal(.write(text: text, field: nil), role: .textArea)).check(.notSent(.invalidCommand))
        }
        let oversized = String(repeating: "b", count: 30) + "e" + String(repeating: "\u{301}", count: 20)
        try await Run(proposal(.write(text: oversized, field: nil), role: .textField)).check(.notSent(.limitExceeded))
    }
    await suite.check("Secure, unknown, wrongly named and unfocused fields get no text") {
        let write = Action.write(text: "abc", field: nil)
        try await expectError(.protectedField) { _ = try issue(proposal(write, role: .textField, protected: true)) }
        try await expectError(.staleTarget) { _ = try issue(proposal(write, role: .other)) }
        try await expectError(.staleTarget) { _ = try issue(proposal(write, role: .textArea, focused: false)) }
        let wrong = try Run(proposal(.write(text: "Hei", field: query), role: .textField, label: "Annet"))
        try await wrong.check(.notSent(.staleTarget))
    }
    await suite.check("A focus change after the first chunk gives zero characters in the new field") {
        let other = ScreenElement(role: .textField, label: "Nytt", frame: frame, isEnabled: true, isProtected: false)
        let p = proposal(.write(text: String(repeating: "å", count: 500), field: nil),
                         role: .textArea, others: [other])
        let run = try Run(p)
        var focused = p.snapshot.focusedID
        var wrongFieldEvents = 0
        run.screen.afterInsertion = { _ in focused = other.id; return .confirmed }
        run.screen.beforeCheck = { _ in if focused != p.snapshot.focusedID { throw FreeglideError.staleTarget } }
        run.recorder.didPost = { event in
            if event.type == .keyDown && focused == other.id { wrongFieldEvents += 1 }
        }
        try await run.check(.uncertain(axCode: nil))
        try expect(wrongFieldEvents == 0 && run.recorder.chunks == [String(repeating: "å", count: 16)])
        try expect(run.screen.prefixes.count == 1 && run.screen.validations.count == 2)
    }
    await suite.check("No repeat on an uncertain or rejected prefix, nor on the last chunk") {
        for reply: Verification in [.unknown, .failed(.verificationFailed), .failed(.protectedField)] {
            for length in [12, 500] {
                let p = proposal(.write(text: String(repeating: "a", count: length), field: nil), role: .textArea)
                let run = try Run(p)
                run.screen.afterInsertion = { _ in reply }
                try await run.check(.uncertain(axCode: nil))
                try expect(run.recorder.chunks.count == 1 && run.screen.prefixes.count == 1)
            }
        }
    }
    await suite.check("Stop after a prefix interrupts writing 500 characters") {
        let p = proposal(.write(text: String(repeating: "ø", count: 500), field: nil), role: .textArea)
        let run = try Run(p)
        run.screen.afterInsertion = { [stop = run.permit.stop] n in
            if n == 2 { stop.stop() }
            return .confirmed
        }
        try await run.check(.uncertain(axCode: nil))
        try expect(run.recorder.chunks.joined().count == 32 && run.screen.prefixes.count == 2)
    }
}

@MainActor private func checkScrolling(_ suite: CheckSuite) async {
    await suite.check("Scrolling in four directions with a new hit test and window check for every step") {
        let cases: [(Direction, Int64, Int64)] = [(.up, 1, 0), (.down, -1, 0), (.left, 0, 1), (.right, 0, -1)]
        for (direction, y, x) in cases {
            for count in [1, 10] {
                let run = try Run(proposal(.scroll(direction, count: count), role: .scrollArea, focused: false))
                try await run.check(.sent)
                let point = CGPoint(x: -50, y: 50)
                try expect(run.screen.validations == Array(repeating: point, count: count))
                try expect(run.recorder.events.count == count && run.recorder.bindings.count == count)
                try expect(run.recorder.events.allSatisfy {
                    $0.type == .scrollWheel && $0.location == point && $0.flags.isEmpty &&
                    $0.getIntegerValueField(.scrollWheelEventDeltaAxis1) == y &&
                    $0.getIntegerValueField(.scrollWheelEventDeltaAxis2) == x
                })
            }
        }
    }
    await suite.check("Illegal scroll count, wrong role and window change in the middle of scrolling") {
        for n in [Int.min, -1, 0, 11, Int.max] {
            let run = try Run(proposal(.scroll(.up, count: n), role: .scrollArea))
            try await run.check(.notSent(.invalidCommand))
        }
        try await Run(proposal(.scroll(.left, count: 1))).check(.notSent(.unsupported))
        let run = try Run(proposal(.scroll(.down, count: 10), role: .scrollArea))
        run.screen.beforeCheck = { if $0 == 3 { throw FreeglideError.staleTarget } }
        try await run.check(.uncertain(axCode: nil))
        try expect(run.recorder.events.count == 2)
    }
}

@MainActor private func checkCoveredScrolling(_ suite: CheckSuite) async {
    let center = CGPoint(x: -50, y: 50)
    await suite.check("When the middle is covered, more points in the area are tried before the first event") {
        let run = try Run(proposal(.scroll(.down, count: 3), role: .scrollArea))
        // A map or a floating bar covers the middle and the upper part of the page.
        run.screen.beforeCheck = { if $0 <= 2 { throw FreeglideError.staleTarget } }
        try await run.check(.sent)
        let free = CGPoint(x: -50, y: 55)
        try expect(run.screen.validations == [center, CGPoint(x: -50, y: 45), free, free, free])
        try expect(run.recorder.events.count == 3 && run.recorder.events.allSatisfy { $0.location == free })
        // The window reaches outside the screen, and its middle cannot be seen.
        let edge = try Run(proposal(.scroll(.down, count: 1), role: .scrollArea))
        edge.recorder.screens = [CGRect(x: -80, y: 0, width: 25, height: 200)]
        try await edge.check(.sent)
        try expect(edge.recorder.events.map(\.location) == [CGPoint(x: -70, y: 50)])
    }
    await suite.check("When the whole area is covered, or something changes on the way, nothing more is sent") {
        let covered = try Run(proposal(.scroll(.down, count: 3), role: .scrollArea))
        covered.screen.beforeCheck = { _ in throw FreeglideError.staleTarget }
        try await covered.check(.notSent(.staleTarget))
        try expect(covered.screen.validations.count == 5)
        // Only a covered point is a reason to look elsewhere.
        for error in [FreeglideError.restricted, .protectedField, .timeout, .cancelled] {
            let run = try Run(proposal(.scroll(.down, count: 3), role: .scrollArea))
            run.screen.beforeCheck = { _ in throw error }
            try await run.check(.notSent(error))
            try expect(run.screen.validations.count == 1)
        }
        let moved = try Run(proposal(.scroll(.down, count: 5), role: .scrollArea))
        moved.screen.beforeCheck = { if $0 == 2 { throw FreeglideError.staleTarget } }
        try await moved.check(.uncertain(axCode: nil))
        try expect(moved.recorder.events.count == 1 && moved.screen.validations == [center, center])
    }
}

@MainActor private func checkApps(_ suite: CheckSuite) async {
    await suite.check("An app already in front with a window is not launched again") {
        let front = WindowBinding(pid: 42, launchedAt: 9, bundleID: calculator, windowID: UUID())
        let shown = try Run(proposal(.openApp(bundleID: calculator), binding: front))
        try await shown.check(.sent)
        try expect(shown.recorder.launches.isEmpty && shown.screen.validations == [nil])
        // Without a window, or when the window was not read, it is opened the usual way.
        let step = PlanStep(.openApp(bundleID: calculator), expecting: .frontmost(bundleID: calculator))
        let empty = try Run(PreparedAction(step: step, snapshot: ScreenSnapshot(binding: front, elements: []), target: nil))
        try await empty.check(.sent)
        try expect(empty.recorder.launches == [installed])
    }
    await suite.check("App launch requires an unambiguous, known ID and the same expected app") {
        let p = proposal(.openApp(bundleID: calculator))
        let run = try Run(p)
        try await run.check(.sent)
        try expect(run.recorder.lookups == [calculator] && run.recorder.launches == [installed])
        try expect(run.recorder.events.isEmpty && run.screen.validations == [nil])
        let ambiguous = try Run(p)
        ambiguous.recorder.urls.append(URL(fileURLWithPath: "/Andre/Kalkulator.app"))
        try await ambiguous.check(.notSent(.ambiguous))
        let mismatch = try Run(proposal(.openApp(bundleID: calculator), expected: .frontmost(bundleID: "ukjent.app")))
        try await mismatch.check(.notSent(.invalidPlan))
        let unknown = try Run(proposal(.openApp(bundleID: "ukjent.app")))
        try await unknown.check(.notSent(.noMatch))
        let failed = try Run(p)
        failed.recorder.launchError = .timeout
        try await failed.check(.uncertain(axCode: nil))
        try expect(failed.recorder.launches == [installed])
    }
    await suite.check("No shell, scheme, path or free text in app launch") {
        for id in ["", "Åpne", "app..navn", ".app", "open -a Test", "/Test.app", "test://id", "a.b\n", "app.id;echo"] {
            let run = try Run(proposal(.openApp(bundleID: id)))
            try await run.check(.notSent(.invalidCommand))
            try expect(run.recorder.lookups.isEmpty)
        }
        for url in [URL(string: "https://example.invalid/Test.app"), URL(fileURLWithPath: "/Test/fil.txt")] {
            let run = try Run(proposal(.openApp(bundleID: calculator)))
            run.recorder.urls = [url].compactMap { $0 }
            try await run.check(.notSent(.invalidPlan))
        }
    }
}

@MainActor private func measure(_ suite: CheckSuite) async {
    await suite.check("Warm dispatch, separate follow-up check and cancellation with a key down") {
        var dispatch = [Double](), confirmation = [Double](), stop = [Double]()
        let p = proposal(.shortcut(.zoomIn))
        let screen = FakeAccessibility(screen: p.snapshot)
        let sink = Recorder()
        let input = DesktopInput(desktop: screen, events: sink, keyboard: sink, apps: sink)
        for index in -10..<300 {
            sink.events.removeAll(keepingCapacity: true)
            sink.didPost = nil
            let permit = try issue(p)
            let start = DispatchTime.now().uptimeNanoseconds
            try expect(await input.execute(permit) == .sent)
            guard let sent = permit.dispatchNS else { throw FreeglideError.verificationFailed }
            try expect(await screen.verify(p) == .confirmed)
            let end = DispatchTime.now().uptimeNanoseconds
            let cancel = try issue(p)
            var stopped: UInt64?
            sink.didPost = { event in
                if event.type == .keyDown {
                    stopped = DispatchTime.now().uptimeNanoseconds
                    cancel.stop.stop()
                }
            }
            try expect(await input.execute(cancel) == .uncertain(axCode: nil))
            let returned = DispatchTime.now().uptimeNanoseconds
            guard let stopped, sink.events.last?.type == .keyUp else { throw FreeglideError.verificationFailed }
            if index >= 0 {
                dispatch.append(Double(sent - start) / 1e6)
                confirmation.append(Double(end - sent) / 1e6)
                stop.append(Double(returned - stopped) / 1e6)
            }
        }
        printTiming("til utsendelse", dispatch)
        printTiming("fra utsendelse til falsk bekreftelse", confirmation)
        printTiming("fra stopp til retur etter slipp", stop)
    }
}

private func printTiming(_ name: String, _ series: [Double]) {
    let sorted = series.sorted()
    func percentile(_ n: Int) -> Double { sorted[(sorted.count * n + 99) / 100 - 1] }
    print(String(format: "    %@ (n=%d) p50 %.3f ms, p95 %.3f ms, p99 %.3f ms",
                 name, series.count, percentile(50), percentile(95), percentile(99)))
}
