import Carbon.HIToolbox
import CoreGraphics
import Foundation
import FreeglideCore

// Package scope lets the command-line checks supply layouts in debug and release builds.
package protocol KeyboardLayout: Sendable {
    @MainActor func current() throws -> KeyMap
}

struct KeyStroke: Sendable {
    let code: CGKeyCode
    let flags: CGEventFlags

    init(_ code: Int, _ flags: CGEventFlags = []) {
        self.code = CGKeyCode(code)
        self.flags = flags
    }
}

package struct KeyMap: Sendable {
    private let candidates: [Character: [KeyStroke]]

    // Scan the printable section, excluding the numeric keypad and physical special keys.
    // A nil translation also covers a dead key or an output of more than one scalar.
    package init(translate: (CGKeyCode, CGEventFlags) -> Character?) {
        var keys: [Character: [KeyStroke]] = [:]
        for code in 0...50 where ![kVK_Return, kVK_Tab, kVK_Space].contains(code) {
            let key = CGKeyCode(code)
            guard let base = translate(key, []), translate(key, .maskCommand) == base else { continue }
            keys[base, default: []].append(KeyStroke(code, .maskCommand))
            // Some layouts ignore Shift on the Command layer (including US "+").
            // Never derive a shifted letter command: e.g. Cmd-Shift-Q is not Cmd-Q.
            if !base.isLetter, let shifted = translate(key, .maskShift),
               !shifted.isLetter, shifted != base,
               let commandShift = translate(key, [.maskCommand, .maskShift]),
               commandShift == base || commandShift == shifted {
                keys[shifted, default: []].append(KeyStroke(code, [.maskCommand, .maskShift]))
            }
        }
        candidates = keys
    }

    func stroke(for shortcut: Shortcut) throws -> KeyStroke {
        switch shortcut {
        case .nextTab: KeyStroke(kVK_Tab, .maskControl)
        case .previousTab: KeyStroke(kVK_Tab, [.maskControl, .maskShift])
        case .back: KeyStroke(kVK_LeftArrow, .maskCommand)
        case .forward: KeyStroke(kVK_RightArrow, .maskCommand)
        case .enter: KeyStroke(kVK_Return)
        case .commandEnter: KeyStroke(kVK_Return, .maskCommand)
        case .space: KeyStroke(kVK_Space)
        case .tab: KeyStroke(kVK_Tab)
        case .zoomIn: try command("+")
        case .zoomOut: try command("-")
        case .undo: try command("z")
        case .closeWindow: try command("w")
        case .quit: try command("q")
        }
    }

    private func command(_ symbol: Character) throws -> KeyStroke {
        guard let keys = candidates[symbol], let key = keys.first else { throw FreeglideError.unsupported }
        guard keys.count == 1 else { throw FreeglideError.ambiguous }
        return key
    }
}

struct SystemKeyboard: KeyboardLayout {
    @MainActor func current() throws -> KeyMap {
        // Do not silently use the last Latin layout for an input method.
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { throw FreeglideError.unsupported }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
              let bytes = CFDataGetBytePtr(data) else { throw FreeglideError.unsupported }
        let keyboardType = UInt32(LMGetKbdType())
        return withExtendedLifetime((source, data)) {
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            return KeyMap { code, flags in
                var modifiers = 0
                if flags.contains(.maskCommand) { modifiers |= cmdKey }
                if flags.contains(.maskShift) { modifiers |= shiftKey }
                var dead: UInt32 = 0
                var count = 0
                var unit: UniChar = 0
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8),
                    keyboardType, 0, &dead, 1, &count, &unit
                )
                guard status == noErr, dead == 0, count == 1, let scalar = Unicode.Scalar(unit)
                else { return nil }
                return Character(scalar)
            }
        }
    }
}
