import AppKit
import SwiftUI
import FreeglideCore

/// A colour that follows the environment, also when rendered outside a window.
struct Tone: ShapeStyle, Sendable {
    let light: UInt32
    let dark: UInt32
    /// Used when the person has asked macOS for more contrast.
    var strongLight: UInt32?
    var strongDark: UInt32?

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let strong = environment.colorSchemeContrast == .increased
        let hex = environment.colorScheme == .dark
            ? (strong ? strongDark ?? dark : dark)
            : (strong ? strongLight ?? light : light)
        return Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                     blue: Double(hex & 0xFF) / 255).resolve(in: environment)
    }
}

/// Palette shared with the website. Risk colours are reserved for risk and always come with text and a shape.
enum Theme {
    static let ink = Tone(light: 0x0D1627, dark: 0xF1F5FF)
    static let muted = Tone(light: 0x4C566A, dark: 0xB6BFD2, strongLight: 0x2B3446, strongDark: 0xE2E8F5)
    static let accent = Tone(light: 0x4942C2, dark: 0xABA7FF)
    static let onAccent = Tone(light: 0xFFFFFF, dark: 0x0D1627)
    static let page = Tone(light: 0xFFFFFF, dark: 0x0F1522)
    static let card = Tone(light: 0xF3F6FB, dark: 0x1A2335)
    static let panel = Tone(light: 0xFBFCFF, dark: 0x161E2E)
    static let line = Tone(light: 0xD3DAE6, dark: 0x35425E, strongLight: 0x6A7488, strongDark: 0x93A0BD)
    static let selected = Tone(light: 0xE9E8FF, dark: 0x302F5A)

    static func risk(_ level: RiskLevel) -> Tone {
        switch level {
        case .green: Tone(light: 0x17663A, dark: 0x6FD99A)
        case .yellow: Tone(light: 0x7A4D00, dark: 0xFFCF5C)
        case .red: Tone(light: 0xB3201A, dark: 0xFF938A)
        case .black: Tone(light: 0x0D1627, dark: 0xF1F5FF)
        }
    }

    static func riskFill(_ level: RiskLevel) -> Tone {
        switch level {
        case .green: Tone(light: 0xE3F5EA, dark: 0x16321F)
        case .yellow: Tone(light: 0xFFF1CF, dark: 0x3A2D0C)
        case .red: Tone(light: 0xFDE7E5, dark: 0x431A18)
        case .black: Tone(light: 0xE4E8F0, dark: 0x05080F)
        }
    }

    /// Four different silhouettes, so the level reads without colour.
    static func riskSymbol(_ level: RiskLevel) -> String {
        switch level {
        case .green: "checkmark.circle.fill"
        case .yellow: "exclamationmark.triangle.fill"
        case .red: "exclamationmark.octagon.fill"
        case .black: "lock.fill"
        }
    }
}

/// The wordless brand symbol. Three sound bars inside « and », drawn in a 56 by 40 box.
struct BrandSymbol: Shape {
    /// Leave out the bars when something else draws them.
    var bars = BrandSymbol.bars

    static let bars: [(x: CGFloat, half: CGFloat)] = [(21, 7), (28, 16), (35, 10)]
    static let weight: CGFloat = 5.8

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / 56, rect.height / 40)
        let origin = CGPoint(x: rect.midX - 28 * scale, y: rect.midY - 20 * scale)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }
        var path = Path()
        path.move(to: point(13, 9))
        path.addLine(to: point(4, 20))
        path.addLine(to: point(13, 31))
        path.move(to: point(43, 9))
        path.addLine(to: point(52, 20))
        path.addLine(to: point(43, 31))
        for bar in bars {
            path.move(to: point(bar.x, 20 - bar.half))
            path.addLine(to: point(bar.x, 20 + bar.half))
        }
        return path.strokedPath(StrokeStyle(lineWidth: Self.weight * scale, lineCap: .round, lineJoin: .round))
    }

    /// Template image for the menu bar. A dot marks activity without changing the symbol.
    @MainActor static func menuImage(active: Bool) -> NSImage {
        let size = NSSize(width: 24, height: 16)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            let symbol = BrandSymbol().path(in: CGRect(x: 0, y: 1, width: 20, height: 14))
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(symbol.cgPath)
            context.fillPath()
            if active { context.fillEllipse(in: CGRect(x: 19.5, y: 0.5, width: 4.5, height: 4.5)) }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The symbol with moving bars while the microphone is open. Static with reduced motion.
struct ListeningSymbol: View {
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.flatSurfaces) private var flat

    var body: some View {
        if moving && !reduceMotion && !flat { MovingSymbol() } else { BrandSymbol().fill(Theme.accent) }
    }
}

private struct MovingSymbol: NSViewRepresentable {
    func makeNSView(context: Context) -> MovingSymbolView { MovingSymbolView() }
    func updateNSView(_ view: MovingSymbolView, context: Context) {
        view.color = Theme.accent.resolve(in: context.environment).cgColor
    }
}

/// Core Animation moves the bars outside this process. A redraw per frame would take time from speech recognition.
private final class MovingSymbolView: NSView {
    private let quotes = CAShapeLayer()
    private let bars = (0..<3).map { _ in CALayer() }
    var color: CGColor? { didSet { if color != oldValue { needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(quotes)
        for bar in bars { layer?.addSublayer(bar) }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let scale = min(bounds.width / 56, bounds.height / 40)
        guard scale > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        quotes.frame = bounds
        quotes.fillColor = color
        // Symmetric around the middle, so the flipped axis makes no difference.
        quotes.path = BrandSymbol(bars: []).path(in: bounds).cgPath
        // Three unrelated rhythms. They show that the app listens, not how loud it is.
        for (index, bar) in bars.enumerated() {
            let shape = BrandSymbol.bars[index], full = (shape.half * 2 + BrandSymbol.weight) * scale
            bar.backgroundColor = color
            bar.cornerRadius = BrandSymbol.weight * scale / 2
            bar.bounds = CGRect(x: 0, y: 0, width: BrandSymbol.weight * scale, height: full)
            bar.position = CGPoint(x: bounds.midX + (shape.x - 28) * scale, y: bounds.midY)
            let wave = CABasicAnimation(keyPath: "bounds.size.height")
            wave.fromValue = full
            wave.toValue = max(BrandSymbol.weight * scale, full * 0.42)
            wave.duration = [0.61, 0.47, 0.54][index]
            wave.autoreverses = true
            wave.repeatCount = .infinity
            wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bar.add(wave, forKey: "wave")
        }
        CATransaction.commit()
    }
}

private struct FlatSurfaceKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Off-screen rendering cannot sample a desktop. Draw the same solid surface as reduced transparency.
    package var flatSurfaces: Bool {
        get { self[FlatSurfaceKey.self] }
        set { self[FlatSurfaceKey.self] = newValue }
    }
}

/// One floating surface. Liquid Glass with enough tint to keep text readable over any window.
struct FloatingSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.flatSurfaces) private var flat
    private let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    func body(content: Content) -> some View {
        if reduceTransparency || flat || contrast == .increased {
            content.background(Theme.panel, in: shape)
                .overlay(shape.strokeBorder(Theme.line, lineWidth: contrast == .increased ? 1.5 : 1))
                .clipShape(shape)
        } else {
            content
                .background(shape.fill(Theme.panel).opacity(scheme == .dark ? 0.72 : 0.66))
                .glassEffect(.regular, in: shape)
                .clipShape(shape)
        }
    }
}

/// A spoken or typed command is always set as speech, the same way as on the website.
struct CommandText: View {
    let text: String
    var size: CGFloat = 17

    var body: some View {
        Text(verbatim: AppStrings.quoted(text)).font(.system(size: size, design: .serif)).italic()
    }
}

struct RiskBadge: View {
    let level: RiskLevel

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: Theme.riskSymbol(level))
            Text(verbatim: AppStrings.riskName(level)).fontWeight(.semibold)
            Text(verbatim: AppStrings.riskMeaning(level))
        }
        .lineLimit(1)
        .fixedSize()
        .font(.system(size: 12))
        .foregroundStyle(Theme.risk(level))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Theme.riskFill(level), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.risk(level), lineWidth: level >= .red ? 1.5 : 0))
        .accessibilityElement(children: .combine)
    }
}

/// Keep button styling in one place. Visible pressed state, no default action.
struct PillStyle: ButtonStyle {
    enum Kind { case primary, plain }
    var kind: Kind = .plain
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        PillLabel(kind: kind, pressed: configuration.isPressed) { configuration.label }
            .opacity(isEnabled ? 1 : 0.5)
    }
}

struct PillLabel<Label: View>: View {
    let kind: PillStyle.Kind
    var pressed = false
    @ViewBuilder let label: Label

    var body: some View {
        label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(kind == .primary ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(Theme.ink))
            .padding(.horizontal, 14)
            .frame(minHeight: 30)
            .background(kind == .primary ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: kind == .primary ? 0 : 1))
            .brightness(pressed ? -0.08 : 0)
            .scaleEffect(pressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}
