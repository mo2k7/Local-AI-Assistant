#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 10 fix round 4 (T1–T3, Ruling 94, minors). Fakes only: nothing is
// posted system-wide, no window is shown, no real process is signalled.

private func downs(_ scene: FakeScene, code: Int64? = nil) -> Int {
    scene.poster.events.filter {
        $0.type == .keyDown && (code == nil || $0.getIntegerValueField(.keyboardEventKeycode) == code!)
    }.count
}

private func expiring(_ action: [String: Any], at expiryMs: Double) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: ["op_id": "op-1", "action": action,
                                                            "expires_at_ms": expiryMs, "perceive_id": 1])
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

private final class ElementBox: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
}

private func typedChars(_ r: [String: Any]) -> Int? { r["typed_chars"] as? Int }

// MARK: T1 (Ruling 94) — the token can't be forged

@Test func tokenBypassFormsAreCaughtByScan() {
    for bypass in ["let make = OverlayApprovalToken.init; make(())",
                   "[()].map(OverlayApprovalToken.init)",
                   "[()].map(OverlayApprovalToken . init)",
                   "unsafeBitCast((), to: OverlayApprovalToken.self)",
                   "let t = unsafeBitCast(x, to: T.self)",
                   "extension AIAgentApp.OverlayApprovalToken { }",
                   "typealias Tok = AIAgentApp.OverlayApprovalToken",
                   "let t = AIAgentApp.OverlayApprovalToken(onlyTheLiveOverlayModelMayCreateThis: ())",
                   "let m = AIAgentApp.OverlayApprovalToken.init"] {
        #expect(!tokenScanViolations(bypass).isEmpty, "\(bypass)")
    }
    #expect(tokenScanViolations("func approve(_ c: String, token: OverlayApprovalToken) -> Bool").isEmpty)
    #expect(tokenScanViolations("let latch = ShellApprovalLatch.shared").isEmpty)
}

@Test @MainActor func forgedZeroNonceTokenIsRejected() {
    // The token carries a per-launch nonce (8 bytes), so it is no longer a
    // zero-size value anyone can bit-cast into existence.
    let size = MemoryLayout<OverlayApprovalToken>.size
    guard size == MemoryLayout<UInt64>.size else {
        Issue.record("OverlayApprovalToken is \(size) bytes; it must carry a UInt64 nonce")
        return
    }
    let latch = ShellApprovalLatch()
    for forgedNonce in [UInt64(0), UInt64(1), UInt64.max] {
        let forged = unsafeBitCast(forgedNonce, to: OverlayApprovalToken.self)
        #expect(!latch.approve("echo hi", scope: .task, token: forged))
    }
    #expect(!latch.consume("echo hi"))
    #expect(approveThroughOverlay(latch, "echo hi", scope: .once))
    #expect(latch.consume("echo hi"))
}

// MARK: T2 — expiry stops typing, the terminator and drags

@Test @MainActor func typeTextExpiringBeforeFirstChunkPostsNoKeys() async throws {
    for role in ["AXTextArea", "AXTextField"] {
        let scene = FakeScene(fieldRole: role)
        scene.ax.settable = []
        let clock = TestClock(Date())
        var ex = scene.executor()
        ex.now = { clock.now() }
        // The act expires while the field is being focused.
        scene.ax.onSet = { attr in if attr == kAXFocusedAttribute { clock.advance(3600) } }
        let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
        let r = await ex.perform(expiring(["type": "type_text", "element_id": scene.id("Name"), "text": "hello\nworld"],
                                          at: expiry), registry: scene.registry)
        #expect(!ok(r), "\(role)")
        #expect(errorText(r).contains("expired"), "\(role): \(errorText(r))")
        #expect(downs(scene) == 0, "\(role)")
    }
}

@Test @MainActor func typingHopChecksExpiry() async throws {
    // Expiry lands between the per-step checks and the MainActor hop (during
    // the step's focus read): the hop itself must refuse to post.
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    let field = ElementBox(scene.field)
    let reads = Calls()
    scene.ax.focusScript = {
        reads.add("r")
        if reads.all.count == 2 { clock.advance(3600) }     // read 1: after focusing; read 2: step 1's check
        return field.element
    }
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    let r = await ex.perform(expiring(["type": "type_text", "element_id": scene.id("Name"), "text": "abc"], at: expiry),
                             registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("expired"), "\(errorText(r))")
    #expect(downs(scene) == 0)
}

@Test @MainActor func singleLineTerminatorNotPostedAfterExpiry() async throws {
    // AX sets the prefix; the act expires during that write; the Return is never posted.
    let scene = FakeScene()
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    scene.ax.onSet = { attr in if attr == kAXValueAttribute { clock.advance(3600) } }
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    let r = await ex.perform(expiring(["type": "type_text", "element_id": scene.id("Name"), "text": "abc\ndef",
                                       "mode": "replace_all"], at: expiry), registry: scene.registry)
    #expect(scene.ax.calls.contains("set:\(kAXValueAttribute)"))
    #expect(!ok(r))
    #expect(errorText(r).contains("expired"))
    #expect(downs(scene) == 0)
    #expect(typedChars(r) == 3)                       // the AX-set prefix was entered
}

@Test @MainActor func typingStopsWhenFocusSetIsRefused() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    scene.ax.refused = [kAXFocusedAttribute]
    // Polish: a refused write is accepted only when the field already has
    // focus (Terminal); here focus is elsewhere, so nothing may be typed.
    scene.ax.focused = scene.button
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "abc"]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(downs(scene) == 0)
}

@Test @MainActor func dragExpiringMidwayReleasesAtLastPoint() async throws {
    let scene = FakeScene()
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    let dragged = LockFlag()
    var count = 0
    scene.poster.onPost = { e in
        guard e.type == .leftMouseDragged else { return }
        count += 1
        if count == 3 { clock.advance(3600); dragged.set() }
    }
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    let r = await ex.perform(expiring(["type": "drag", "x": 100, "y": 200, "to_x": 600, "to_y": 200], at: expiry),
                             registry: scene.registry)
    #expect(dragged.get())
    #expect(!ok(r))
    #expect(errorText(r).contains("expired"), "\(errorText(r))")
    let up = try #require(scene.poster.events.last { $0.type == .leftMouseUp })
    let lastDragged = try #require(scene.poster.events.last { $0.type == .leftMouseDragged })
    #expect(up.location == lastDragged.location)
    #expect(up.location != CGPoint(x: 600, y: 200))
}

@Test @MainActor func textAreaSettleReportsExpiryNotFocusMoved() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    scene.poster.onPost = { e in
        if e.type == .keyDown, e.getIntegerValueField(.keyboardEventKeycode) == 36 { clock.advance(3600) }
    }
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    let r = await ex.perform(expiring(["type": "type_text", "element_id": scene.id("Name"), "text": "ab\ncd"],
                                      at: expiry), registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("expired"), "\(errorText(r))")
    #expect(!errorText(r).contains("focus moved"))
    #expect(typedChars(r) == 3)                       // "ab" + Return
    #expect(downs(scene, code: 0) == 1)
}

@Test @MainActor func haltCheckSeesExpiry() async throws {
    let scene = FakeScene()
    approveThroughOverlay(scene.latch, "echo hi", scope: .once)
    let clock = TestClock(Date())
    var ex = scene.executor()
    ex.now = { clock.now() }
    let seen = Calls()
    ex.runShell = { _, isHalted in
        seen.add("before:\(isHalted())"); clock.advance(3600); seen.add("after:\(isHalted())"); return nil
    }
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 60_000
    _ = await ex.perform(expiring(["type": "run_shell", "command": "echo hi"], at: expiry), registry: scene.registry)
    #expect(seen.all == ["before:false", "after:true"])
}

// MARK: T3 — typed_chars is always accurate (UTF-16 units)

@Test @MainActor func singleLineTerminatorFailureReportsPrefixTyped() async throws {
    // The prefix goes in through AX; the Return can't be typed (the app won't
    // come forward). The reply says what WAS entered.
    let scene = FakeScene()
    var ex = scene.executor()
    ex.frontmostPid = { 1111 }
    ex.activate = { _, _ in false }
    let r = await ex.perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "abc\tdef",
                                  "mode": "replace_all"]), registry: scene.registry)
    #expect(scene.ax.calls.contains("set:\(kAXValueAttribute)"))
    #expect(!ok(r))
    #expect(typedChars(r) == 3)
    #expect(!errorText(r).contains("nothing was typed"), "\(errorText(r))")
    #expect(errorText(r).contains("3 characters"), "\(errorText(r))")
    #expect(downs(scene) == 0)
}

@Test @MainActor func typedCharsCountsTerminatorsInUTF16() async throws {
    // Single-line, events path: "😀é" (3 UTF-16 units) + "\r\n" (2).
    var scene = FakeScene()
    scene.ax.settable = []
    var r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"),
                                                "text": "😀é\r\nzz"]), registry: scene.registry)
    #expect(typedChars(r) == 5)
    #expect(errorText(r) == "stopped at Return/Tab after 5 characters — the rest was not typed")

    // Text area: focus moves after the Return: "😀" (2) + "\r\n" (2) were entered.
    scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    let button = scene.button!
    scene.poster.onPost = { [ax = scene.ax] e in
        if e.type == .keyDown, e.getIntegerValueField(.keyboardEventKeycode) == 36 { ax.focused = button }
    }
    r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "😀\r\nab"]),
                                       registry: scene.registry)
    #expect(!ok(r))
    #expect(typedChars(r) == 4)
    #expect(errorText(r).contains("4 characters"), "\(errorText(r))")
    #expect(downs(scene, code: 0) == 1)
}

// MARK: Minors

@Test func systemLayoutResolvesCombosOnFrenchAZERTY() async throws {
    let fr = SystemKeyboardLayout(sourceID: "com.apple.keylayout.French")
    let ctrlC = try #require(await SyntheticEvents.resolve("ctrl+c", layout: fr), "French layout not available")
    #expect(ctrlC.keyCode == 8)
    #expect(ctrlC.flags.contains(.maskControl))
    let optA = try #require(await SyntheticEvents.resolve("option+a", layout: fr))
    #expect(optA.keyCode == 12)
    #expect(optA.flags.contains(.maskAlternate))
    let cmdA = try #require(await SyntheticEvents.resolve("cmd+a", layout: fr))
    #expect(cmdA.keyCode == 12)
    let cmdOptI = try #require(await SyntheticEvents.resolve("cmd+option+i", layout: fr))
    #expect(cmdOptI.keyCode == 34)
    #expect(cmdOptI.flags.contains(.maskCommand))
    #expect(cmdOptI.flags.contains(.maskAlternate))
    // Apple's French layout has "=" / shift "+" on key 44 (key 24 is "-" / "_"),
    // so "+" is shift + 44 there, read from the layout itself.
    let plus = try #require(await SyntheticEvents.resolve("cmd+plus", layout: fr))
    #expect(plus.keyCode == 44)
    #expect(plus.flags.contains(.maskShift))
}

@Test func groupKillerSendsNothingAfterReap() {
    // A pgid no process can have (pids stay below 100 000): even an
    // unguarded signal would hit nothing.
    let killer = ShellRunner.GroupKiller(pgid: Int32.max - 7, grace: 0.01)
    killer.markReaped()
    killer.terminate(reason: .timeout)
    let reason = killer.reason
    #expect(reason == nil)                       // not mislabelled as a timeout after the reap
}
#endif
