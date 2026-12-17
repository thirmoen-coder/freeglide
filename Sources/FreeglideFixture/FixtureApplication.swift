import Foundation
import FreeglideFixtureKit
import SwiftUI

/// Separate application for permission-gated end-to-end tests. Two independent windows,
/// one shared effect ledger. Set FREEGLIDE_FIXTURE_LEDGER to an absolute path to mirror effects to
/// a private JSONL file, and FREEGLIDE_FIXTURE_SCENARIO to start in a scenario.
public struct FixtureApplication: App {
    @StateObject private var hub = FixtureHub(scenario: FixtureHub.scenario())

    public init() {}

    public var body: some Scene {
        Window(FixtureWindow.primary.title, id: FixtureWindow.primary.rawValue) {
            PrimaryWindow(hub: hub)
        }
        .commands {
            CommandMenu(FixtureStrings.commandMenu) {
                Button(FixtureStrings.resetAll) { hub.resetAll() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
        Window(FixtureWindow.secondary.title, id: FixtureWindow.secondary.rawValue) {
            FixtureView(model: hub.secondary)
        }
    }
}

/// Opens the second window as soon as the first one appears, so both always exist.
private struct PrimaryWindow: View {
    @ObservedObject var hub: FixtureHub
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        FixtureView(model: hub.primary)
            .onAppear { openWindow(id: FixtureWindow.secondary.rawValue) }
    }
}

/// Entry point. `bench …` runs the headless bench and never opens a window.
@main
@MainActor
enum FixtureMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "bench" {
            let result = BenchCommand.run(Array(arguments.dropFirst()))
            if !result.output.isEmpty { print(result.output) }
            if !result.error.isEmpty { FileHandle.standardError.write(Data((result.error + "\n").utf8)) }
            exit(result.status)
        }
        FixtureApplication.main()
    }
}
