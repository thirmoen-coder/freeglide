import AppKit
import Combine
import SwiftUI
import FreeglideCore

/// One concrete step, its target and what it does. Calm, complete, and never a default answer.
struct ApprovalView: View {
    let card: ApprovalCard
    let actions: OverlayActions
    private var content: ApprovalContent { card.content }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                RiskBadge(level: content.risk)
                Spacer()
                Countdown(expiresAt: card.expiresAt)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: AppStrings.approvalTitle).font(.system(size: 13)).foregroundStyle(Theme.muted)
                Text(verbatim: content.title)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            ViewThatFits(in: .vertical) {
                facts.fixedSize(horizontal: false, vertical: true)
                ScrollView { facts }.scrollIndicators(.visible)
            }
            .frame(maxHeight: 220)
            if let text = content.text { writtenText(text) }
            HStack(spacing: 10) {
                Text(verbatim: card.keyboard ? AppStrings.holdToApproveShort : AppStrings.clickToApprove)
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(AppStrings.decline) { actions.decline(card.id) }.buttonStyle(PillStyle())
                // Red gives both answers the same weight, so nothing nudges towards yes.
                PhysicalButton(title: AppStrings.approve, hint: AppStrings.approveHint,
                               kind: content.risk == .red ? .plain : .primary,
                               keyboard: card.keyboard, hold: card.hold) { answer in
                    actions.approve(card.id, answer)
                }
            }
        }
        // The edge repeats the level as a line weight, not only as a colour.
        .overlay(alignment: .leading) {
            Capsule().fill(Theme.risk(content.risk))
                .frame(width: content.risk == .red ? 5 : 3)
                .padding(.vertical, 2)
                .offset(x: -11)
                .accessibilityHidden(true)
        }
        .padding(.leading, 4)
    }

    private var facts: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
            fact(AppStrings.app, content.app)
            fact(AppStrings.target, content.target)
            if let recipients = content.recipients { fact(AppStrings.to, recipients) }
            if let copy = content.copy { fact(AppStrings.copy, copy) }
            if let subject = content.subject { fact(AppStrings.subject, subject) }
            if let amount = content.amount { fact(AppStrings.amount, amount) }
            fact(AppStrings.consequence, content.consequence)
            if !content.notices.isEmpty {
                fact(AppStrings.onScreen, content.notices.joined(separator: "\n"))
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: name).foregroundStyle(Theme.muted).frame(width: 72, alignment: .leading)
            Text(verbatim: value).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .accessibilityElement(children: .combine)
    }

    /// All of the text is available. A long one scrolls and says so by being cut mid-line.
    @ViewBuilder private func writtenText(_ text: String) -> some View {
        let body = Text(verbatim: text)
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: AppStrings.content).font(.system(size: 13)).foregroundStyle(Theme.muted)
            Group {
                if text.count > 220 || text.filter(\.isNewline).count > 5 {
                    ScrollView { body }.scrollIndicators(.visible).frame(height: 118)
                } else {
                    body.fixedSize(horizontal: false, vertical: true)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        }
    }
}

private struct Countdown: View {
    let expiresAt: ContinuousClock.Instant

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let left = max(0, Int((expiresAt - .now).components.seconds) + 1)
            Text(verbatim: AppStrings.expires(in: left))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.muted)
        }
    }
}

/// Drawn by SwiftUI, operated only by input this process can trace to a physical device: a mouse click,
/// or Space held on a keyboard once the card has the keyboard. No key equivalent, Return does nothing,
/// and an accessibility press moves the keyboard here and explains itself instead of acting.
private struct PhysicalButton: View {
    let title: String
    let hint: String
    let kind: PillStyle.Kind
    let keyboard: Bool
    let hold: Duration
    let action: (HumanAnswer) -> Void
    @StateObject private var press = PressState()
    @Environment(\.flatSurfaces) private var flat

    var body: some View {
        PillLabel(kind: kind, pressed: press.isDown) { Text(verbatim: title) }
            .accessibilityHidden(true)
            .overlay {
                if !flat {
                    ClickCatcher(title: title, hint: hint, press: press, keyboard: keyboard, hold: hold, action: action)
                }
            }
            .fixedSize()
    }
}

@MainActor
final class PressState: ObservableObject {
    @Published var isDown = false
}

private struct ClickCatcher: NSViewRepresentable {
    let title: String
    let hint: String
    let press: PressState
    let keyboard: Bool
    let hold: Duration
    let action: (HumanAnswer) -> Void

    func makeNSView(context: Context) -> ClickCatcherView { ClickCatcherView() }

    func updateNSView(_ view: ClickCatcherView, context: Context) {
        view.press = press
        view.action = action
        view.holdFor = hold
        view.keyboard = keyboard
        view.setAccessibilityLabel(title)
        view.setAccessibilityHelp(hint)
    }
}

package final class ClickCatcherView: NSView {
    package var action: (HumanAnswer) -> Void = { _ in }
    var press: PressState?
    package var holdFor: Duration = .seconds(1)
    /// Only true once the card has had time to be read. Then the button takes the keyboard focus.
    package var keyboard = false {
        didSet {
            guard keyboard != oldValue else { return }
            if keyboard { window?.makeFirstResponder(self) } else { endHold() }
        }
    }
    private var down: NSEvent?
    private var hold = KeyHold()
    private var holding: Task<Void, Never>?

    package override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    package override var acceptsFirstResponder: Bool { keyboard }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if keyboard { window?.makeFirstResponder(self) }
    }

    /// Space starts a hold. Every other key, including Return, ends it and is swallowed here.
    package override func keyDown(with event: NSEvent) {
        guard keyboard else { return }
        let source = event.cgEvent
        let started = hold.press(key: event.keyCode,
                                 sourcePID: source?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1,
                                 marker: source?.getIntegerValueField(.eventSourceUserData) ?? InputMarker.synthetic,
                                 repeated: event.isARepeat,
                                 modified: !event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                                 at: .now)
        press?.isDown = hold.isHolding
        guard started else {
            if !hold.isHolding { holding?.cancel() }
            return
        }
        holding?.cancel()
        holding = Task { @MainActor [weak self, holdFor] in
            try? await Task.sleep(for: holdFor)
            guard !Task.isCancelled else { return }
            self?.completeHold()
        }
    }

    package override func keyUp(with event: NSEvent) {
        if event.keyCode == PhysicalHold.key { endHold() }
    }

    /// Nothing here answers to a key equivalent, so Return can never reach the button.
    package override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    private func completeHold() {
        let down = CGEventSource.keyState(.hidSystemState, key: CGKeyCode(PhysicalHold.key))
        let proof = hold.proof(now: .now, stillDown: down)
        endHold()
        if let proof { action(.hold(proof)) }
    }

    private func endHold() {
        hold.release()
        holding?.cancel()
        holding = nil
        press?.isDown = false
    }

    package override func mouseDown(with event: NSEvent) {
        down = event
        press?.isDown = true
    }

    package override func mouseDragged(with event: NSEvent) { press?.isDown = contains(event) }

    package override func mouseUp(with event: NSEvent) {
        let start = down
        down = nil
        press?.isDown = false
        guard let start, contains(event), let click = PhysicalClick(down: start, up: event) else { return }
        action(.click(click))
    }

    /// Step one for VoiceOver: the press moves the keyboard here and says how to answer. It never answers.
    package override func accessibilityPerformPress() -> Bool {
        if keyboard { window?.makeFirstResponder(self) }
        if let help = accessibilityHelp() {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
                .announcement: help, .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
        }
        return false
    }

    private func contains(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }
}
