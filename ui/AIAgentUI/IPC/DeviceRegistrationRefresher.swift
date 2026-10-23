import Foundation

/// Final review D1: the backend reads the app's capabilities (for example
/// `shell.sudo_touch_id`) only from `device.register`, which used to be sent only on
/// connect. After the owner set up Touch ID for sudo in Terminal, every sudo request
/// kept being refused until a reconnect. This re-sends `device.register` (idempotent)
/// whenever the capability set differs from the one last registered on this
/// connection; AppState calls it when the sudo setup sheet closes and when the app
/// becomes active again (the owner returning from Terminal).
@MainActor
final class DeviceRegistrationRefresher {
    private let capabilities: () -> [String]
    private let register: ([String]) async throws -> Void
    /// What this connection last registered (sorted); nil while not registered.
    private(set) var lastRegistered: [String]?
    private var inFlight = false

    init(capabilities: @escaping () -> [String],
         register: @escaping ([String]) async throws -> Void) {
        self.capabilities = capabilities
        self.register = register
    }

    /// Records the capabilities a connect-time `device.register` just sent.
    func didRegister(_ names: [String]) {
        lastRegistered = names.sorted()
    }

    /// Forgets the registration (the connection is gone).
    func reset() {
        lastRegistered = nil
    }

    /// Re-registers when the capability set changed since the last registration.
    /// Returns whether a `device.register` was sent successfully.
    @discardableResult
    func refreshIfChanged() async -> Bool {
        guard let last = lastRegistered, !inFlight else { return false }
        let now = capabilities().sorted()
        guard now != last else { return false }
        inFlight = true
        defer { inFlight = false }
        do {
            try await register(now)
            if lastRegistered != nil { lastRegistered = now }
            return true
        } catch {
            return false  // keep the old set: the next trigger tries again
        }
    }
}
