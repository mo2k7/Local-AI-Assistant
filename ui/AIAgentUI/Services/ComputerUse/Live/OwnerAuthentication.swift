#if os(macOS)
import Foundation
@preconcurrency import LocalAuthentication

// Device-owner authentication for high-risk guard approvals (Ruling 100).
//
// A high-risk "Allow" (shell, credential, purchase, delete, permission,
// settings — or any card the backend marks `owner_auth: true`) is approved
// only after Touch ID, with the login password as the fallback
// (`.deviceOwnerAuthentication`). Every attempt uses a FRESH context with
// `touchIDAuthenticationAllowableReuseDuration = 0`, so an earlier unlock is
// never reused. The reason string is short and never contains agent text.

/// Authenticates the device owner. Injected so tests never trigger real auth.
@MainActor
protocol OwnerAuthenticating: AnyObject {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void)
}

/// One authentication attempt's context (wraps `LAContext`; faked in tests).
@MainActor
protocol OwnerAuthContext: AnyObject {
    func setAllowableReuseDuration(_ seconds: TimeInterval)
    func evaluateDeviceOwner(reason: String, reply: @escaping @Sendable (Bool) -> Void)
}

@MainActor
final class LAContextBox: OwnerAuthContext {
    private let context = LAContext()

    func setAllowableReuseDuration(_ seconds: TimeInterval) {
        context.touchIDAuthenticationAllowableReuseDuration = seconds
    }

    func evaluateDeviceOwner(reason: String, reply: @escaping @Sendable (Bool) -> Void) {
        Self.evaluate(context, reason: reason, reply: reply)
    }

    /// LocalAuthentication replies on its own queue: the reply block is built
    /// here, nonisolated (never inferred @MainActor — see the C1 tap trap).
    nonisolated static func evaluate(_ context: LAContext, reason: String,
                                     reply: @escaping @Sendable (Bool) -> Void) {
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { @Sendable ok, _ in
            reply(ok)
        }
    }
}

@MainActor
final class LAOwnerAuthenticator: OwnerAuthenticating {
    private let makeContext: @MainActor () -> OwnerAuthContext
    /// Contexts awaiting their reply (kept alive until then).
    private var inFlight: [ObjectIdentifier: OwnerAuthContext] = [:]

    init(makeContext: @escaping @MainActor () -> OwnerAuthContext = { LAContextBox() }) {
        self.makeContext = makeContext
    }

    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        let context = makeContext()          // fresh per attempt
        context.setAllowableReuseDuration(0) // never reuse an earlier unlock
        let key = ObjectIdentifier(context)
        inFlight[key] = context
        context.evaluateDeviceOwner(reason: reason) { [weak self] ok in
            Task { @MainActor in
                self?.inFlight[key] = nil
                completion(ok)
            }
        }
    }
}
#endif
