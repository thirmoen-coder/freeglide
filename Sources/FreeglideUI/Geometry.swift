import AppKit
import CoreGraphics

/// One connected display. `frame` and `visible` are AppKit points, with the origin at the lower left.
package struct Display: Sendable, Equatable {
    package let id: UInt32
    package let frame: CGRect
    package let visible: CGRect
    package let scale: CGFloat

    package init(id: UInt32, frame: CGRect, visible: CGRect? = nil, scale: CGFloat) {
        self.id = id
        self.frame = frame
        self.visible = visible ?? frame
        self.scale = scale > 0 ? scale : 1
    }
}

/// Where to draw a marker on one display. `ring` is relative to the window, with a lower-left origin.
package struct MarkerPlacement: Sendable, Equatable {
    package let display: UInt32
    package let window: CGRect
    package let ring: CGRect
}

/// Quartz measures down from the top of the primary display. AppKit measures up from its bottom.
/// Both use points, so only pixel alignment depends on the scale of each display.
package struct ScreenMap: Sendable, Equatable {
    /// The first display is the one with the menu bar and the shared origin.
    package let displays: [Display]

    package init(_ displays: [Display]) { self.displays = displays }

    @MainActor static func current() -> ScreenMap {
        ScreenMap(NSScreen.screens.enumerated().map { index, screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            let id = (screen.deviceDescription[key] as? NSNumber)?.uint32Value ?? UInt32(index)
            return Display(id: id, frame: screen.frame, visible: screen.visibleFrame, scale: screen.backingScaleFactor)
        })
    }

    private static func usable(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite)
            && rect.size.width >= 1 && rect.size.height >= 1
    }

    /// The same formula converts in both directions.
    package func flipped(_ rect: CGRect) -> CGRect? {
        guard let primary = displays.first, Self.usable(rect) else { return nil }
        return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    package func display(containing quartz: CGRect) -> Display? {
        guard let rect = flipped(quartz) else { return nil }
        return displays.max { area(rect.intersection($0.frame)) < area(rect.intersection($1.frame)) }
            .flatMap { rect.intersects($0.frame) ? $0 : nil }
    }

    /// Split per display, since a window may not be drawn across two separate spaces.
    /// Empty when no part of the target can be seen.
    package func placements(for quartz: CGRect, padding: CGFloat = 16) -> [MarkerPlacement] {
        guard let target = flipped(quartz) else { return [] }
        return displays.compactMap { display in
            let seen = target.intersection(display.frame)
            guard !seen.isNull, seen.width >= 1, seen.height >= 1 else { return nil }
            let window = aligned(target.insetBy(dx: -padding, dy: -padding).intersection(display.frame), display.scale)
            let ring = aligned(target, display.scale).offsetBy(dx: -window.minX, dy: -window.minY)
            return MarkerPlacement(display: display.id, window: window, ring: ring)
        }
    }

    private func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }

    private func aligned(_ rect: CGRect, _ scale: CGFloat) -> CGRect {
        let minX = (rect.minX * scale).rounded(.down) / scale
        let minY = (rect.minY * scale).rounded(.down) / scale
        let maxX = (rect.maxX * scale).rounded(.up) / scale
        let maxY = (rect.maxY * scale).rounded(.up) / scale
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// The panel must never cover its own target. A covered button can neither be seen nor hit-tested.
package enum OverlayPlacement {
    package static func frame(size: CGSize, in visible: CGRect, avoiding target: CGRect?) -> CGRect {
        let margin: CGFloat = 24
        let size = CGSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
        let centre = visible.midX - size.width / 2
        let left = min(visible.minX + margin, visible.maxX - size.width)
        let right = max(visible.maxX - margin - size.width, visible.minX)
        let bottom = min(visible.minY + margin, visible.maxY - size.height)
        let top = max(visible.maxY - margin - size.height, visible.minY)
        let places = [(centre, bottom), (centre, top), (right, bottom), (left, bottom), (right, top), (left, top)]
            .map { CGRect(origin: CGPoint(x: $0.0.rounded(), y: $0.1.rounded()), size: size) }
        guard let target else { return places[0] }
        func overlap(_ rect: CGRect) -> CGFloat {
            let shared = rect.insetBy(dx: -16, dy: -16).intersection(target)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return places.reduce(places[0]) { overlap($1) < overlap($0) ? $1 : $0 }
    }
}
