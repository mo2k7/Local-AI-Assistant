#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 10 polish (after round 4). Fakes only.

private func expiringAct(_ action: [String: Any], at expiryMs: Double) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: ["op_id": "op-1", "action": action,
                                                            "expires_at_ms": expiryMs, "perceive_id": 1])
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

@Test func tokenScanSeesThroughCommentsBeforeInit() {
    for bypass in ["let make = OverlayApprovalToken/* hidden */.init",
                   "let make = OverlayApprovalToken // trailing\n    .init",
                   "unsafeBitCast(x, to: OverlayApprovalToken\n/* a */ . /* b */ self)",
                   "let u = \"http://example.com\"; let make = OverlayApprovalToken.init",
                   "extension /* x */ OverlayApprovalToken {}",
                   "typealias T = // c\n OverlayApprovalToken"] {
        #expect(!tokenScanViolations(bypass).isEmpty, "\(bypass)")
    }
    #expect(tokenScanViolations("// mentions OverlayApprovalToken only in prose\nlet x = 1").isEmpty)
}

@Test @MainActor func alreadyFocusedFieldWithNonSettableFocusStillTypes() async throws {
    // Terminal-like: AXFocused can't be written, but the field already has focus.
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    scene.ax.refused = [kAXFocusedAttribute]
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "ls"]),
                                           registry: scene.registry)
    #expect(ok(r), "\(r)")
    #expect(!scene.poster.events.filter { $0.type == .keyDown }.isEmpty)
    // Not focused and the write is refused: still refused, nothing typed.
    let other = FakeScene(fieldRole: "AXTextArea")
    other.ax.settable = []
    other.ax.refused = [kAXFocusedAttribute]
    other.ax.focused = other.button
    let r2 = await other.executor().perform(act(["type": "type_text", "element_id": other.id("Name"), "text": "ls"]),
                                            registry: other.registry)
    #expect(!ok(r2))
    #expect(other.poster.events.filter { $0.type == .keyDown }.isEmpty)
}

/// A cursor whose first position read runs `onRead` (lands an expiry between
/// the scroll's pre-check and its warp).
final class ReadHookCursor: CursorControlling, @unchecked Sendable {
    private(set) var warps: [CGPoint] = []
    var onRead: (() -> Void)?
    func location() -> CGPoint { onRead?(); onRead = nil; return CGPoint(x: 500, y: 500) }
    func warp(to point: CGPoint) { warps.append(point) }
}

@Test @MainActor func scrollWarpSkippedOnceExpired() async throws {
    let scene = FakeScene()
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    let cursor = ReadHookCursor()
    cursor.onRead = { clock.advance(3600) }
    ex.cursor = cursor
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    _ = await ex.perform(expiringAct(["type": "scroll", "x": 640, "y": 380, "direction": "down"], at: expiry),
                         registry: scene.registry)
    #expect(cursor.warps.count <= 1)                        // only the restore, never the scroll warp
    #expect(!cursor.warps.contains(CGPoint(x: 640, y: 380)))
    #expect(scene.poster.events.filter { $0.type == .scrollWheel }.isEmpty)
}

@Test @MainActor func dragExpiringAfterLastStepReportsTheDrop() async throws {
    // The final move is posted, then the act expires: the button is released
    // at the destination (the pointer is there), so the item WAS dropped.
    let scene = FakeScene()
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    var moves = 0
    scene.poster.onPost = { e in
        guard e.type == .leftMouseDragged else { return }
        moves += 1
        if moves == 10 { clock.advance(3600) }
    }
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    let r = await ex.perform(expiringAct(["type": "drag", "x": 100, "y": 200, "to_x": 600, "to_y": 200], at: expiry),
                             registry: scene.registry)
    let up = try #require(scene.poster.events.last { $0.type == .leftMouseUp })
    #expect(up.location == CGPoint(x: 600, y: 200))
    #expect(ok(r), "\(errorText(r))")                        // never "not dropped" when it was
}

@Test func enableDeadlineUsesMonotonicClock() {
    let state = launchedState()
    let clock = UptimeClock(100)
    let attempted = Calls()
    // Deadline 5 s out on the uptime clock; each set takes 10 s.
    let prepared = AXEnablement.prepare(pid: 99_101, attributes: ["AXManualAccessibility", "AXEnhancedUserInterface"],
                                        deadline: 105, state: state, now: { clock.now }) { name in
        attempted.add(name); clock.advance(10); return true
    }
    #expect(!prepared)
    #expect(attempted.all == ["AXManualAccessibility"])
    #expect(!AXEnablement.isPrepared(99_101, state: state))
}

@Test func tokenDescriptionAndMirrorHideTheNonce() {
    // No test factory exists any more; the redaction does not depend on the
    // value, so a bit-cast value stands in for a token.
    let testToken = unsafeBitCast(UInt64(0x1234_5678_9ABC_DEF0), to: OverlayApprovalToken.self)
    let text = String(describing: testToken) + String(reflecting: testToken)
    #expect(!text.contains("nonce"), "\(text)")
    #expect(Mirror(reflecting: testToken).children.isEmpty)
    var dumped = ""
    dump(testToken, to: &dumped)
    #expect(!dumped.contains("nonce"), "\(dumped)")
    let hasDigits = dumped.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
    #expect(!hasDigits, "\(dumped)")
}
#endif
