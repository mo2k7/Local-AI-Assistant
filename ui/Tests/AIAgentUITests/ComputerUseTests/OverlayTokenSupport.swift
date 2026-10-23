#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
@testable import AIAgentApp

// 13b-2 fix round 1: the app target has no test factory for approval tokens.
// Tests approve a shell command the only way the app can: through a SHELL
// guard card on a real LiveOverlayModel — armed, clicked with a (constructed,
// never posted) hardware click, owner auth succeeding — which records the
// command in `latch`. No window, no event is posted, no real authentication.

@MainActor
private final class ImmediateOwnerAuth: OwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
}

@MainActor
private final class TokenClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    var uptime: TimeInterval = 1_000
}

private func hardwareMouse(_ type: CGEventType, number: Int64, uptime: TimeInterval) -> NSEvent? {
    guard let cg = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type,
                           mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left) else { return nil }
    cg.setIntegerValueField(.mouseEventNumber, value: number)
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

/// Approves `command` in `latch` through the overlay's real chain; returns
/// whether the card's Allow went through (the latch then holds the command).
@MainActor @discardableResult
func approveThroughOverlay(_ latch: ShellApprovalLatch, _ command: String,
                           scope: ShellApprovalLatch.Scope, rights: [String: Any]? = nil,
                           card: ((GuardCard?) -> Void)? = nil) -> Bool {
    let clock = TokenClock()
    let model = LiveOverlayModel(now: { clock.now }, uptime: { clock.uptime })
    model.currentAppEvent = { [weak model] in model?.dispatchingKeyDown }
    model.ownerAuth = ImmediateOwnerAuth()
    model.shellLatch = latch
    var approved = false
    model.onGuard = { _, ok, _ in approved = ok }
    var payload: [String: Any] = ["guard_id": "token-\(UUID().uuidString)", "category": "shell",
                                  "what": "Run shell command: " + command, "command": command,
                                  "buttons": ["deny", "once", "task"], "timeout_s": 60]
    if let rights { payload["shell_rights"] = rights }
    model.apply(kind: "guard", payload: payload)
    card?(model.guardCard)
    // Arm: pointer seen outside, then inside; details read to the end; dwell.
    model.guardPointerMoved(from: false, to: false)
    model.guardPointerMoved(from: false, to: true)
    model.guardWhatGeometry(viewport: 180, content: 60, endMaxY: 61)
    clock.now = clock.now.addingTimeInterval(0.7)
    clock.uptime += 0.7
    // A real click on the card: down, then the up being dispatched while Allow runs.
    guard let down = hardwareMouse(.leftMouseDown, number: 9_001, uptime: clock.uptime),
          let up = hardwareMouse(.leftMouseUp, number: 9_001, uptime: clock.uptime) else { return false }
    model.noteMouseDown(down, onGuardCard: true)
    model.dispatchingMouseUp = up
    model.guardChoice(scope == .task ? "task" : "once")
    model.dispatchingMouseUp = nil
    model.mouseUpDispatched()
    return approved
}
#endif
