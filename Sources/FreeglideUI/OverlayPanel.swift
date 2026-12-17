import AppKit
import SwiftUI
import FreeglideCore

/// Floats above other apps without activating this one. Takes the keyboard only for the command field.
package final class OverlayWindow: NSPanel {
    var allowsKeyboard = false
    var onEscape: () -> Void = {}
    var onLostKeyboard: () -> Void = {}

    package init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: OverlayView.width, height: 80),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        isMovable = false
        title = AppStrings.overlayLabel
    }

    package override var canBecomeKey: Bool { allowsKeyboard }
    package override var canBecomeMain: Bool { false }

    package override func sendEvent(_ event: NSEvent) {
        // Esc, before any field editor or input method gets to keep it.
        if event.type == .keyDown, event.keyCode == 53 { return onEscape() }
        super.sendEvent(event)
    }

    package override func resignKey() {
        super.resignKey()
        onLostKeyboard()
    }
}

/// First clicks count, since the panel is normally not the key window.
private final class FirstClickHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
package final class OverlayPanel: OverlaySurface {
    package let window = OverlayWindow()
    package var actions = OverlayActions()
    private let host = FirstClickHost(rootView: AnyView(EmptyView()))
    private weak var draft: CommandDraft?
    /// The panel stays on one display for the whole session.
    private var display: UInt32?

    package init() {
        host.sizingOptions = [.intrinsicContentSize]
        window.contentView = host
    }

    package func attach(draft: CommandDraft, actions: OverlayActions, lostKeyboard: @escaping () -> Void) {
        self.draft = draft
        self.actions = actions
        window.onEscape = { actions.dismiss() }
        window.onLostKeyboard = lostKeyboard
    }

    /// Load fonts, symbols and layout ahead of the first key press. Nothing is ordered on screen.
    package func prepare() {
        guard let draft, !window.isVisible else { return }
        for phase in [OverlayState.Phase.composing(ready: false), .working(.previewing), .listening] {
            let state = OverlayState(phase, command: phase == .listening ? "" : Brand.name)
            host.rootView = AnyView(OverlayView(state: state, draft: draft, actions: actions))
            window.setContentSize(host.fittingSize)
            window.displayIfNeeded()
        }
        host.rootView = AnyView(EmptyView())
    }

    package func render(_ state: OverlayState) {
        guard let draft, state.phase != .hidden else {
            window.allowsKeyboard = false
            display = nil
            window.orderOut(nil)
            // A hidden panel keeps no timers, animations or text.
            host.rootView = AnyView(EmptyView())
            return
        }
        let releasesKeyboard = window.isKeyWindow && !state.takesKeyboard
        window.allowsKeyboard = state.takesKeyboard
        host.rootView = AnyView(OverlayView(state: state, draft: draft, actions: actions))
        place(avoiding: state.avoiding)
        // Ordering out hands the keyboard back to the active app before the agent is started.
        if releasesKeyboard { window.orderOut(nil) }
        window.orderFrontRegardless()
        if state.takesKeyboard, !window.isKeyWindow { window.makeKey() }
    }

    private func place(avoiding target: CGRect?) {
        let map = ScreenMap.current()
        let active = NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        guard let screen = map.displays.first(where: { $0.id == display })
                ?? map.displays.first(where: { $0.id == active?.uint32Value }) ?? map.displays.first else { return }
        display = screen.id
        host.layoutSubtreeIfNeeded()
        let frame = OverlayPlacement.frame(size: host.fittingSize, in: screen.visible,
                                           avoiding: target.flatMap(map.flipped))
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true)
        window.invalidateShadow()
    }
}
