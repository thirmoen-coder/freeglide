import Foundation
import FreeglideCore

/// A synthetic screen. Each construction represents an independent window and observation.
struct Sample {
    let button = ScreenElement(role: .button, label: "Søk", frame: CGRect(x: -90, y: 40, width: 80, height: 20),
                               isEnabled: true, isProtected: false)
    let binding = WindowBinding(pid: 42, launchedAt: 9, bundleID: "test.fixture", windowID: UUID())
    let step = PlanStep(.press(.init(label: "Søk")), expecting: .focused)
    let screen: ScreenSnapshot
    init() {
        screen = ScreenSnapshot(binding: binding, elements: [button], focusedID: button.id)
    }
    var proposal: PreparedAction { .init(step: step, snapshot: screen, target: button) }
    var command: Command { .init(text: "Trykk Søk", source: .keyboard, binding: binding) }
}
