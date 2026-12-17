import AppKit
import SwiftUI
import FreeglideCore

/// The menu itself. Opening it does not activate the app, so the window behind stays the target.
public struct MenuContent: View {
    private let app: AppController
    @ObservedObject private var session: SessionModel
    @ObservedObject private var setup: SetupModel

    /// A standalone menu with its own controller. The app shares one controller with the menu bar icon.
    public init(services: AppServices) { self.init(app: AppController(services: services)) }

    public init(app: AppController) {
        self.app = app
        session = app.session
        setup = app.setup
    }

    public var body: some View {
        Text(verbatim: AppStrings.menuStatus(session.overlay.phase))
        if !setup.canAct {
            Button(AppStrings.openPermissions) { app.openSettings(.permissions) }
        }
        Divider()
        if session.overlay.canStop {
            Button(AppStrings.stop) { session.stop() }
        }
        Button(setup.writeShortcutActive ? "\(AppStrings.write)  \(AppStrings.writeShortcutKeys)" : AppStrings.write) {
            session.compose()
        }
        Divider()
        Button(AppStrings.recipesMenu) { app.openSettings(.recipes) }
        Button(AppStrings.activityMenu) { app.openSettings(.activity) }
        Button(AppStrings.settings) { app.openSettings() }.keyboardShortcut(",")
        Button(AppStrings.helpMenu) { app.openSettings(.help) }
        Button(AppStrings.welcomeMenu) { app.openWelcome() }
        Divider()
        Button(AppStrings.quitApp) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}

/// The icon keeps its shape. A dot and the spoken label tell whether something is going on.
public struct MenuBarIcon: View {
    @ObservedObject private var session: SessionModel
    public init(app: AppController) { session = app.session }

    public var body: some View {
        Image(nsImage: BrandSymbol.menuImage(active: session.overlay.canStop))
            .accessibilityLabel(AppStrings.menuStatus(session.overlay.phase))
    }
}
