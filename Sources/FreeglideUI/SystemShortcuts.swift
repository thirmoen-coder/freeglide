import Carbon.HIToolbox
import FreeglideCore

/// Two shortcuts that need no permission. Only these exact keys reach the app, nothing else is observed.
@MainActor
package protocol ShortcutRegistry: AnyObject {
    var onWrite: () -> Void { get set }
    var onEscape: () -> Void { get set }
    /// Return false if another app already owns the combination.
    func setWrite(_ active: Bool) -> Bool
    /// Esc is taken from other apps while active. Use only during a session without keyboard monitoring.
    func setEscape(_ active: Bool)
}

@MainActor
package final class SystemShortcuts: ShortcutRegistry {
    package var onWrite: () -> Void = {}
    package var onEscape: () -> Void = {}
    private var keys: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private static let signature = OSType(0x5256_4E53)

    package init() {}

    package func setWrite(_ active: Bool) -> Bool {
        set(1, active, key: kVK_Space, modifiers: controlKey | shiftKey)
    }

    package func setEscape(_ active: Bool) { _ = set(2, active, key: kVK_Escape, modifiers: 0) }

    private func set(_ id: UInt32, _ active: Bool, key: Int, modifiers: Int) -> Bool {
        if !active {
            if let reference = keys.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
            return true
        }
        guard keys[id] == nil else { return true }
        guard install() else { return false }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        keys[id] = reference
        return true
    }

    private func install() -> Bool {
        guard handler == nil else { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Carbon delivers on the main thread. This object lives as long as the app.
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr
            else { return OSStatus(eventNotHandledErr) }
            let key = id.id
            let address = UInt(bitPattern: context)
            return MainActor.assumeIsolated {
                guard let pointer = UnsafeRawPointer(bitPattern: address) else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<SystemShortcuts>.fromOpaque(pointer).takeUnretainedValue()
                if key == 1 { owner.onWrite() } else { owner.onEscape() }
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        return status == noErr
    }
}
