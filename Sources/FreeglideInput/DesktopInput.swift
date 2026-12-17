import Foundation
import FreeglideCore

func checkRunning(_ permit: ExecutionPermit) throws {
    guard !permit.stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
}

/// A suspended action keeps its slot. A competing permit is consumed, never queued for later.
public actor DesktopInput: InputService {
    private let desktop: any AccessibilityService
    private let delivery: EventDelivery
    private let apps: any AppRegistry
    private var busy = false

    public init(desktop: any AccessibilityService) {
        self.init(desktop: desktop, events: QuartzEvents(), keyboard: SystemKeyboard(), apps: WorkspaceRegistry())
    }

    package init(desktop: any AccessibilityService, events: any EventTransport,
                 keyboard: any KeyboardLayout, apps: any AppRegistry) {
        self.desktop = desktop
        self.delivery = EventDelivery(events: events, keyboard: keyboard)
        self.apps = apps
    }

    public func execute(_ permit: ExecutionPermit) async -> ActionResult {
        do { try permit.claim() }
        catch { return .notSent(error as? FreeglideError ?? .unavailable) }
        guard !busy else { return .notSent(.busy) }
        busy = true
        defer { busy = false }
        // StopSignal is synchronous and has no async subscription. Propagate it to
        // the accessibility module's cancellation handlers even during a suspended AX call. Always join
        // the actual delivery (including cleanup) before releasing the slot.
        return await withTaskGroup(of: ActionResult?.self) { group in
            group.addTask { await self.deliver(permit) }
            group.addTask {
                while !permit.stop.isStopped && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return nil
            }
            for await result in group {
                group.cancelAll()
                if let result { return result }
            }
            return permit.dispatchNS == nil ? .notSent(.cancelled) : .uncertain(axCode: nil)
        }
    }

    private func deliver(_ permit: ExecutionPermit) async -> ActionResult {
        do {
            try checkRunning(permit)
            let result = try await run(permit)
            if case .uncertain = result { return result } // Preserve the original AX code.
            try checkRunning(permit)
            if case .notSent = result, permit.dispatchNS != nil { return .uncertain(axCode: nil) }
            return result
        } catch {
            if permit.dispatchNS != nil { return .uncertain(axCode: nil) }
            if Task.isCancelled || permit.stop.isStopped || error is CancellationError {
                return .notSent(.cancelled)
            }
            return .notSent(error as? FreeglideError ?? .unavailable)
        }
    }

    private func run(_ permit: ExecutionPermit) async throws -> ActionResult {
        let proposal = permit.proposal
        let screen = proposal.snapshot
        let binding = screen.binding
        guard binding.pid > 0, binding.launchedAt > 0, !binding.bundleID.isEmpty else {
            throw FreeglideError.staleTarget
        }
        switch proposal.step.action {
        case .openApp(let id):
            guard proposal.target == nil, proposal.step.expected == .frontmost(bundleID: id)
            else { throw FreeglideError.invalidPlan }
            let url = try await apps.resolve(id)
            try await validate(permit)
            // Already in front with something to show. Starting it again would change nothing.
            // A window that was not read may be missing, and is then opened the usual way.
            if binding.bundleID == id, !screen.elements.isEmpty {
                try permit.beginDispatch()
                return .sent
            }
            try await apps.launch(url, bundleID: id, from: binding) {
                try checkRunning(permit)
                try permit.beginDispatch()
            }
        case .press(let query), .focus(let query):
            let target = try target(of: proposal)
            try match(query, to: target, in: screen)
            if case .press = proposal.step.action,
               ![.button, .link, .checkbox, .tab].contains(target.role) { throw FreeglideError.unsupported }
            return try await native(permit, target: target)
        case .menu(let path):
            let target = try target(of: proposal)
            guard path.count >= 2, target.role == .menuItem,
                  path.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  let last = path.last else { throw FreeglideError.invalidCommand }
            // Only the accessibility module has the tree. Its pinned proposal verifies the complete visible path,
            // including the menu bar root. Never open an intermediate menu to search.
            func key(_ value: String) -> String {
                value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "nb_NO"))
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            let keys = path.map(key)
            guard target.menuPath.map(key) == keys,
                  screen.elements.filter({ $0.role == .menuItem && $0.menuPath.map(key) == keys }) == [target],
                  target.label.compare(last, options: [.caseInsensitive, .widthInsensitive],
                                       locale: Locale(identifier: "nb_NO")) == .orderedSame else {
                throw FreeglideError.staleTarget
            }
            return try await native(permit, target: target)
        case .shortcut(let key):
            let target = try target(of: proposal)
            guard target.id == screen.focusedID else { throw FreeglideError.staleTarget }
            if (key == .back || key == .forward) && (target.role == .textArea || target.role == .textField) {
                throw FreeglideError.unsupported // Command-arrow moves the insertion point here.
            }
            try await send(.shortcut(key), with: permit)
        case .scroll(let direction, let count):
            guard (1...10).contains(count) else { throw FreeglideError.invalidCommand }
            let target = try target(of: proposal)
            guard target.role == .scrollArea else { throw FreeglideError.unsupported }
            let point = try await startScrolling(direction, in: target, with: permit)
            for _ in 1..<count {
                try await send(.scroll(direction, point), with: permit, first: false)
            }
        case .write(let text, let field):
            let target = try target(of: proposal)
            guard target.role == .textField || target.role == .textArea,
                  target.id == screen.focusedID else { throw FreeglideError.protectedField }
            if let field { try match(field, to: target, in: screen) }
            guard proposal.step.expected == .textInserted else { throw FreeglideError.invalidPlan }
            let ends = try TextChunks.boundaries(in: text, stop: permit.stop)
            var start = text.startIndex
            for end in ends {
                try await send(.text(String(text[start..<end])), with: permit, first: start == text.startIndex)
                try checkRunning(permit)
                let verified = await desktop.verifyInsertion(proposal, prefix: String(text[..<end]))
                guard verified == .confirmed else { return .uncertain(axCode: nil) }
                start = end
            }
        }
        return .sent
    }

    private func target(of proposal: PreparedAction) throws -> ScreenElement {
        guard let target = proposal.target else { throw FreeglideError.noMatch }
        guard target.role != .other else { throw FreeglideError.unsupported }
        return target // ExecutionPermit already pins one enabled and unprotected element.
    }

    private func match(_ query: ElementQuery, to target: ScreenElement, in screen: ScreenSnapshot) throws {
        switch desktop.match(query, in: screen) {
        case .unique(let item) where item == target: return
        case .ambiguous: throw FreeglideError.ambiguous
        default: throw FreeglideError.staleTarget
        }
    }

    private func validate(_ permit: ExecutionPermit, at point: CGPoint? = nil) async throws {
        try checkRunning(permit)
        try await desktop.validate(permit.proposal, at: point)
        try checkRunning(permit)
    }

    private func send(_ gesture: Gesture, with permit: ExecutionPermit, first: Bool = true) async throws {
        try await validate(permit, at: gesture.point)
        try await delivery.send(gesture, permit: permit, first: first)
    }

    /// Another scroll area, a map or a floating bar may cover one point in a large area.
    /// Only the first event may look for a free point. After that, any change ends the scrolling.
    private func startScrolling(_ direction: Direction, in target: ScreenElement,
                                with permit: ExecutionPermit) async throws -> CGPoint {
        for point in try scrollPoints(in: target) {
            do {
                try await send(.scroll(direction, point), with: permit)
                return point
            } catch FreeglideError.staleTarget where permit.dispatchNS == nil { continue }
        }
        throw FreeglideError.staleTarget
    }

    private func scrollPoints(in target: ScreenElement) throws -> [CGPoint] {
        let center = try center(of: target)
        let frame = target.frame
        let points = [(0.5, 0.25), (0.5, 0.75), (0.25, 0.5), (0.75, 0.5)].map {
            CGPoint(x: frame.minX + frame.width * $0.0, y: frame.minY + frame.height * $0.1)
        }
        return [center] + points.filter { $0 != center && frame.contains($0) }
    }

    private func native(_ permit: ExecutionPermit, target: ScreenElement) async throws -> ActionResult {
        try await validate(permit)
        switch await desktop.performNative(permit) {
        case .result(let result): return result
        case .unsupportedBeforeDispatch:
            guard permit.risk != .red else { throw FreeglideError.unsupported }
            guard permit.dispatchNS == nil else { return .uncertain(axCode: nil) }
            try checkRunning(permit)
            if case .focus = permit.proposal.step.action,
               target.role != .textField && target.role != .textArea {
                throw FreeglideError.unsupported // A click could activate the control instead.
            }
            guard !target.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw FreeglideError.unsupported }
            try await send(.click(try center(of: target)), with: permit)
            return .sent
        }
    }

    private func center(of target: ScreenElement) throws -> CGPoint {
        let frame = target.frame
        guard !frame.isNull, !frame.isInfinite, frame.size.width > 0, frame.size.height > 0,
              [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
        else { throw FreeglideError.staleTarget }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard frame.contains(point) else { throw FreeglideError.staleTarget }
        return point
    }
}
