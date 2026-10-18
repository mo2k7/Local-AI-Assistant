#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Live control overlay (Task 12). Model-only: every test drives
// `LiveOverlayModel.apply(kind:payload:)` with protocol-shaped payloads and
// records the callbacks. Nothing here opens a window or touches the screen.

@MainActor
private final class Recorder {
    var controls: [(action: String, mode: String?)] = []
    var steers: [(kind: String, text: String?, point: CGPoint?)] = []
    var guards: [(guardId: String, approved: Bool, scope: String)] = []

    func attach(_ model: LiveOverlayModel) {
        model.onControl = { [unowned self] action, mode in self.controls.append((action, mode)) }
        model.onSteer = { [unowned self] kind, text, point in self.steers.append((kind, text, point)) }
        model.onGuard = { [unowned self] id, approved, scope in self.guards.append((id, approved, scope)) }
    }
}

@MainActor
private final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@MainActor
private func makeModel() -> (LiveOverlayModel, Recorder, FakeClock) {
    let clock = FakeClock()
    let model = LiveOverlayModel(now: { clock.now })
    let recorder = Recorder()
    recorder.attach(model)
    return (model, recorder, clock)
}

private let guardId = "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12"

/// Arm a visible guard card the way a real owner does: the pointer enters the
/// card and the card has been on screen for the 600 ms dwell (Ruling 32).
@MainActor
private func arm(_ model: LiveOverlayModel, _ clock: FakeClock) {
    model.guardPointerEntered()
    clock.advance(0.7)
}

private func guardPayload(
    category: String = "send_submit",
    buttons: [Any] = ["deny", "show_first", "once", "task"],
    what: String = "Click \"Next\" to submit the sign-in form on accounts.example.com",
    id: String = guardId
) -> [String: Any] {
    [
        "guard_id": id,
        "category": category,
        "what": what,
        "why": "Submitting a form can't be undone from here",
        "buttons": buttons,
        "timeout_s": 60,
        "frame": [840.0, 520.0, 80.0, 40.0],
    ]
}

// MARK: - Brief tests

@MainActor @Test func guardEventShowsOnlyPermittedButtons() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(
        category: "shell", buttons: ["deny", "show_first", "once"],
        what: "rm -rf ~/Downloads/tmp"
    ))

    let card = try #require(model.guardCard)
    #expect(card.buttons == ["deny", "show_first", "once"])
    #expect(!card.buttons.contains("task"))
    #expect(card.buttonTitles == ["Deny", "Show me first", "Allow once"])
    #expect(model.isFrameRed)
    #expect(model.state == "awaiting_guard")

    // "Allow for this task" was not offered, so it cannot be chosen (even armed).
    arm(model, clock)
    model.guardChoice("task")
    #expect(recorder.guards.isEmpty)
    #expect(model.guardCard != nil)

    // Unknown button ids are dropped (they cannot be mapped to tool.confirm).
    model.apply(kind: "guard", payload: guardPayload(buttons: ["deny", "approve_all", 7, "once"]))
    #expect(model.guardCard?.buttons == ["deny", "once"])

    // A guard with no usable buttons still offers Deny, never an Allow.
    model.apply(kind: "guard", payload: guardPayload(buttons: []))
    #expect(model.guardCard?.buttons == ["deny"])
}

@MainActor @Test func guardResolvedClearsCardAndRedFrame() {
    let (model, _, _) = makeModel()
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    model.apply(kind: "guard", payload: guardPayload())
    model.apply(kind: "outline", payload: ["frame": [840.0, 520.0, 80.0, 40.0], "color": "red"])
    #expect(model.isFrameRed)

    // A resolution for some other guard changes nothing.
    model.apply(kind: "guard_resolved", payload: ["guard_id": "ffff", "decision": "deny"])
    #expect(model.guardCard != nil)
    #expect(model.isFrameRed)

    model.apply(kind: "guard_resolved", payload: ["guard_id": guardId, "decision": "timeout"])
    #expect(model.guardCard == nil)
    #expect(model.outline == nil)
    #expect(!model.isFrameRed)
    #expect(model.state == "running")
    #expect(model.countdown == 0)
}

@MainActor @Test func stepEventsAppendAndUpdateStatus() {
    let (model, _, _) = makeModel()
    model.apply(kind: "step", payload: ["index": 1, "text": "Opened Downloads", "status": "done"])
    model.apply(kind: "step", payload: ["index": 2, "text": "Selecting invoice-april.pdf", "status": "acting"])
    #expect(model.steps.map(\.index) == [1, 2])
    #expect(model.currentStep?.index == 2)

    // Same index updates in place, no duplicate row.
    model.apply(kind: "step", payload: ["index": 2, "text": "Selected invoice-april.pdf", "status": "done"])
    #expect(model.steps.count == 2)
    #expect(model.steps[1].status == "done")
    #expect(model.steps[1].text == "Selected invoice-april.pdf")
    #expect(model.currentStep == nil)

    // JSON numbers arrive as doubles too; out-of-order indexes stay sorted.
    model.apply(kind: "step", payload: ["index": 4.0, "text": "Move both PDFs", "status": "planning"])
    model.apply(kind: "step", payload: ["index": 3, "text": "Check folder", "status": "weird_status"])
    #expect(model.steps.map(\.index) == [1, 2, 3, 4])
    #expect(model.steps[2].status == "weird_status")  // unknown values shown verbatim

    // Malformed steps are ignored, not crashed on.
    model.apply(kind: "step", payload: ["text": "no index"])
    model.apply(kind: "step", payload: ["index": true, "text": "bool index"])
    #expect(model.steps.count == 4)
}

@MainActor @Test func stateEventSwitchesModeChip() {
    let (model, recorder, _) = makeModel()
    #expect(model.modeChips.filter(\.isOn).map(\.id) == ["auto"])

    model.apply(kind: "state", payload: ["state": "awaiting_step", "mode": "step"])
    #expect(model.mode == "step")
    #expect(model.state == "awaiting_step")
    #expect(model.modeChips.filter(\.isOn).map(\.id) == ["step"])
    #expect(model.controlButtons.map(\.action) == ["step_go", "step_skip", "undo", "take_over", "stop"])

    // Tapping a chip sends set_mode and switches immediately.
    model.selectMode("auto")
    #expect(recorder.controls.count == 1)
    #expect(recorder.controls.first?.action == "set_mode")
    #expect(recorder.controls.first?.mode == "auto")
    #expect(model.modeChips.filter(\.isOn).map(\.id) == ["auto"])

    // Selecting the mode already on sends nothing.
    model.selectMode("auto")
    #expect(recorder.controls.count == 1)
}

@MainActor @Test func countdownReachesZeroSendsNothing() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    #expect(model.countdown == 60)

    clock.advance(15.2)
    model.tick()
    #expect(model.countdown == 45)
    #expect(model.countdownText == "auto-deny in 0:45")

    clock.advance(50)
    model.tick()
    model.tick()
    #expect(model.countdown == 0)
    let card = try #require(model.guardCard)  // backend owns default-deny; card waits for it
    #expect(card.expired)
    #expect(recorder.guards.isEmpty)
    #expect(recorder.controls.isEmpty)
    #expect(recorder.steers.isEmpty)

    // After expiry the buttons are dead: a late, armed "Allow once" sends nothing.
    model.guardPointerEntered()
    model.guardChoice("once")
    #expect(recorder.guards.isEmpty)
}

// MARK: - Guard safety

@MainActor @Test func guardButtonsMapToConfirmPerC9() throws {
    for (button, approved, scope) in [("deny", false, "once"), ("once", true, "once"), ("task", true, "task")] {
        let (model, recorder, clock) = makeModel()
        model.apply(kind: "guard", payload: guardPayload())
        arm(model, clock)
        model.guardChoice(button)
        #expect(recorder.guards.count == 1)
        let sent = try #require(recorder.guards.first)
        #expect(sent.guardId == guardId)
        if approved { #expect(sent.approved) } else { #expect(!sent.approved) }
        #expect(sent.scope == scope)
        // Single-shot: the card is answered; a second click sends nothing.
        let answered = model.guardCard?.answered ?? false
        #expect(answered)
        model.guardChoice("once")
        model.guardChoice(button)
        #expect(recorder.guards.count == 1)
    }
}

@MainActor @Test func showFirstIsLocalAndSendsNothing() throws {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.guardChoice("show_first")
    #expect(recorder.guards.isEmpty)
    #expect(recorder.controls.isEmpty)
    let card = try #require(model.guardCard)
    #expect(card.showingTarget)
    #expect(!card.answered)
    // The card is still live: the owner can still decide.
    model.guardChoice("deny")
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func returnAndEscapeNeverAllow() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    model.guardKey("return")
    model.guardKey("enter")
    model.guardKey("space")
    #expect(recorder.guards.isEmpty)
    model.guardKey("escape")
    #expect(recorder.guards.count == 1)
    let escapeApproved = recorder.guards.first?.approved ?? true
    #expect(!escapeApproved)
}

@MainActor @Test func guardTextKeepsNewlinesAndNeutralisesBidiControls() throws {
    let (model, _, _) = makeModel()
    let command = "echo one\necho two\r\nrm -i \u{202E}txt.exe\u{2066}x\u{2069}"
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"], what: command))
    let card = try #require(model.guardCard)
    #expect(card.what == "echo one\necho two\nrm -i \u{FFFD}txt.exe\u{FFFD}x\u{FFFD}")
    #expect(card.title == "Run a shell command?")
}

@MainActor @Test func guardWithoutIdIsIgnored() {
    let (model, _, _) = makeModel()
    var payload = guardPayload()
    payload["guard_id"] = ""
    model.apply(kind: "guard", payload: payload)
    #expect(model.guardCard == nil)
    #expect(!model.isFrameRed)
}

@MainActor @Test func stopClearsGuardLocallyWithoutApproving() {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.control("stop")
    #expect(recorder.controls.map(\.action) == ["stop"])
    #expect(recorder.guards.isEmpty)
    #expect(model.guardCard == nil)
    #expect(model.state == "stopped")
}

// MARK: - Control bar, arrow, panel

@MainActor @Test func controlClickReactsLocallyBeforeBackend() {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    #expect(model.controlButtons.map(\.action) == ["pause", "undo", "take_over", "stop"])

    model.control("pause")
    #expect(model.state == "paused")
    #expect(model.controlButtons.map(\.action) == ["resume", "undo", "take_over", "stop"])
    model.control("take_over")
    #expect(model.state == "taken_over")
    #expect(model.controlButtons.map(\.action) == ["hand_back", "stop"])
    #expect(recorder.controls.map(\.action) == ["pause", "take_over"])

    // The backend's state event is the source of truth.
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    #expect(model.state == "running")
}

@MainActor @Test func guardStateHidesPauseInBar() {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    #expect(model.controlButtons.map(\.action) == ["undo", "take_over", "stop"])
    #expect(model.barTitle.hasPrefix("Paused — needs your OK"))
}

@MainActor @Test func arrowOutlineHeardDoneError() {
    let (model, _, _) = makeModel()
    model.apply(kind: "arrow_to", payload: ["x": 1084.0, "y": 172, "label": "Share"])
    #expect(model.arrow == LiveArrow(point: CGPoint(x: 1084, y: 172), label: "Share"))
    model.apply(kind: "arrow_to", payload: ["x": "nope", "y": 1])
    #expect(model.arrow?.label == "Share")  // malformed ignored

    model.apply(kind: "outline", payload: ["frame": [1060.0, 160.0, 48.0, 24.0], "color": "purple"])
    #expect(model.outline?.frame == CGRect(x: 1060, y: 160, width: 48, height: 24))
    #expect(model.outline?.colorName == "purple")
    model.apply(kind: "outline", payload: ["frame": [1.0, 2.0, -3.0, 4.0], "color": "purple"])
    #expect(model.outline?.frame == CGRect(x: 1060, y: 160, width: 48, height: 24))

    model.apply(kind: "heard", payload: ["text": "make it bold instead", "effect": "Adjusted plan"])
    #expect(model.heard == LiveHeard(text: "make it bold instead", effect: "Adjusted plan"))

    model.apply(kind: "error", payload: ["text": "Could not read the screen after 2 attempts"])
    #expect(model.errorText == "Could not read the screen after 2 attempts")

    model.apply(kind: "done", payload: ["summary": "Added \"Dentist 3pm\" to the TextEdit note"])
    #expect(model.summary == "Added \"Dentist 3pm\" to the TextEdit note")
    #expect(model.arrow == nil)
    #expect(model.outline == nil)
    #expect(model.isFinished)

    model.apply(kind: "no_such_kind", payload: ["x": 1])  // ignored
    #expect(model.isFinished)
}

@MainActor @Test func steerTypedAndPointed() {
    let (model, recorder, _) = makeModel()
    model.steerTyped("   ")
    #expect(recorder.steers.isEmpty)
    model.steerTyped("  also cc Sam \n")
    #expect(recorder.steers.count == 1)
    #expect(recorder.steers.first?.kind == "type")
    #expect(recorder.steers.first?.text == "also cc Sam")

    model.beginPointing()
    #expect(model.pointing)
    model.pick(point: CGPoint(x: 912, y: 304))
    #expect(!model.pointing)
    #expect(recorder.steers.count == 2)
    #expect(recorder.steers.last?.kind == "point")
    #expect(recorder.steers.last?.point == CGPoint(x: 912, y: 304))

    // A pick outside pointing mode sends nothing.
    model.pick(point: CGPoint(x: 1, y: 1))
    #expect(recorder.steers.count == 2)
}

// MARK: - Geometry

@Test func cocoaPointFlipsToProtocolTopLeft() {
    let p = LiveOverlayGeometry.protocolPoint(fromCocoa: CGPoint(x: 100, y: 900), primaryHeight: 1000)
    #expect(p == CGPoint(x: 100, y: 100))
}

@Test func arrowTipLandsOnTarget() {
    let target = CGPoint(x: 500, y: 300)
    let center = LiveOverlayGeometry.arrowCenter(forTip: target)
    let size = LiveOverlayGeometry.arrowSize
    let tip = LiveOverlayGeometry.arrowTip
    let tipOnScreen = CGPoint(x: center.x - size.width / 2 + tip.x, y: center.y - size.height / 2 + tip.y)
    let tipErrorX = abs(tipOnScreen.x - target.x)
    let tipErrorY = abs(tipOnScreen.y - target.y)
    let tolerance: CGFloat = 0.001
    #expect(tipErrorX < tolerance)
    #expect(tipErrorY < tolerance)
}

@Test func guardCardSitsNextToTargetOnScreen() {
    let screen = CGSize(width: 1440, height: 900)
    let card = CGSize(width: 420, height: 220)
    // Room below: card goes under the target.
    let below = LiveOverlayGeometry.guardCardOrigin(
        target: CGRect(x: 840, y: 300, width: 80, height: 40), card: card, screen: screen)
    #expect(below.y == 352)
    // No room below: above it.
    let above = LiveOverlayGeometry.guardCardOrigin(
        target: CGRect(x: 840, y: 800, width: 80, height: 40), card: card, screen: screen)
    let expectedAboveY: CGFloat = 800 - 12 - 220
    #expect(above.y == expectedAboveY)
    // Never off the right edge.
    let right = LiveOverlayGeometry.guardCardOrigin(
        target: CGRect(x: 1400, y: 300, width: 30, height: 20), card: card, screen: screen)
    let cardRightEdge = right.x + card.width
    let allowedRightEdge = screen.width - 16
    #expect(cardRightEdge <= allowedRightEdge)
}

@Test func hitRegionsAreInflatedAndExclusive() {
    let regions = OverlayHitRegions(rects: [CGRect(x: 100, y: 10, width: 200, height: 30)])
    #expect(regions.contains(CGPoint(x: 150, y: 20)))
    #expect(regions.contains(CGPoint(x: 98, y: 20)))  // inflated a few points
    #expect(!regions.contains(CGPoint(x: 600, y: 600)))
    #expect(!OverlayHitRegions(rects: []).contains(.zero))
}
// MARK: - Ruling 32: only provably real input can approve a guard

/// Ruling 46: test panels are never visible or clickable. Never ordered front,
/// fully transparent, mouse-transparent; callers close it in a `defer`.
@MainActor
private func makeInvisibleTestPanel() -> LiveOverlayPanel {
    let panel = LiveOverlayPanel(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
    panel.alphaValue = 0
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    return panel
}

/// Builds (never posts) a mouse event, optionally stamped with the agent's tag.
private func mouseEvent(
    _ type: CGEventType = .leftMouseDown,
    source: CGEventSourceStateID?,
    tagged: Bool = false
) -> NSEvent? {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    guard let cg = CGEvent(mouseEventSource: src, mouseType: type,
                           mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left)
    else { return nil }
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    return NSEvent(cgEvent: cg)
}

private func keyEvent(_ keyCode: CGKeyCode, source: CGEventSourceStateID?, tagged: Bool = false) -> NSEvent? {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    guard let cg = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) else { return nil }
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    return NSEvent(cgEvent: cg)
}

@MainActor @Test func syntheticClickOnAllowIsIgnored() throws {
    // The overlay panel only delivers mouse/key events that are provably real
    // hardware input; everything else is dropped before any button sees it.
    let tagged = try #require(mouseEvent(source: .hidSystemState, tagged: true))
    let combined = try #require(mouseEvent(source: .combinedSessionState))
    let privateSource = try #require(mouseEvent(source: .privateState))
    let noSource = try #require(mouseEvent(source: nil))
    let taggedUp = try #require(mouseEvent(.leftMouseUp, source: .hidSystemState, tagged: true))
    let real = try #require(mouseEvent(source: .hidSystemState))

    #expect(!LiveOverlayInputFilter.isProvablyRealInput(tagged))
    #expect(!LiveOverlayInputFilter.isProvablyRealInput(combined))
    #expect(!LiveOverlayInputFilter.isProvablyRealInput(privateSource))
    #expect(!LiveOverlayInputFilter.isProvablyRealInput(noSource))
    #expect(LiveOverlayInputFilter.isProvablyRealInput(real))

    // The panel (never shown) applies the filter in sendEvent, with no permissive default.
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    #expect(!panel.shouldDeliver(tagged))
    #expect(!panel.shouldDeliver(taggedUp))
    #expect(!panel.shouldDeliver(combined))
    #expect(!panel.shouldDeliver(noSource))
    #expect(panel.shouldDeliver(real))
    // While the executor is injecting, nothing is delivered, real or not.
    panel.inputSuspended = true
    #expect(!panel.shouldDeliver(real))

    // A synthetic pointer move never arms the guard card.
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let controller = LiveOverlayController(model: model)
    let syntheticMove = try #require(mouseEvent(.mouseMoved, source: .hidSystemState, tagged: true))
    controller.pointerMoved(syntheticMove, overGuardCard: true)
    clock.advance(1)
    model.guardChoice("once")
    #expect(recorder.guards.isEmpty)
    // A real move onto the card does.
    let realMove = try #require(mouseEvent(.mouseMoved, source: .hidSystemState))
    controller.pointerMoved(realMove, overGuardCard: true)
    model.guardChoice("once")
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func allowNotArmedBeforeDwell() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())

    // Pointer on the card, but the card has only been up 300 ms.
    model.guardPointerEntered()
    clock.advance(0.3)
    #expect(!model.isAllowArmed)
    model.guardChoice("once")
    model.guardChoice("task")
    #expect(recorder.guards.isEmpty)

    // Dwell passed but the pointer never entered: still not armed.
    let (model2, recorder2, clock2) = makeModel()
    model2.apply(kind: "guard", payload: guardPayload())
    clock2.advance(5)
    model2.tick()
    #expect(!model2.isAllowArmed)
    model2.guardChoice("once")
    #expect(recorder2.guards.isEmpty)

    // Deny never needs arming.
    model2.guardChoice("deny")
    #expect(recorder2.guards.count == 1)
    let denied = recorder2.guards.first?.approved ?? true
    #expect(!denied)

    // A new guard re-arms from scratch.
    clock.advance(1)
    #expect(model.isAllowArmed)
    model.apply(kind: "guard", payload: guardPayload(id: "second"))
    #expect(!model.isAllowArmed)
}

@MainActor @Test func keyboardCannotApproveGuard() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    #expect(model.isAllowArmed)
    for key in ["return", "enter", "space", "tab", "a", "y", "1"] { model.guardKey(key) }
    #expect(recorder.guards.isEmpty)

    // Synthetic key events never reach the panel's views.
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    let taggedReturn = try #require(keyEvent(36, source: .hidSystemState, tagged: true))
    let combinedReturn = try #require(keyEvent(36, source: .combinedSessionState))
    #expect(!panel.shouldDeliver(taggedReturn))
    #expect(!panel.shouldDeliver(combinedReturn))

    // Esc is Deny, the only thing a key can do.
    model.guardKey("escape")
    #expect(recorder.guards.count == 1)
    let escApproved = recorder.guards.first?.approved ?? true
    #expect(!escApproved)
}

@MainActor @Test func realClickAfterDwellApproves() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.guardPointerEntered()
    clock.advance(0.6)
    model.tick()
    #expect(model.isAllowArmed)
    model.guardChoice("once")
    #expect(recorder.guards.count == 1)
    let sent = try #require(recorder.guards.first)
    #expect(sent.guardId == guardId)
    #expect(sent.approved)
    #expect(sent.scope == "once")
}
#endif
