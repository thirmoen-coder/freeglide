import AppKit
import CoreAudio
import FreeglideCore
@preconcurrency import ScreenCaptureKit

/// System appearance through System Events. The script is a closed literal, runs on
/// the main thread as NSAppleScript requires, and gives up after five seconds.
package protocol AppearanceControl: Sendable {
    /// Never shows a prompt.
    func consent() async -> SkillAccessState
    @MainActor func run(_ dark: Bool) throws
    func isDark() -> Bool
}

package struct SystemAppearance: AppearanceControl {
    package init() {}

    static let events = "com.apple.systemevents"

    static func script(_ dark: Bool) -> String {
        """
        tell application "System Events"
            with timeout of 5 seconds
                set dark mode of appearance preferences to \(dark ? "true" : "false")
            end timeout
        end tell
        """
    }

    /// AEDeterminePermissionToAutomateTarget needs System Events to run. A background
    /// helper without windows is started hidden; it changes nothing by itself.
    static func ensureRunning() async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: events).isEmpty else { return }
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/System Events.app", isDirectory: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        for _ in 0..<20 where NSRunningApplication.runningApplications(withBundleIdentifier: events).isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// `ask` shows the Automation prompt and blocks, so never call it on the main thread.
    static func consent(ask: Bool) -> SkillAccessState {
        guard SkillAccess.hasUsageText(.automation),
              let target = NSAppleEventDescriptor(bundleIdentifier: events).aeDesc else { return .unavailable }
        let status = AEDeterminePermissionToAutomateTarget(target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch Int(status) {
        case Int(noErr): return .granted
        case Int(errAEEventNotPermitted): return .denied
        // -1744 before the first prompt, -600 when System Events is not running.
        default: return .notDetermined
        }
    }

    package func consent() async -> SkillAccessState {
        guard SkillAccess.hasUsageText(.automation) else { return .unavailable }
        await Self.ensureRunning()
        return await Task.detached { Self.consent(ask: false) }.value
    }

    @MainActor package func run(_ dark: Bool) throws {
        guard let script = NSAppleScript(source: Self.script(dark)) else { throw FreeglideError.unavailable }
        var problem: NSDictionary?
        _ = script.executeAndReturnError(&problem)
        guard problem == nil else { throw FreeglideError.verificationFailed }
    }

    package func isDark() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

extension MacServices {
    package func volume(_ level: Int, permit: ExecutionPermit) throws {
        let output = try SoundOutput()
        try permit.beginDispatch()
        try output.set(level)
    }

    /// Like the volume keys, raising the volume also turns muted sound back on.
    package func changeVolume(by step: Int, permit: ExecutionPermit) throws -> Int {
        let output = try SoundOutput()
        let level = min(100, max(0, try output.level() + step))
        try permit.beginDispatch()
        try output.set(level)
        if step > 0, output.canMute { try output.mute(false) }
        return level
    }

    package func mute(_ muted: Bool, permit: ExecutionPermit) throws {
        let output = try SoundOutput()
        guard output.canMute else { throw FreeglideError.unsupported }
        try permit.beginDispatch()
        try output.mute(muted)
    }
}

/// The default output device. Every change is read back before it counts as done.
private struct SoundOutput {
    let device: AudioDeviceID
    private var volume: AudioObjectPropertyAddress
    private var muting = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                    mScope: kAudioDevicePropertyScopeOutput,
                                                    mElement: kAudioObjectPropertyElementMain)

    init() throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { throw FreeglideError.unavailable }
        address.mScope = kAudioDevicePropertyScopeOutput
        address.mSelector = kAudioDevicePropertyVolumeScalar
        if !AudioObjectHasProperty(device, &address) {
            address.mSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        }
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else {
            throw FreeglideError.unsupported
        }
        self.device = device
        volume = address
    }

    var canMute: Bool {
        var address = muting
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    func level() throws -> Int {
        var address = volume
        var value: Float32 = -1
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              (0...1).contains(value) else { throw FreeglideError.unavailable }
        return Int((value * 100).rounded())
    }

    func set(_ level: Int) throws {
        var address = volume
        var desired = Float32(level) / 100
        var actual: Float32 = -1
        var size = UInt32(MemoryLayout.size(ofValue: desired))
        guard AudioObjectSetPropertyData(device, &address, 0, nil, size, &desired) == noErr,
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &actual) == noErr,
              abs(actual - desired) < 0.01 else { throw FreeglideError.verificationFailed }
    }

    func mute(_ muted: Bool) throws {
        var address = muting
        var desired: UInt32 = muted ? 1 : 0
        var actual: UInt32 = 2
        var size = UInt32(MemoryLayout.size(ofValue: desired))
        guard AudioObjectSetPropertyData(device, &address, 0, nil, size, &desired) == noErr,
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &actual) == noErr,
              actual == desired else { throw FreeglideError.verificationFailed }
    }
}

extension MacServices {
    /// Asks nothing during a command. Missing Automation access is explained instead.
    package func dark(_ enabled: Bool, permit: ExecutionPermit) async throws {
        guard await appearance.consent() == .granted else { throw FreeglideError.permissionDenied }
        try permit.checkLive()
        try permit.beginDispatch()
        try await appearance.run(enabled)
        for _ in 0..<20 {
            try permit.checkLive()
            if appearance.isDark() == enabled { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw FreeglideError.verificationFailed
    }

    package func capture(permit: ExecutionPermit) async throws -> String {
        guard CGPreflightScreenCaptureAccess() else { throw FreeglideError.permissionDenied }
        let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let main = all.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
            throw FreeglideError.noMatch
        }
        let excluded = all.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: main, excludingApplications: excluded, exceptingWindows: [])
        let config = SCStreamConfiguration()
        // Points times the display scale, so a Retina screen is captured at full sharpness.
        let size = SkillText.pixels(filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        config.width = size.width
        config.height = size.height
        try permit.checkLive()
        try permit.beginDispatch()
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw FreeglideError.storageFailed
        }
        let base = SkillText.screenshotName(Date())
        for attempt in 1...9 {
            let name = attempt == 1 ? base + ".png" : base + " (\(attempt)).png"
            let url = files.root.appendingPathComponent(name)
            guard url.resolvingSymlinksInPath().path == url.path else { throw FreeglideError.restricted }
            try permit.checkLive()
            do {
                try png.write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                continue
            }
            guard try Data(contentsOf: url) == png else { throw FreeglideError.verificationFailed }
            return SkillText.captured(name)
        }
        throw FreeglideError.staleTarget
    }
}
