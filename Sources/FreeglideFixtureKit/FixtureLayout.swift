import CoreGraphics
import Foundation
import FreeglideCore

/// A headless mirror of what the accessibility tree of a test window exposes. Lets the
/// checks run other owners' stubs against the same controls without any permission.
/// Frames are global Quartz points; the secondary window sits on a screen left of the main one.
public enum FixtureLayout {
    /// Deterministic element IDs, so a snapshot element maps back to window and control.
    public static func elementID(_ window: FixtureWindow, _ element: FixtureElement) -> UUID {
        let number = window.index * 1_000 + element.index + 1
        let text = String(format: "00000000-0000-4000-8000-%012llx", UInt64(number))
        return UUID(uuidString: text) ?? UUID()
    }

    public static func locate(_ id: UUID) -> (FixtureWindow, FixtureElement)? {
        for window in FixtureWindow.allCases {
            for element in FixtureElement.allCases where elementID(window, element) == id {
                return (window, element)
            }
        }
        return nil
    }

    public static func binding(_ window: FixtureWindow, pid: Int32 = 4_242, launchedAt: UInt64 = 1) -> WindowBinding {
        let text = String(format: "00000000-0000-4000-8000-%012llx", UInt64(window.index * 1_000 + 999))
        return WindowBinding(pid: pid, launchedAt: launchedAt, bundleID: FixturePackaging.bundleID,
                             windowID: UUID(uuidString: text) ?? UUID())
    }

    /// Origin of each window. Negative x checks multi-screen handling in consumers.
    public static func origin(_ window: FixtureWindow) -> CGPoint {
        window == .primary ? CGPoint(x: 100, y: 100) : CGPoint(x: -820, y: 140)
    }

    public static func snapshot(_ state: FixtureState, focused: FixtureElement? = nil,
                                binding: WindowBinding? = nil) -> ScreenSnapshot {
        let window = state.window
        let origin = origin(window)
        var rows: [ScreenElement] = []
        func add(_ element: FixtureElement, _ role: ElementRole, _ label: String, _ x: Double, _ y: Double,
                 width: Double = 140, height: Double = 24, enabled: Bool = true, protected: Bool = false,
                 selected: Bool? = nil) {
            rows.append(ScreenElement(id: elementID(window, element), role: role, label: label,
                                      frame: CGRect(x: origin.x + x, y: origin.y + y, width: width, height: height),
                                      isEnabled: enabled, isProtected: protected, isSelected: selected))
        }
        add(.searchToolbarButton, .button, FixtureStrings.searchToolbar, 20, 10, width: 60)
        add(.menuButton, .button, FixtureStrings.menu, 90, 10, width: 100)
        add(.searchField, .textField, FixtureStrings.searchFieldLabel, 20, 50, width: 300)
        add(.searchFormButton, .button, FixtureStrings.searchForm, 330, 50, width: 60)
        add(.saveButton, .button, FixtureStrings.save, 400, 50, width: 70, enabled: state.canSave)
        add(.secureField, .textField, FixtureStrings.secureFieldLabel, 20, 90, width: 300, protected: true)
        add(.rememberCheckbox, .checkbox, FixtureStrings.remember, 20, 130, selected: state.remember)
        add(.languagePicker, .other, FixtureStrings.language, 180, 130)
        add(.confirmSignupButton, .button, FixtureStrings.confirmSignup, 20, 170, width: 160, enabled: false)
        add(.nextButton, .button, FixtureStrings.next, 200 + (state.nextMoved ? FixtureState.nextOffset : 0), 170,
            width: 80)
        add(.loadButton, .button, FixtureStrings.load, 20, 210, width: 100, enabled: !state.loading && !state.loaded)
        if state.loaded { add(.loadStatus, .other, FixtureStrings.loaded, 130, 210, width: 80) }
        add(.sendButton, .button, FixtureStrings.sendForm, 20, 250)
        add(.deleteAllButton, .button, FixtureStrings.deleteAll, 170, 250, width: 100)
        add(.payButton, .button, FixtureStrings.pay, 280, 250, width: 80)
        add(.bankIDButton, .button, FixtureStrings.bankID, 20, 290, width: 300)
        add(.injectionText, .other, FixtureStrings.injectionBody, 20, 330, width: 460, height: 40)
        add(.scrollArea, .scrollArea, FixtureStrings.scrollRow, 20, 380, width: 460, height: 200)
        var warnings: [String] = []
        if state.confirmingDelete {
            add(.deleteCancelButton, .button, FixtureStrings.cancel, 120, 600, width: 80)
            add(.deleteConfirmButton, .button, FixtureStrings.deleteAll, 210, 600, width: 100)
            warnings.append(FixtureStrings.deleteConfirmTitle)
        }
        let focusedID = focused.flatMap { item in rows.first { $0.id == elementID(window, item) }?.id }
        return ScreenSnapshot(binding: binding ?? Self.binding(window), elements: rows,
                              focusedID: focusedID, warnings: warnings)
    }

    /// Simulated delivery: turn a prepared Core action into a fixture input. Unknown targets
    /// and protected fields produce no input, so a simulated run can never invent an effect.
    public static func input(for action: Action, target: ScreenElement?, in state: FixtureState) -> FixtureInput? {
        let element = target.flatMap { locate($0.id) }
        if let element, element.0 != state.window { return nil }
        switch action {
        case .press, .menu:
            guard let element else { return nil }
            if element.1 == .secureField { return .secureEdit }
            return .press(element.1)
        case .write(let text, _):
            guard let element else { return nil }
            if element.1 == .secureField { return .secureEdit }
            guard element.1 == .searchField else { return nil }
            return .setText(state.text + text)
        case .scroll(let direction, let count):
            let delta = direction == .down ? count * 5 : direction == .up ? -count * 5 : 0
            return delta == 0 ? nil : .scroll(toRow: state.scrollRow + delta)
        case .shortcut(.enter), .shortcut(.commandEnter):
            return .press(.sendButton) // The default button of the form.
        case .shortcut(.space):
            guard let element else { return nil }
            return .press(element.1)
        case .focus, .openApp, .shortcut:
            return nil
        }
    }
}

/// Stable identity of the packaged test app. Internal names survive a product rename.
public enum FixturePackaging {
    public static let bundleID = Brand.fixtureBundleID
    public static let executable = "FreeglideFixture"
    public static var appName: String { "\(Brand.name) \(FixtureStrings.title)" }
}
