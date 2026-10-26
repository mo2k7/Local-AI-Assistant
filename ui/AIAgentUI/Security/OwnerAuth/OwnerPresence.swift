import Foundation
#if os(macOS)
import LocalAuthentication
#endif

/// A one-signature lease. It is never shared between owner gestures.
final class OwnerPresenceContext: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var ended = false
    #if os(macOS)
    let laContext: LAContext?
    init(laContext: LAContext? = nil) { self.laContext = laContext }
    #else
    init() {}
    #endif
    var signaturesMade: Int { lock.withLock { count } }
    var invalidated: Bool { lock.withLock { ended } }
    enum Failure: Error { case consumed }
    func noteSignature() throws {
        try lock.withLock {
            guard !ended, count == 0 else { throw Failure.consumed }
            count = 1
        }
    }
    func invalidate() {
        let shouldInvalidate = lock.withLock { () -> Bool in
            guard !ended else { return false }; ended = true; return true
        }
        #if os(macOS)
        if shouldInvalidate { laContext?.invalidate() }
        #endif
    }
}
enum OwnerPresenceResult: Sendable { case granted(OwnerPresenceContext), cancelled, failed }
@MainActor protocol OwnerPresenceChecking: AnyObject {
    func begin(reason: String, completion: @escaping @MainActor (OwnerPresenceResult) -> Void)
    func cancel()
}
#if os(macOS)
@MainActor final class LAKeyUsePresence: OwnerPresenceChecking {
    private var current: OwnerPresenceContext?
    private var attempt = UUID()
    func begin(reason: String, completion: @escaping @MainActor (OwnerPresenceResult) -> Void) {
        cancel()
        let id = UUID(); attempt = id
        let la = LAContext()
        la.touchIDAuthenticationAllowableReuseDuration = 0
        let context = OwnerPresenceContext(laContext: la)
        current = context
        do {
            let control = try OwnerKeyAccess.control()
            la.evaluateAccessControl(control, operation: .useKeySign, localizedReason: reason) { [weak self] success, error in
                let cancelled = (error as? LAError).map {
                    [.userCancel, .appCancel, .systemCancel].contains($0.code)
                } ?? false
                Task { @MainActor in
                    guard let self, self.attempt == id else { context.invalidate(); return }
                    self.current = nil
                    if success { completion(.granted(context)) }
                    else { context.invalidate(); completion(cancelled ? .cancelled : .failed) }
                }
            }
        } catch {
            context.invalidate(); current = nil; completion(.failed)
        }
    }
    func cancel() { attempt = UUID(); current?.invalidate(); current = nil }
}
#endif
