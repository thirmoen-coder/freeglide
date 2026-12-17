import AppKit
import SwiftUI
import FreeglideCore
import FreeglideUI

/// Keep launch work after the menu bar item, and stop everything before the process ends.
@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController(services: .live())
    private var hasReplied = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let showWindow = !Self.startedAtLogin
        Task { await controller.start(showWindow: showWindow) }
    }

    /// The app is already running in the menu bar, so a new click on its icon opens the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.showMainWindow()
        return false
    }

    private static var startedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A service that hangs must not keep the app alive.
        for work in [controller.shutDown, { try? await Task.sleep(for: .seconds(1)) }] {
            Task {
                await work()
                guard !self.hasReplied else { return }
                self.hasReplied = true
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}

/// Menu bar entry point. The UI library owns all testable presentation logic.
@main
public struct Application: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    public init() {}

    public var body: some Scene {
        MenuBarExtra {
            MenuContent(app: delegate.controller)
        } label: {
            MenuBarIcon(app: delegate.controller)
        }
    }
}
