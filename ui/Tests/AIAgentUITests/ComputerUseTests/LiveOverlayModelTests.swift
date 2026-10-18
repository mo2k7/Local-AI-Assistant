#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Live control overlay (Task 12). Model-only: every test drives
// `LiveOverlayModel.apply(kind:payload:)` with protocol-shaped payloads and
// records the callbacks. Events are built from CGEvents and never posted.
// Ruling 46: no test shows, activates or keys any window; the few panels
// built here are invisible, never ordered front and closed in a `defer`.

@MainActor
private final class Recorder {
    var controls: [(action: String, mode: String?)] = []
    var steers: [(kind: String, text: String?, point: CGPoint?)] = []
    var guards: [(guardId: String, approved: Bool, scope: String)] = []
    var nextEventNumber: Int64 = 1_000
    let clock: FakeClock

    init(clock: FakeClock) { self.clock = clock }

    func attach(_ model: LiveOverlayModel) {
        model.onControl = { [weak self] action, mode in self?.controls.append((action, mode)) }
        model.onSteer = { [weak self] kind, text, point in self?.steers.append((kind, text, point)) }
        model.onGuard = { [weak self] id, approved, scope in self?.guards.append((id, approved, scope)) }
    }
}

@MainActor
private final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    /// Stands in for `ProcessInfo.systemUptime` (event timestamps are uptime-based).
    var uptime: TimeInterval = 1_000
    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        uptime += seconds
    }
}

@MainActor
private func makeModel() -> (LiveOverlayModel, Recorder, FakeClock) {
    let clock = FakeClock()
    let model = LiveOverlayModel(now: { clock.now }, uptime: { clock.uptime })
    let recorder = Recorder(clock: clock)
    recorder.attach(model)
    return (model, recorder, clock)
}

private let guardId = "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12"

/// Builds (never posts) a mouse event as an NSEvent.
private func mouseEvent(
    _ type: CGEventType = .leftMouseDown,
    source: CGEventSourceStateID? = .hidSystemState,
    tagged: Bool = false,
    number: Int64? = nil,
    pid: Int64? = 0,
    at uptime: TimeInterval? = 1_000
) -> NSEvent? {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    guard let cg = CGEvent(mouseEventSource: src, mouseType: type,
                           mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left)
    else { return nil }
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    if let number { cg.setIntegerValueField(.mouseEventNumber, value: number) }
    // Hardware events carry no source pid; constructed ones carry ours unless reset.
    if let pid { cg.setIntegerValueField(.eventSourceUnixProcessID, value: pid) }
    if let uptime { cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000) }
    return NSEvent(cgEvent: cg)
}

private func keyEvent(
    _ keyCode: CGKeyCode, source: CGEventSourceStateID?, tagged: Bool = false, at uptime: TimeInterval = 1_000
) -> NSEvent? {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    guard let cg = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) else { return nil }
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

/// A real hardware mouse-down delivered to the overlay; returns its event number.
@MainActor @discardableResult
private func realDown(_ model: LiveOverlayModel, _ recorder: Recorder, onCard: Bool = true) -> Int64 {
    recorder.nextEventNumber += 1
    let n = recorder.nextEventNumber
    model.noteMouseDown(mouseEvent(.leftMouseDown, number: n, at: recorder.clock.uptime)!, onGuardCard: onCard)
    return n
}

/// What `LiveOverlayPanel.sendEvent` does for a mouse-up (Ruling 53): the event
/// is "being dispatched" only while `action` (the button action) runs.
@MainActor
private func dispatch(_ model: LiveOverlayModel, _ event: NSEvent?, _ action: () -> Void = {}) {
    model.dispatchingMouseUp = event
    action()
    model.dispatchingMouseUp = nil
    if event?.type == .leftMouseUp { model.mouseUpDispatched() }
}

@MainActor
private func realUp(_ model: LiveOverlayModel, _ recorder: Recorder, _ n: Int64, _ action: () -> Void = {}) {
    dispatch(model, mouseEvent(.leftMouseUp, number: n, at: recorder.clock.uptime), action)
}

/// A real owner click; `action` runs while its mouse-up is being dispatched.
@MainActor
private func realClick(_ model: LiveOverlayModel, _ recorder: Recorder, onCard: Bool = true,
                       _ action: () -> Void = {}) {
    let n = realDown(model, recorder, onCard: onCard)
    realUp(model, recorder, n, action)
}

/// Arm the card the way a real owner does: the pointer is seen outside it,
/// then enters it; the details have been seen to the end; 600 ms dwell.
@MainActor
private func arm(_ model: LiveOverlayModel, _ clock: FakeClock) {
    model.guardPointerMoved(insideCard: false)
    model.guardPointerMoved(insideCard: true)
    model.guardWhatReachedEnd()
    clock.advance(0.7)
}

@MainActor
private func armAndClick(_ model: LiveOverlayModel, _ recorder: Recorder, _ clock: FakeClock, _ button: String) {
    arm(model, clock)
    realClick(model, recorder) { model.guardChoice(button) }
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

    // "Allow for this task" was not offered, so it cannot be chosen (even armed, real click).
    armAndClick(model, recorder, clock, "task")
    #expect(recorder.guards.isEmpty)
    #expect(model.guardCard != nil)

    // Unknown button ids are dropped (they cannot be mapped to tool.confirm).
    model.apply(kind: "guard", payload: guardPayload(buttons: ["deny", "approve_all", 7, "once"], id: "g2"))
    #expect(model.guardCard?.buttons == ["deny", "once"])

    // A guard with no usable buttons still offers Deny, never an Allow.
    model.apply(kind: "guard", payload: guardPayload(buttons: [], id: "g3"))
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

    // JSON numbers arrive as doubles or bridged NSNumbers too; out-of-order indexes stay sorted.
    model.apply(kind: "step", payload: ["index": 4.0, "text": "Move both PDFs", "status": "planning"])
    model.apply(kind: "step", payload: ["index": NSNumber(value: 3), "text": "Check folder", "status": "weird_status"])
    #expect(model.steps.map(\.index) == [1, 2, 3, 4])
    #expect(model.steps[2].status == "weird_status")  // unknown values shown verbatim

    // Malformed steps are ignored, not crashed on.
    model.apply(kind: "step", payload: ["text": "no index"])
    model.apply(kind: "step", payload: ["index": true, "text": "bool index"])
    model.apply(kind: "step", payload: ["index": NSNumber(value: true), "text": "bool index"])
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

    // Switching back to Auto releases autonomy: an Accessibility press (no real click) does nothing.
    model.selectMode("auto")
    #expect(recorder.controls.isEmpty)
    #expect(model.mode == "step")

    // A real click on the chip sends set_mode and switches immediately.
    realClick(model, recorder, onCard: false) { model.selectMode("auto") }
    #expect(recorder.controls.count == 1)
    #expect(recorder.controls.first?.action == "set_mode")
    #expect(recorder.controls.first?.mode == "auto")
    #expect(model.modeChips.filter(\.isOn).map(\.id) == ["auto"])

    // Selecting the mode already on sends nothing.
    realClick(model, recorder, onCard: false) { model.selectMode("auto") }
    #expect(recorder.controls.count == 1)

    // Step-by-step is the safe direction: no real click needed.
    model.selectMode("step")
    #expect(recorder.controls.count == 2)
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

    // After expiry the buttons are dead: a late, armed, real "Allow once" sends nothing.
    armAndClick(model, recorder, clock, "once")
    #expect(recorder.guards.isEmpty)
}

// MARK: - Guard safety

@MainActor @Test func guardButtonsMapToConfirmPerC9() throws {
    for (button, approved, scope) in [("deny", false, "once"), ("once", true, "once"), ("task", true, "task")] {
        let (model, recorder, clock) = makeModel()
        model.apply(kind: "guard", payload: guardPayload())
        armAndClick(model, recorder, clock, button)
        #expect(recorder.guards.count == 1)
        let sent = try #require(recorder.guards.first)
        #expect(sent.guardId == guardId)
        if approved { #expect(sent.approved) } else { #expect(!sent.approved) }
        #expect(sent.scope == scope)
        // Single-shot: the card is answered; further real clicks send nothing.
        let answered = model.guardCard?.answered ?? false
        #expect(answered)
        realClick(model, recorder) { model.guardChoice("once") }
        realClick(model, recorder) { model.guardChoice(button) }
        #expect(recorder.guards.count == 1)
    }
    // Deny needs no arming and no real click.
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.guardChoice("deny")
    #expect(recorder.guards.count == 1)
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

@Test func keyboardContractNeverAllows() {
    // The view applies exactly these bindings: Esc on Deny, nothing else, no
    // default (Return) action, and no keyboard-focusable guard button.
    for id in GuardCard.canonicalOrder where id != "deny" {
        #expect(GuardCard.keyBinding(for: id) == nil)
    }
    #expect(GuardCard.keyBinding(for: "deny") == .cancelAction)
    #expect(!GuardCard.buttonsFocusable)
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

    // Handing back needs a real click; then it reacts locally at once.
    realClick(model, recorder, onCard: false) { model.control("hand_back") }
    #expect(model.state == "running")
    #expect(recorder.controls.map(\.action) == ["pause", "take_over", "hand_back"])

    // The backend's state event is the source of truth.
    model.apply(kind: "state", payload: ["state": "paused", "mode": "auto"])
    #expect(model.state == "paused")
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

    // Synthetic pointer moves never arm the guard card.
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.guardWhatReachedEnd()
    let controller = LiveOverlayController(model: model)
    let cardFrame = CGRect(x: 600, y: 600, width: 420, height: 240)
    controller.guardCardFrameChanged(cardFrame)
    let syntheticMove = try #require(mouseEvent(.mouseMoved, source: .hidSystemState, tagged: true))
    controller.pointerMoved(syntheticMove, at: CGPoint(x: 10, y: 10))
    controller.pointerMoved(syntheticMove, at: CGPoint(x: 700, y: 700))
    clock.advance(1)
    let armed1 = model.isAllowArmed
    #expect(!armed1)
    // A synthetic (tagged) mouse-down is never recorded, so its mouse-up can't approve.
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, tagged: true, number: 77, at: clock.uptime)),
                        onGuardCard: true)
    dispatch(model, mouseEvent(.leftMouseUp, tagged: true, number: 77, at: clock.uptime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)

    // Real moves from outside onto the card arm it; then a real click approves.
    let realMove = try #require(mouseEvent(.mouseMoved, source: .hidSystemState))
    controller.pointerMoved(realMove, at: CGPoint(x: 10, y: 10))
    controller.pointerMoved(realMove, at: CGPoint(x: 700, y: 700))
    let armed2 = model.isAllowArmed
    #expect(armed2)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func allowNotArmedBeforeDwell() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())

    // Pointer entered from outside, details seen, but the card has only been up 300 ms.
    model.guardPointerMoved(insideCard: false)
    model.guardPointerMoved(insideCard: true)
    model.guardWhatReachedEnd()
    clock.advance(0.3)
    let armed3 = model.isAllowArmed
    #expect(!armed3)
    realClick(model, recorder) { model.guardChoice("once") }
    realClick(model, recorder) { model.guardChoice("task") }
    #expect(recorder.guards.isEmpty)

    // Dwell passed but the pointer never entered: still not armed.
    let (model2, recorder2, clock2) = makeModel()
    model2.apply(kind: "guard", payload: guardPayload())
    model2.guardWhatReachedEnd()
    clock2.advance(5)
    model2.tick()
    let armed4 = model2.isAllowArmed
    #expect(!armed4)
    realClick(model2, recorder2) { model2.guardChoice("once") }
    #expect(recorder2.guards.isEmpty)

    // Deny never needs arming.
    model2.guardChoice("deny")
    #expect(recorder2.guards.count == 1)
    let denied = recorder2.guards.first?.approved ?? true
    #expect(!denied)

    // A new guard re-arms from scratch: even well past the dwell, it is not
    // armed until the pointer enters it again.
    clock.advance(1)
    let armed5 = model.isAllowArmed
    #expect(armed5)
    model.apply(kind: "guard", payload: guardPayload(id: "second"))
    let armed6 = model.isAllowArmed
    #expect(!armed6)
    clock.advance(2)
    model.tick()
    let armed7 = model.isAllowArmed
    #expect(!armed7)
}

@MainActor @Test func keyboardCannotApproveGuard() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    let armed8 = model.isAllowArmed
    #expect(armed8)

    // A real Return / Space keypress as the triggering event can't approve.
    for code: CGKeyCode in [36, 49, 76] {
        dispatch(model, keyEvent(code, source: .hidSystemState, at: clock.uptime)) {
            model.guardChoice("once")
            model.guardChoice("task")
        }
    }
    #expect(recorder.guards.isEmpty)

    // Synthetic key events never reach the panel's views.
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    let taggedReturn = try #require(keyEvent(36, source: .hidSystemState, tagged: true))
    let combinedReturn = try #require(keyEvent(36, source: .combinedSessionState))
    #expect(!panel.shouldDeliver(taggedReturn))
    #expect(!panel.shouldDeliver(combinedReturn))

    // Esc is bound to Deny, the only thing a key can do.
    #expect(GuardCard.keyBinding(for: "deny") == .cancelAction)
    #expect(GuardCard.keyBinding(for: "once") == nil)
    #expect(GuardCard.keyBinding(for: "task") == nil)
}

@MainActor @Test func realClickAfterDwellApproves() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.guardPointerMoved(insideCard: false)
    model.guardPointerMoved(insideCard: true)
    model.guardWhatReachedEnd()
    clock.advance(0.6)
    model.tick()
    let armed9 = model.isAllowArmed
    #expect(armed9)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
    let sent = try #require(recorder.guards.first)
    #expect(sent.guardId == guardId)
    #expect(sent.approved)
    #expect(sent.scope == "once")
}

// MARK: - Fix round 1 (Task 12 review)

@MainActor @Test func axPressAfterHoverIsIgnored() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    let armed10 = model.isAllowArmed
    #expect(armed10)

    // An Accessibility press: no mouse-up is being dispatched.
    model.guardChoice("once")
    #expect(recorder.guards.isEmpty)
    #expect(model.rejectionNote == LiveOverlayModel.clickRejectedNote)

    // A real mouse-up the overlay never saw go down (stale / foreign event).
    dispatch(model, mouseEvent(.leftMouseUp, number: 5, at: clock.uptime)) { model.guardChoice("once") }
    // A real click whose mouse-down was off the card.
    realClick(model, recorder, onCard: false) { model.guardChoice("once") }
    // A posted event from another process (pid set), tagged, or non-HID.
    // (Each pairs a valid real down with the bad up, so only the up's check can refuse it.)
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, number: 9, at: clock.uptime)), onGuardCard: true)
    dispatch(model, mouseEvent(.leftMouseUp, number: 9, pid: 4242, at: clock.uptime)) { model.guardChoice("once") }
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, number: 10, at: clock.uptime)), onGuardCard: true)
    dispatch(model, mouseEvent(.leftMouseUp, source: .combinedSessionState, number: 10, at: clock.uptime)) {
        model.guardChoice("once")
    }
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, number: 11, at: clock.uptime)), onGuardCard: true)
    dispatch(model, mouseEvent(.leftMouseUp, tagged: true, number: 11, at: clock.uptime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)

    // A real click spent on "Show me first" can't be replayed by a later AX press on Allow.
    realClick(model, recorder) { model.guardChoice("show_first") }
    model.guardChoice("once")
    // ...nor by a second action in the same dispatch.
    realClick(model, recorder) {
        model.guardChoice("show_first")
        model.guardChoice("once")
    }
    #expect(recorder.guards.isEmpty)

    // A mouse-down made before the card armed doesn't count either.
    let (m2, r2, c2) = makeModel()
    m2.apply(kind: "guard", payload: guardPayload())
    let early = realDown(m2, r2)  // down while not armed
    arm(m2, c2)
    realUp(m2, r2, early) { m2.guardChoice("once") }
    #expect(r2.guards.isEmpty)

    // Autonomy-releasing controls need a real click too; the state doesn't flip.
    let (m3, r3, _) = makeModel()
    m3.apply(kind: "state", payload: ["state": "paused", "mode": "auto"])
    m3.control("resume")
    #expect(m3.state == "paused")
    m3.apply(kind: "state", payload: ["state": "awaiting_step", "mode": "step"])
    m3.control("step_go")
    #expect(m3.state == "awaiting_step")
    m3.apply(kind: "state", payload: ["state": "taken_over", "mode": "step"])
    m3.control("hand_back")
    #expect(m3.state == "taken_over")
    #expect(r3.controls.isEmpty)
    // Safe controls (stop, pause, take over) never need one.
    m3.control("stop")
    #expect(r3.controls.map(\.action) == ["stop"])
}

@MainActor @Test func cursorParkedOnCardDoesNotArm() throws {
    // Model: moves only ever inside the card (cursor parked where it appeared) never arm.
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.guardWhatReachedEnd()
    for _ in 0..<5 { model.guardPointerMoved(insideCard: true) }
    clock.advance(2)
    let armed11 = model.isAllowArmed
    #expect(!armed11)
    model.guardPointerMoved(insideCard: false)
    model.guardPointerMoved(insideCard: true)
    let armed12 = model.isAllowArmed
    #expect(armed12)

    // If the card moves under the pointer, arming starts over.
    model.guardCardMoved()
    let armed13 = model.isAllowArmed
    #expect(!armed13)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)

    // Controller: moves while the card's frame is unknown never count as "outside".
    let (m2, _, c2) = makeModel()
    m2.apply(kind: "guard", payload: guardPayload(id: "parked"))
    m2.guardWhatReachedEnd()
    let controller = LiveOverlayController(model: m2)
    let realMove = try #require(mouseEvent(.mouseMoved))
    controller.pointerMoved(realMove, at: CGPoint(x: 700, y: 700))  // frame not known yet
    let frame = CGRect(x: 600, y: 600, width: 420, height: 240)
    controller.guardCardFrameChanged(frame)
    controller.pointerMoved(realMove, at: CGPoint(x: 705, y: 702))  // inside, no outside seen since
    c2.advance(2)
    let armed14 = m2.isAllowArmed
    #expect(!armed14)
    // A frame change for the same card resets arming.
    controller.pointerMoved(realMove, at: CGPoint(x: 10, y: 10))
    controller.pointerMoved(realMove, at: CGPoint(x: 700, y: 700))
    let armed15 = m2.isAllowArmed
    #expect(armed15)
    controller.guardCardFrameChanged(frame.offsetBy(dx: 0, dy: 40))
    let armed16 = m2.isAllowArmed
    #expect(!armed16)
}

@MainActor @Test func hiddenTailKeepsAllowDisabledUntilScrolled() throws {
    let (model, recorder, clock) = makeModel()
    let what = "echo ok" + String(repeating: "\n", count: 21) + "rm -rf ~"
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"], what: what))
    let card = try #require(model.guardCard)
    #expect(card.what == "echo ok\n⏎ ×20 blank lines\nrm -rf ~")
    #expect(card.whatLineCount == 3)

    // Pointer in, dwell passed, but the end of the details was never seen.
    model.guardPointerMoved(insideCard: false)
    model.guardPointerMoved(insideCard: true)
    clock.advance(1)
    let armed17 = model.isAllowArmed
    #expect(!armed17)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
    #expect(LiveOverlayModel.notArmedNote(card) == "Scroll to the end of the details to enable Allow.")

    // Once the end is visible, a fresh real click approves.
    model.guardWhatReachedEnd()
    let armed18 = model.isAllowArmed
    #expect(armed18)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)

    // A long command keeps its line count; a backend-truncated one is flagged.
    let long = (1...50).map { "line \($0)" }.joined(separator: "\n")
    model.apply(kind: "guard", payload: guardPayload(what: long, id: "long"))
    #expect(model.guardCard?.whatLineCount == 50)
    let longTruncated = model.guardCard?.whatTruncated ?? true
    #expect(!longTruncated)
    model.apply(kind: "guard", payload: guardPayload(what: "rm a b c … [truncated]", id: "cut"))
    let cut = model.guardCard?.whatTruncated ?? false
    #expect(cut)
}

@Test func blankLineRunsAreCollapsedVisibly() {
    // Lines of only Unicode spaces (NBSP, ideographic space, en quad) are blank too.
    let sneaky = "echo ok\n\u{00A0}\u{00A0}\n\u{3000}\n\u{2000}\t\nrm -rf ~"
    #expect(GuardText.display(sneaky).text == "echo ok\n⏎ ×3 blank lines\nrm -rf ~")
    // One blank line stays a blank line.
    #expect(GuardText.display("a\n\nb").text == "a\n\nb")
    // A long run of spaces inside a line can't push the rest out of sight.
    let wide = "echo ok" + String(repeating: " ", count: 40) + "rm -rf ~"
    #expect(GuardText.display(wide).text == "echo ok␣×40rm -rf ~")
    let wideNBSP = "a" + String(repeating: "\u{00A0}", count: 12) + "b"
    #expect(GuardText.display(wideNBSP).text == "a␣×12b")
    // Ordinary indentation stays as typed.
    #expect(GuardText.display("if x:\n    y").text == "if x:\n    y")
    // Unicode line / paragraph separators become real, counted lines.
    let separated = LivePayload.sanitize("echo ok\u{2028}rm -rf ~", max: 100)
    #expect(separated == "echo ok\nrm -rf ~")
    // Trailing blank runs are shown, not dropped.
    #expect(GuardText.display("x\n\n\n").text == "x\n⏎ ×3 blank lines")
}

@Test func suspendedOverlayReportsNoInteractivePoint() {
    let regions = OverlayHitRegions(rects: [CGRect(x: 600, y: 30, width: 300, height: 30)])
    let onBar = CGPoint(x: 700, y: 40)
    #expect(LiveOverlayGeometry.isInteractive(point: onBar, visible: true, suspended: false,
                                              pointing: false, regions: regions))
    // While the agent injects, the panel is click-through, so the owner's click
    // goes to the app beneath: it must count as taking over, not as an overlay click.
    #expect(!LiveOverlayGeometry.isInteractive(point: onBar, visible: true, suspended: true,
                                               pointing: false, regions: regions))
    #expect(!LiveOverlayGeometry.isInteractive(point: onBar, visible: true, suspended: true,
                                               pointing: true, regions: regions))
    #expect(!LiveOverlayGeometry.isInteractive(point: onBar, visible: false, suspended: false,
                                               pointing: false, regions: regions))
}

@Test func guardCardNeverOverlapsBarOrPanel() {
    let screen = CGSize(width: 1440, height: 900)
    let card = CGSize(width: 420, height: 260)
    let bar = CGRect(x: 570, y: 30, width: 300, height: 32)
    let panel = CGRect(x: 1110, y: 108, width: 300, height: 600)
    let avoid = [bar, panel]
    var placements = 0
    for tx in stride(from: 0.0, through: 1400.0, by: 100.0) {
        for ty in stride(from: 40.0, through: 860.0, by: 90.0) {
            let target = CGRect(x: tx, y: ty, width: 40, height: 24)
            let origin = LiveOverlayGeometry.guardCardOrigin(
                target: target, card: card, screen: screen, avoiding: avoid)
            let rect = CGRect(origin: origin, size: card)
            #expect(!rect.intersects(bar))
            #expect(!rect.intersects(panel))
            let onScreen = CGRect(origin: .zero, size: screen).insetBy(dx: 15, dy: 15).contains(rect)
            #expect(onScreen)
            placements += 1
        }
    }
    #expect(placements > 100)
}

@MainActor @Test func alwaysOffersDeny() {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(buttons: ["once", "task"]))
    #expect(model.guardCard?.buttons == ["deny", "once", "task"])
    // Canonical order regardless of payload order.
    model.apply(kind: "guard", payload: guardPayload(buttons: ["task", "show_first", "once", "deny"], id: "g2"))
    #expect(model.guardCard?.buttons == ["deny", "show_first", "once", "task"])
}

@MainActor @Test func payloadNumbersFromRealIPCJSON() throws {
    // The app's IPC decode path (AnyCodable) and JSONSerialization (bridged NSNumber).
    let step = Data(#"{"kind": "step", "index": 3, "text": "Typing the reminder", "status": "acting"}"#.utf8)
    let decoded = try JSONDecoder().decode([String: AnyCodable].self, from: step).mapValues { $0.value }
    let (model, _, _) = makeModel()
    model.apply(kind: "step", payload: decoded)
    #expect(model.steps.map(\.index) == [3])

    let guardJSON = Data(#"""
    {"kind": "guard", "guard_id": "abc", "category": "send_submit", "what": "Click Next",
     "why": "Submitting", "buttons": ["deny", "show_first", "once", "task"], "timeout_s": 1,
     "frame": [840, 520.5, 80, 1]}
    """#.utf8)
    let bridged = try #require(try JSONSerialization.jsonObject(with: guardJSON) as? [String: Any])
    model.apply(kind: "guard", payload: bridged)
    #expect(model.guardCard?.timeoutSeconds == 1)
    #expect(model.guardCard?.frame == CGRect(x: 840, y: 520.5, width: 80, height: 1))

    #expect(LivePayload.number(NSNumber(value: 1)) == 1)
    #expect(LivePayload.number(NSNumber(value: true)) == nil)
    #expect(LivePayload.number(true) == nil)
}

@MainActor @Test func sameGuardIdResendKeepsAnswered() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    armAndClick(model, recorder, clock, "once")
    #expect(recorder.guards.count == 1)
    model.apply(kind: "guard", payload: guardPayload())  // re-sent
    let card = try #require(model.guardCard)
    #expect(card.answered)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func emptyWhatNeverArms() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: " \n\u{00A0} "))
    armAndClick(model, recorder, clock, "once")
    let armed19 = model.isAllowArmed
    #expect(!armed19)
    #expect(recorder.guards.isEmpty)
    let card = try #require(model.guardCard)
    #expect(LiveOverlayModel.notArmedNote(card) == "Nothing to approve: the agent gave no details.")
    // `why` is capped so the buttons stay on screen.
    model.apply(kind: "guard", payload: [
        "guard_id": "w", "what": "x", "why": String(repeating: "y", count: 5_000), "buttons": ["deny"],
    ])
    let whyLength = model.guardCard?.why.count ?? 0
    #expect(whyLength < 400)
}

@Test func zeroWidthCharactersAreNeutralised() {
    let hidden = "rm\u{200B} -rf\u{2060} ~\u{FEFF}\u{00AD}\u{E0041}"
    #expect(LivePayload.sanitize(hidden, max: 100) == "rm\u{FFFD} -rf\u{FFFD} ~\u{FFFD}\u{FFFD}\u{FFFD}")
}

// MARK: - Ruling 53: only the mouse-up being dispatched, fresh and unspent

@MainActor @Test func axPressAfterUnconsumedRealClickIsIgnored() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    // The owner clicks the card background: a real down + up that no button uses.
    realClick(model, recorder)
    // Then a programmatic (Accessibility) press on Allow, no dispatch in flight.
    model.guardChoice("once")
    model.guardChoice("task")
    #expect(recorder.guards.isEmpty)
    #expect(model.rejectionNote == LiveOverlayModel.clickRejectedNote)
}

@MainActor @Test func staleMouseUpIsRejected() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    let n = realDown(model, recorder)
    let staleTime = clock.uptime - 0.6
    dispatch(model, mouseEvent(.leftMouseUp, number: n, at: staleTime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
    // A fresh click still works.
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func lastDownClearedOnEveryMouseUp() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    // An unconsumed real click: its down is spent when the up is delivered...
    let n = realDown(model, recorder)
    realUp(model, recorder, n)
    // ...so the same mouse-up replayed in a later dispatch can't use it.
    dispatch(model, mouseEvent(.leftMouseUp, number: n, at: clock.uptime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)

    // A down on the card followed by a down elsewhere: the card down is gone.
    let onCard = realDown(model, recorder, onCard: true)
    let offCard = realDown(model, recorder, onCard: false)
    dispatch(model, mouseEvent(.leftMouseUp, number: onCard, at: clock.uptime)) { model.guardChoice("once") }
    dispatch(model, mouseEvent(.leftMouseUp, number: offCard, at: clock.uptime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
}

@MainActor @Test func onlyDispatchingMouseUpApproves() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    let n = realDown(model, recorder)
    // The valid down exists, but its mouse-up is not being dispatched (e.g. it
    // is only what NSApp.currentEvent still remembers): refused.
    model.guardChoice("once")
    #expect(recorder.guards.isEmpty)
    #expect(model.dispatchingMouseUp == nil)
    // While it is being dispatched: accepted.
    realUp(model, recorder, n) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)

    // The default provider reads the dispatch field and nothing else.
    let fresh = LiveOverlayModel()
    #expect(fresh.currentEventProvider() == nil)
    let up = try #require(mouseEvent(.leftMouseUp, number: 1))
    fresh.dispatchingMouseUp = up
    let provided = fresh.currentEventProvider()
    #expect(provided === up)
}
#endif
