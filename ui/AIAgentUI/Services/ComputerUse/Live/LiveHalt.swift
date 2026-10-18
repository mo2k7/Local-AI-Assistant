#if os(macOS)
import Foundation

/// A synchronous, lock-protected stop flag shared by the agent and its
/// executor (K2). The kill switch, Stop, a take-over and a session end set it
/// BEFORE they cancel tasks; every input-injection choke point checks it (plus
/// `Task.isCancelled`), so nothing is posted, pressed, set, opened or spawned
/// once it is set, even by work that was already past its pre-check. Only an
/// owner-approved new task clears it. `.shared` is the app's instance; tests
/// use their own so they can't interfere with each other.
final class LiveHalt: @unchecked Sendable {
    static let shared = LiveHalt()

    private let lock = NSLock()
    private var halted = false

    init() {}

    var isHalted: Bool {
        lock.lock(); defer { lock.unlock() }
        return halted
    }

    func halt() {
        lock.lock(); halted = true; lock.unlock()
    }

    func clear() {
        lock.lock(); halted = false; lock.unlock()
    }
}
#endif
