import FreeglideCore
import Synchronization

/// Lets the keyboard thread stop the current run without waiting for the main actor.
package final class InterruptGate: Sendable {
    private let current = Mutex<StopSignal?>(nil)

    package init() {}

    /// The newest session owns the gate. An interrupt before this point belongs to nobody.
    package func arm(_ signal: StopSignal) { current.withLock { $0 = signal } }

    package func disarm(_ signal: StopSignal) {
        current.withLock { if $0 === signal { $0 = nil } }
    }

    package func interrupt() { current.withLock { $0 }?.stop() }
}
