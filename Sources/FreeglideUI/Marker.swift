import AppKit
import QuartzCore
import FreeglideCore

/// A soft frame around the target. It is in the right place from its first frame and only settles inwards.
private final class MarkerView: NSView {
    private let glow = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let ring = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let purple = CGColor(srgbRed: 0x67 / 255, green: 0x59 / 255, blue: 1, alpha: 1)
        for (shape, color, width) in [(glow, purple.copy(alpha: 0.28) ?? purple, 9.0),
                                      (edge, CGColor(gray: 1, alpha: 0.95), 5.0), (ring, purple, 2.5)] {
            shape.fillColor = nil
            shape.strokeColor = color
            shape.lineWidth = width
            layer?.addSublayer(shape)
        }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func draw(_ target: CGRect, scale: CGFloat, animated: Bool) {
        let rect = target.insetBy(dx: -4, dy: -4)
        let radius = min(9, rect.width / 2, rect.height / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [glow, edge, ring] {
            shape.frame = bounds
            shape.contentsScale = scale
            shape.path = path
            shape.removeAllAnimations()
        }
        if animated {
            let outer = CGPath(roundedRect: rect.insetBy(dx: -6, dy: -6), cornerWidth: radius + 5,
                               cornerHeight: radius + 5, transform: nil)
            let settle = CABasicAnimation(keyPath: "path")
            settle.fromValue = outer
            settle.toValue = path
            settle.duration = 0.18
            settle.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            for shape in [glow, edge, ring] { shape.add(settle, forKey: "settle") }
        }
        CATransaction.commit()
    }
}

/// Never key, never clickable, never part of another app's accessibility tree.
private final class MarkerWindow: NSPanel {
    let marker = MarkerView(frame: .zero)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        contentView = marker
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Wait for the display itself, not for an estimate of it.
/// The first refresh takes the new content. The second one means that the first has reached the screen.
@MainActor
private final class FrameWaiter: NSObject {
    private var waiting: CheckedContinuation<Bool, Never>?
    private var link: CADisplayLink?
    private var refreshes = 0

    /// True when a frame has been shown. False if the display is asleep or does not answer in time.
    func next(in view: NSView, limit: Duration = .milliseconds(250)) async -> Bool {
        await withCheckedContinuation { continuation in
            waiting = continuation
            let link = view.displayLink(target: self, selector: #selector(tick))
            self.link = link
            link.add(to: .main, forMode: .common)
            Task {
                try? await Task.sleep(for: limit)
                finish(false)
            }
        }
    }

    @objc private func tick() {
        refreshes += 1
        if refreshes > 1 { finish(true) }
    }

    private func finish(_ presented: Bool) {
        link?.invalidate()
        link = nil
        waiting?.resume(returning: presented)
        waiting = nil
    }
}

@MainActor
package final class MarkerPresenter: MarkerSurface {
    private var windows: [UInt32: MarkerWindow] = [:]
    private var generation = 0

    package init() {}

    /// Create the windows ahead of time. Nothing is shown.
    package func prepare() {
        for display in ScreenMap.current().displays { _ = window(for: display.id) }
    }

    package var visibleFrames: [CGRect] { windows.values.filter(\.isVisible).map(\.frame) }

    package func show(_ target: CGRect) async -> Bool {
        generation += 1
        let mine = generation
        let map = ScreenMap.current()
        let places = map.placements(for: target)
        let used = Set(places.map(\.display))
        for (id, window) in windows where !used.contains(id) { window.orderOut(nil) }
        guard !places.isEmpty else { return false }

        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var last: MarkerView?
        for place in places {
            let window = window(for: place.display)
            window.setFrame(place.window, display: false)
            let scale = map.displays.first { $0.id == place.display }?.scale ?? 2
            window.marker.draw(place.ring, scale: scale, animated: animated)
            window.orderFrontRegardless()
            last = window.marker
        }
        CATransaction.flush()
        guard let last else { return false }
        let presented = await FrameWaiter().next(in: last)
        return presented && mine == generation
    }

    package func hide() {
        generation += 1
        for window in windows.values where window.isVisible { window.orderOut(nil) }
    }

    private func window(for display: UInt32) -> MarkerWindow {
        if let window = windows[display] { return window }
        let window = MarkerWindow()
        windows[display] = window
        return window
    }
}
