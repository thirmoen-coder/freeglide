import ApplicationServices
import AVFoundation
import Foundation
import IOKit.hid
import FreeglideCore
import Synchronization

/// The system calls behind the three permissions. `read` is passive, `ask` may show a macOS dialog.
package struct PermissionGateway: Sendable {
    package var read: @Sendable (Permission) -> PermissionState
    package var ask: @Sendable (Permission) async -> Void

    package init(read: @escaping @Sendable (Permission) -> PermissionState,
                 ask: @escaping @Sendable (Permission) async -> Void) {
        self.read = read
        self.ask = ask
    }

    static let system = PermissionGateway(read: { permission in
        switch permission {
        case .accessibility:
            // macOS does not tell whether the person has said no or has not been asked.
            return AXIsProcessTrusted() ? .granted : .undecided
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .undecided
            default: return .denied
            }
        case .inputMonitoring:
            switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
            case kIOHIDAccessTypeGranted: return .granted
            case kIOHIDAccessTypeDenied: return .denied
            default: return .undecided
            }
        }
    }, ask: { permission in
        switch permission {
        case .accessibility:
            // The literal value of kAXTrustedCheckOptionPrompt, which is not concurrency-safe in this SDK.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .microphone:
            // macOS ends a process that asks without a stated purpose, for example a bare test binary.
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else { return }
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .inputMonitoring:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
    })
}

/// No permission check or system prompt as a side effect of initialization.
public struct SystemPermissions: PermissionService {
    private final class Asked: Sendable {
        private let values = Mutex(Set<Permission>())
        func insert(_ value: Permission) { values.withLock { _ = $0.insert(value) } }
        func contains(_ value: Permission) -> Bool { values.withLock { $0.contains(value) } }
    }

    private let gateway: PermissionGateway
    private let asked = Asked()

    public init() { self.init(gateway: .system) }
    package init(gateway: PermissionGateway) { self.gateway = gateway }

    /// Safe to call at any time, including at launch and while polling.
    public func status(_ permission: Permission) async -> PermissionState {
        let state = gateway.read(permission)
        return state == .undecided && asked.contains(permission) ? .denied : state
    }

    /// Call only from a button that names this permission.
    public func request(_ permission: Permission) async -> PermissionState {
        if gateway.read(permission) == .granted { return .granted }
        await gateway.ask(permission)
        asked.insert(permission)
        return await status(permission)
    }
}
