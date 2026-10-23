#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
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
    _ = NSApplication.shared  // NSEvent bridging needs AppKit initialised; no window is shown.
    let clock = FakeClock()
    let model = LiveOverlayModel(now: { clock.now }, uptime: { clock.uptime })
    model.currentAppEvent = { [weak model] in model?.dispatchingKeyDown }
    model.ownerAuth = AutoApproveAuth()  // other gates are under test here; R100 tests use a manual fake
    let recorder = Recorder(clock: clock)
    recorder.attach(model)
    return (model, recorder, clock)
}

private let guardId = "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12"

/// Device-owner authentication that always succeeds at once (tests of other gates).
@MainActor
private final class AutoApproveAuth: OwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
}

/// Device-owner authentication the test completes by hand (Ruling 100).
@MainActor
private final class ManualAuth: OwnerAuthenticating {
    var reasons: [String] = []
    var pending: [@MainActor (Bool) -> Void] = []
    var cancels = 0
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        reasons.append(reason)
        pending.append(completion)
    }
    func cancel() { cancels += 1 }
    func finish(_ ok: Bool) { if !pending.isEmpty { pending.removeFirst()(ok) } }
}

/// Builds (never posts) a mouse event as an NSEvent.
private func mouseEvent(
    _ type: CGEventType = .leftMouseDown,
    source: CGEventSourceStateID? = .hidSystemState,
    tagged: Bool = false,
    number: Int64? = nil,
    pid: Int64? = 0,
    at uptime: TimeInterval? = 1_000
) -> NSEvent? {
    // Isolated fixtures: constructing mouse events against live HID state can
    // block in sandboxed tests. No event is posted; stamp the intended source.
    let src = CGEventSource(stateID: .privateState)
    guard let cg = CGEvent(mouseEventSource: src, mouseType: type,
                           mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left)
    else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64((source ?? .privateState).rawValue))
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    if let number { cg.setIntegerValueField(.mouseEventNumber, value: number) }
    // Hardware events carry no source pid; constructed ones carry ours unless reset.
    if let pid { cg.setIntegerValueField(.eventSourceUnixProcessID, value: pid) }
    if let uptime { cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000) }
    return NSEvent(cgEvent: cg)
}

/// A real (or tagged) mouse move whose own delta says where it started (Ruling 80).
private func move(from start: CGPoint, to end: CGPoint, tagged: Bool = false) -> NSEvent? {
    guard let cg = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: .mouseMoved,
                           mouseCursorPosition: end, mouseButton: .left) else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64(CGEventSourceStateID.hidSystemState.rawValue))
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.mouseEventDeltaX, value: Int64(end.x - start.x))
    cg.setIntegerValueField(.mouseEventDeltaY, value: Int64(end.y - start.y))
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return NSEvent(cgEvent: cg)
}

private func keyEvent(
    _ keyCode: CGKeyCode, source: CGEventSourceStateID?, tagged: Bool = false, at uptime: TimeInterval = 1_000
) -> NSEvent? {
    let src = CGEventSource(stateID: .privateState)
    guard let cg = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64((source ?? .privateState).rawValue))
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

/// A real Return keyDown being dispatched into the steer field.
private func returnKey(source: CGEventSourceStateID? = .hidSystemState, tagged: Bool = false,
                       keyCode: CGKeyCode = 36, at uptime: TimeInterval) -> NSEvent? {
    let src = CGEventSource(stateID: .privateState)
    guard let cg = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64((source ?? .privateState).rawValue))
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

@MainActor
private func dispatchKey(_ model: LiveOverlayModel, _ event: NSEvent?, _ action: () -> Void) {
    model.dispatchingKeyDown = event
    action()
    model.dispatchingKeyDown = nil
}

/// A model in a world without nested run loops: the app's current event is the
/// keystroke being dispatched (R3).
@MainActor
private func steerModel(uptime: TimeInterval = 1_000) -> LiveOverlayModel {
    let model = LiveOverlayModel(uptime: { uptime })
    model.currentAppEvent = { [weak model] in model?.dispatchingKeyDown }
    return model
}

/// A real (non-Return) keystroke being dispatched while `action` runs.
@MainActor
private func typed(_ model: LiveOverlayModel, _ action: () -> Void) {
    dispatchKey(model, returnKey(keyCode: 0, at: 1_000), action)
}

@MainActor
private func realReturn(_ model: LiveOverlayModel, _ clock: FakeClock, _ action: () -> Void) {
    clock.advance(0.01)  // a distinct keystroke
    dispatchKey(model, returnKey(at: clock.uptime), action)
}

/// A real owner click; `action` runs while its mouse-up is being dispatched.
@MainActor
private func realClick(_ model: LiveOverlayModel, _ recorder: Recorder, onCard: Bool = true,
                       _ action: () -> Void = {}) {
    let n = realDown(model, recorder, onCard: onCard)
    realUp(model, recorder, n, action)
}

/// Legacy pointer/layout setup for tests that exercise those observations.
/// Direct approval no longer requires any of this setup.
@MainActor
private func arm(_ model: LiveOverlayModel, _ clock: FakeClock) {
    model.guardPointerMoved(from: false, to: false)
    model.guardPointerMoved(from: false, to: true)
    fits(model)
    clock.advance(0.7)
}

/// The what-box was laid out and everything fits.
@MainActor
private func fits(_ model: LiveOverlayModel) {
    model.guardWhatGeometry(viewport: 180, content: 60, endMaxY: 61)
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
    #expect(card.decisionButtons == ["deny", "once"])
    let value1 = model.isFrameRed
    #expect(value1)
    let value2 = model.state
    #expect(value2 == "awaiting_guard")

    // "Allow for this task" was not offered, so it cannot be chosen (even armed, real click).
    armAndClick(model, recorder, clock, "task")
    #expect(recorder.guards.isEmpty)
    let value3 = model.guardCard
    #expect(value3 != nil)

    // Unknown button ids are dropped (they cannot be mapped to tool.confirm).
    model.apply(kind: "guard", payload: guardPayload(buttons: ["deny", "approve_all", 7, "once"], id: "g2"))
    let value4 = model.guardCard?.buttons
    #expect(value4 == ["deny", "once"])

    // A guard with no usable buttons still offers Deny, never an Allow.
    model.apply(kind: "guard", payload: guardPayload(buttons: [], id: "g3"))
    let value5 = model.guardCard?.buttons
    #expect(value5 == ["deny"])
}

@MainActor @Test func directApprovalNeedsNoHoverScrollOrDwell() throws {
    for button in ["once", "task"] {
        let (model, recorder, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(what: String(repeating: "Detail\n", count: 60)))
        // No pointer motion, measurement callback, scroll or clock advance.
        #expect(model.isAllowArmed)
        #expect(model.allowArmedShown)
        realClick(model, recorder) { model.guardChoice(button) }
        let decision = try #require(recorder.guards.first)
        #expect(decision.approved)
        #expect(decision.scope == button)
        #expect(recorder.guards.count == 1)
    }
}

@MainActor @Test func directHighRiskApprovalStillRequiresAuthentication() throws {
    let (model, recorder, _) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: guardPayload(category: "delete", buttons: ["deny", "once"]))
    #expect(model.isAllowArmed)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(auth.reasons.count == 1)
    #expect(recorder.guards.isEmpty)
}

@MainActor @Test func agentMarkerFollowsOnlyTaggedInputWithoutAnArrowMessage() throws {
    let (model, recorder, _) = makeModel()
    let controller = LiveOverlayController(model: model)
    let point = CGPoint(x: 400, y: 300)
    controller.observedPointerEvent(try #require(move(from: .zero, to: point, tagged: true)))
    #expect(model.agentCursor?.point == point)
    #expect(model.arrow == nil)
    controller.observedPointerEvent(try #require(move(from: point, to: CGPoint(x: 410, y: 310))))
    #expect(model.agentCursor?.point == point) // Owner motion is a separate cursor.
    controller.observedPointerEvent(try #require(mouseEvent(tagged: true)))
    #expect(model.agentPointerHighlights.count == 1)
    #expect(model.agentCursor?.point == CGPoint(x: 10, y: 10))
    #expect(recorder.guards.isEmpty)
    #expect(recorder.controls.isEmpty)
}

@MainActor @Test func agentMarkerKeepsBriefTargetHistoryWithoutDelayingNextAction() {
    let (model, _, clock) = makeModel()
    for x in [100, 200, 300, 400, 500] {
        model.apply(kind: "arrow_to", payload: ["x": x, "y": 300, "label": "Target"])
    }
    #expect(model.agentCursor?.point == CGPoint(x: 500, y: 300))
    #expect(model.agentCursor?.label == "Target")
    #expect(model.agentPointerHighlights.map(\.point.x) == [200, 300, 400, 500])
    model.agentPointerMoved(to: CGPoint(x: CGFloat.nan, y: 0))
    #expect(model.agentCursor?.point == CGPoint(x: 500, y: 300))
    clock.advance(1.5)
    model.tick()
    #expect(model.agentPointerHighlights.isEmpty)
    #expect(model.agentCursor?.point == CGPoint(x: 500, y: 300)) // Marker persists while planning.
}

@MainActor @Test func agentMarkerYieldsToOwnerAndClearsWhenSessionEnds() {
    let (model, _, _) = makeModel()
    model.apply(kind: "arrow_to", payload: ["x": 200, "y": 300])
    for state in ["paused", "taken_over", "stopped"] {
        model.apply(kind: "state", payload: ["state": state])
        #expect(!model.showsAgentCursor)
    }
    model.apply(kind: "state", payload: ["state": "running"])
    #expect(model.showsAgentCursor)
    model.endSession()
    #expect(model.agentCursor == nil)
    #expect(model.agentPointerHighlights.isEmpty)
    model.reset()
    #expect(model.agentCursor == nil)
}

@MainActor @Test func agentMovementBetweenMouseDownAndUpCannotApprove() throws {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let down = realDown(model, recorder)
    let controller = LiveOverlayController(model: model)
    controller.observedPointerEvent(try #require(move(from: .zero, to: CGPoint(x: 300, y: 200), tagged: true)))
    realUp(model, recorder, down) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
    #expect(model.allowArmedShown)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func guardResolvedClearsCardAndRedFrame() {
    let (model, _, _) = makeModel()
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    model.apply(kind: "guard", payload: guardPayload())
    model.apply(kind: "outline", payload: ["frame": [840.0, 520.0, 80.0, 40.0], "color": "red"])
    let value6 = model.isFrameRed
    #expect(value6)

    // A resolution for some other guard changes nothing.
    model.apply(kind: "guard_resolved", payload: ["guard_id": "ffff", "decision": "deny"])
    let value7 = model.guardCard
    #expect(value7 != nil)
    let value8 = model.isFrameRed
    #expect(value8)

    model.apply(kind: "guard_resolved", payload: ["guard_id": guardId, "decision": "timeout"])
    let value9 = model.guardCard
    #expect(value9 == nil)
    let value10 = model.outline
    #expect(value10 == nil)
    let value11 = model.isFrameRed
    #expect(!value11)
    let value12 = model.state
    #expect(value12 == "running")
    let value13 = model.countdown
    #expect(value13 == 0)
}

@MainActor @Test func stepEventsAppendAndUpdateStatus() {
    let (model, _, _) = makeModel()
    model.apply(kind: "step", payload: ["index": 1, "text": "Opened Downloads", "status": "done"])
    model.apply(kind: "step", payload: ["index": 2, "text": "Selecting invoice-april.pdf", "status": "acting"])
    let value14 = model.steps.map(\.index)
    #expect(value14 == [1, 2])
    let value15 = model.currentStep?.index
    #expect(value15 == 2)

    // Same index updates in place, no duplicate row.
    model.apply(kind: "step", payload: ["index": 2, "text": "Selected invoice-april.pdf", "status": "done"])
    let value16 = model.steps.count
    #expect(value16 == 2)
    let value17 = model.steps[1].status
    #expect(value17 == "done")
    let value18 = model.steps[1].text
    #expect(value18 == "Selected invoice-april.pdf")
    let value19 = model.currentStep
    #expect(value19 == nil)

    // JSON numbers arrive as doubles or bridged NSNumbers too; out-of-order indexes stay sorted.
    model.apply(kind: "step", payload: ["index": 4.0, "text": "Move both PDFs", "status": "planning"])
    model.apply(kind: "step", payload: ["index": NSNumber(value: 3), "text": "Check folder", "status": "weird_status"])
    let value20 = model.steps.map(\.index)
    #expect(value20 == [1, 2, 3, 4])
    let thirdStatus = model.steps[2].status  // unknown values shown verbatim
    #expect(thirdStatus == "weird_status")

    // Malformed steps are ignored, not crashed on.
    model.apply(kind: "step", payload: ["text": "no index"])
    model.apply(kind: "step", payload: ["index": true, "text": "bool index"])
    model.apply(kind: "step", payload: ["index": NSNumber(value: true), "text": "bool index"])
    let value21 = model.steps.count
    #expect(value21 == 4)
}

@MainActor @Test func stateEventSwitchesModeChip() {
    let (model, recorder, _) = makeModel()
    let value22 = model.modeChips.filter(\.isOn).map(\.id)
    #expect(value22 == ["auto"])

    model.apply(kind: "state", payload: ["state": "awaiting_step", "mode": "step"])
    let value23 = model.mode
    #expect(value23 == "step")
    let value24 = model.state
    #expect(value24 == "awaiting_step")
    let value25 = model.modeChips.filter(\.isOn).map(\.id)
    #expect(value25 == ["step"])
    let value26 = model.controlButtons.map(\.action)
    #expect(value26 == ["step_go", "step_skip", "undo", "take_over", "stop"])

    // Switching back to Auto releases autonomy: an Accessibility press (no real click) does nothing.
    model.selectMode("auto")
    #expect(recorder.controls.isEmpty)
    let value27 = model.mode
    #expect(value27 == "step")

    // A real click on the chip sends set_mode and switches immediately.
    realClick(model, recorder, onCard: false) { model.selectMode("auto") }
    #expect(recorder.controls.count == 1)
    #expect(recorder.controls.first?.action == "set_mode")
    #expect(recorder.controls.first?.mode == "auto")
    let value28 = model.modeChips.filter(\.isOn).map(\.id)
    #expect(value28 == ["auto"])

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
    let value29 = model.countdown
    #expect(value29 == 60)

    clock.advance(15.2)
    model.tick()
    let value30 = model.countdown
    #expect(value30 == 45)
    let value31 = model.countdownText
    #expect(value31 == "auto-deny in 0:45")

    clock.advance(50)
    model.tick()
    model.tick()
    let value32 = model.countdown
    #expect(value32 == 0)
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
    #expect(card.what == "echo one\necho two\nrm -i ⟨U+202E⟩txt.exe⟨U+2066⟩x⟨U+2069⟩")
    #expect(card.title == "Run a shell command?")
}

@MainActor @Test func guardWithoutIdIsIgnored() {
    let (model, _, _) = makeModel()
    var payload = guardPayload()
    payload["guard_id"] = ""
    model.apply(kind: "guard", payload: payload)
    let value33 = model.guardCard
    #expect(value33 == nil)
    let value34 = model.isFrameRed
    #expect(!value34)
}

@MainActor @Test func stopClearsGuardLocallyWithoutApproving() {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    model.control("stop")
    #expect(recorder.controls.map(\.action) == ["stop"])
    #expect(recorder.guards.isEmpty)
    let value35 = model.guardCard
    #expect(value35 == nil)
    let value36 = model.state
    #expect(value36 == "stopped")
}

// MARK: - Control bar, arrow, panel

@MainActor @Test func controlClickReactsLocallyBeforeBackend() {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    let value37 = model.controlButtons.map(\.action)
    #expect(value37 == ["pause", "undo", "take_over", "stop"])

    model.control("pause")
    let value38 = model.state
    #expect(value38 == "paused")
    let value39 = model.controlButtons.map(\.action)
    #expect(value39 == ["resume", "undo", "take_over", "stop"])
    model.control("take_over")
    let value40 = model.state
    #expect(value40 == "taken_over")
    let value41 = model.controlButtons.map(\.action)
    #expect(value41 == ["hand_back", "stop"])
    #expect(recorder.controls.map(\.action) == ["pause", "take_over"])

    // Handing back needs a real click; it stays paused until the backend resumes.
    realClick(model, recorder, onCard: false) { model.control("hand_back") }
    let value42 = model.state
    #expect(value42 == "taken_over")
    #expect(recorder.controls.map(\.action) == ["pause", "take_over", "hand_back"])

    // The backend's state event is the source of truth.
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    let value43 = model.state
    #expect(value43 == "running")
}

@MainActor @Test func guardStateHidesPauseInBar() {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let value44 = model.controlButtons.map(\.action)
    #expect(value44 == ["undo", "take_over", "stop"])
    let value45 = model.barTitle.hasPrefix("Paused — needs your OK")
    #expect(value45)
}

@MainActor @Test func arrowOutlineHeardDoneError() {
    let (model, _, _) = makeModel()
    model.apply(kind: "arrow_to", payload: ["x": 1084.0, "y": 172, "label": "Share"])
    let value46 = model.arrow
    #expect(value46 == LiveArrow(point: CGPoint(x: 1084, y: 172), label: "Share"))
    model.apply(kind: "arrow_to", payload: ["x": "nope", "y": 1])
    let keptLabel = model.arrow?.label  // malformed ignored
    #expect(keptLabel == "Share")

    model.apply(kind: "outline", payload: ["frame": [1060.0, 160.0, 48.0, 24.0], "color": "purple"])
    let value47 = model.outline?.frame
    #expect(value47 == CGRect(x: 1060, y: 160, width: 48, height: 24))
    let value48 = model.outline?.colorName
    #expect(value48 == "purple")
    model.apply(kind: "outline", payload: ["frame": [1.0, 2.0, -3.0, 4.0], "color": "purple"])
    let value49 = model.outline?.frame
    #expect(value49 == CGRect(x: 1060, y: 160, width: 48, height: 24))

    model.apply(kind: "heard", payload: ["text": "make it bold instead", "effect": "Adjusted plan"])
    let value50 = model.heard
    #expect(value50 == LiveHeard(text: "make it bold instead", effect: "Adjusted plan"))

    model.apply(kind: "error", payload: ["text": "Could not read the screen after 2 attempts"])
    let value51 = model.errorText
    #expect(value51 == "Could not read the screen after 2 attempts")

    model.apply(kind: "done", payload: ["summary": "Added \"Dentist 3pm\" to the TextEdit note"])
    let value52 = model.summary
    #expect(value52 == "Added \"Dentist 3pm\" to the TextEdit note")
    let value53 = model.arrow
    #expect(value53 == nil)
    let value54 = model.outline
    #expect(value54 == nil)
    let value55 = model.isFinished
    #expect(value55)

    model.apply(kind: "no_such_kind", payload: ["x": 1])  // ignored
    let value56 = model.isFinished
    #expect(value56)
}

@MainActor @Test func steerTypedAndPointed() {
    let (model, recorder, clock) = makeModel()
    model.steerTyped("   ")
    #expect(recorder.steers.isEmpty)
    realReturn(model, clock) { model.steerTyped("also cc Sam") }
    #expect(recorder.steers.count == 1)
    #expect(recorder.steers.first?.kind == "type")
    #expect(recorder.steers.first?.text == "also cc Sam")

    realClick(model, recorder, onCard: false) { model.beginPointing() }
    let value57 = model.pointing
    #expect(value57)
    realClick(model, recorder, onCard: false) { model.pick(point: CGPoint(x: 912, y: 304)) }
    let value58 = model.pointing
    #expect(!value58)
    #expect(recorder.steers.count == 2)
    #expect(recorder.steers.last?.kind == "point")
    #expect(recorder.steers.last?.point == CGPoint(x: 912, y: 304))

    // A pick outside pointing mode sends nothing.
    realClick(model, recorder, onCard: false) { model.pick(point: CGPoint(x: 1, y: 1)) }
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

    // Synthetic pointer moves never count as owner motion or consent.
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    fits(model)
    let controller = LiveOverlayController(model: model)
    let cardFrame = CGRect(x: 600, y: 600, width: 420, height: 240)
    controller.guardCardFrameChanged(cardFrame)
    controller.pointerMoved(try #require(move(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 10, y: 10), tagged: true)),
                            at: CGPoint(x: 10, y: 10))
    controller.pointerMoved(try #require(move(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 700, y: 700), tagged: true)),
                            at: CGPoint(x: 700, y: 700))
    clock.advance(1)
    #expect(model.guardCard?.pointerEntered == false)
    #expect(recorder.guards.isEmpty)
    // A synthetic (tagged) mouse-down is never recorded, so its mouse-up can't approve.
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, tagged: true, number: 77, at: clock.uptime)),
                        onGuardCard: true)
    dispatch(model, mouseEvent(.leftMouseUp, tagged: true, number: 77, at: clock.uptime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)

    // Real moves from outside onto the card arm it; then a real click approves.
    controller.pointerMoved(try #require(move(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 10, y: 10))),
                            at: CGPoint(x: 10, y: 10))
    controller.pointerMoved(try #require(move(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 700, y: 700))),
                            at: CGPoint(x: 700, y: 700))
    clock.advance(0.4)  // the click comes ≥ 300 ms after the real entry
    let armed2 = model.isAllowArmed
    #expect(armed2)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func availableChoicesNeverApproveWithoutOwnerDecision() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    #expect(model.isAllowArmed)
    #expect(model.allowArmedShown)
    clock.advance(5)
    model.tick()
    #expect(model.allowArmedShown)
    #expect(recorder.guards.isEmpty)
    model.guardChoice("deny")
    #expect(recorder.guards.count == 1)
    #expect(recorder.guards.first?.approved == false)
    model.apply(kind: "guard", payload: guardPayload(id: "second"))
    #expect(model.allowArmedShown)
    #expect(model.guardCard?.decisionButtons == ["deny", "once", "task"])
    #expect(recorder.guards.count == 1)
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
    model.guardPointerMoved(from: false, to: false)
    model.guardPointerMoved(from: false, to: true)
    fits(model)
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
    let value59 = model.rejectionNote
    #expect(value59 == LiveOverlayModel.clickRejectedNote)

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

    // A mouse-down made on a replaced card cannot approve its replacement.
    let (m2, r2, _) = makeModel()
    m2.apply(kind: "guard", payload: guardPayload())
    let early = realDown(m2, r2)
    m2.apply(kind: "guard", payload: guardPayload(id: "replacement"))
    realUp(m2, r2, early) { m2.guardChoice("once") }
    #expect(r2.guards.isEmpty)

    // Autonomy-releasing controls need a real click too; the state doesn't flip.
    let (m3, r3, _) = makeModel()
    m3.apply(kind: "state", payload: ["state": "paused", "mode": "auto"])
    m3.control("resume")
    let value60 = m3.state
    #expect(value60 == "paused")
    m3.apply(kind: "state", payload: ["state": "awaiting_step", "mode": "step"])
    m3.control("step_go")
    let value61 = m3.state
    #expect(value61 == "awaiting_step")
    m3.apply(kind: "state", payload: ["state": "taken_over", "mode": "step"])
    m3.control("hand_back")
    let value62 = m3.state
    #expect(value62 == "taken_over")
    #expect(r3.controls.isEmpty)
    // Safe controls (stop, pause, take over) never need one.
    m3.control("stop")
    #expect(r3.controls.map(\.action) == ["stop"])
}

@MainActor @Test func cardMovementInvalidatesInFlightClickButNeedsNoNewHover() throws {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let controller = LiveOverlayController(model: model)
    let frame = CGRect(x: 600, y: 600, width: 420, height: 240)
    controller.guardCardFrameChanged(frame)
    #expect(model.allowArmedShown)
    let down = realDown(model, recorder)
    controller.guardCardFrameChanged(frame.offsetBy(dx: 0, dy: 40))
    realUp(model, recorder, down) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
    #expect(model.allowArmedShown)
    // The next complete real click works, even with a stationary pointer.
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func completeLongDetailsAreAvailableWithoutScrollButStillRequireAuth() throws {
    let (model, recorder, _) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    let what = "echo ok" + String(repeating: "\n", count: 21) + "rm -rf ~"
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"], what: what))
    let card = try #require(model.guardCard)
    #expect(card.what == "echo ok\n⏎ ×20 blank lines\nrm -rf ~")
    #expect(card.whatLineCount == 3)
    #expect(model.allowArmedShown)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(auth.reasons.count == 1)
    #expect(recorder.guards.isEmpty)
    auth.finish(true)
    #expect(recorder.guards.count == 1)

    let long = (1...50).map { "line \($0)" }.joined(separator: "\n")
    model.apply(kind: "guard", payload: guardPayload(what: long, id: "long"))
    #expect(model.guardCard?.whatLineCount == 50)
    #expect(model.guardCard?.whatTruncated == false)
    #expect(model.allowArmedShown)
    model.apply(kind: "guard", payload: guardPayload(what: "rm a b c … [truncated]", id: "cut"))
    #expect(model.guardCard?.whatTruncated == true)
    #expect(!model.allowArmedShown)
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
    let value64 = model.guardCard?.buttons
    #expect(value64 == ["deny", "once", "task"])
    // Canonical order regardless of payload order.
    model.apply(kind: "guard", payload: guardPayload(buttons: ["task", "show_first", "once", "deny"], id: "g2"))
    let value65 = model.guardCard?.buttons
    #expect(value65 == ["deny", "show_first", "once", "task"])
}

@MainActor @Test func payloadNumbersFromRealIPCJSON() throws {
    // The app's IPC decode path (AnyCodable) and JSONSerialization (bridged NSNumber).
    let step = Data(#"{"kind": "step", "index": 3, "text": "Typing the reminder", "status": "acting"}"#.utf8)
    let decoded = try JSONDecoder().decode([String: AnyCodable].self, from: step).mapValues { $0.value }
    let (model, _, _) = makeModel()
    model.apply(kind: "step", payload: decoded)
    let value66 = model.steps.map(\.index)
    #expect(value66 == [3])

    let guardJSON = Data(#"""
    {"kind": "guard", "guard_id": "abc", "category": "send_submit", "what": "Click Next",
     "why": "Submitting", "buttons": ["deny", "show_first", "once", "task"], "timeout_s": 1,
     "frame": [840, 520.5, 80, 1]}
    """#.utf8)
    let bridged = try #require(try JSONSerialization.jsonObject(with: guardJSON) as? [String: Any])
    model.apply(kind: "guard", payload: bridged)
    let value67 = model.guardCard?.timeoutSeconds
    #expect(value67 == 1)
    let value68 = model.guardCard?.frame
    #expect(value68 == CGRect(x: 840, y: 520.5, width: 80, height: 1))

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
    let value69 = model.rejectionNote
    #expect(value69 == LiveOverlayModel.clickRejectedNote)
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
    let value70 = model.dispatchingMouseUp
    #expect(value70 == nil)
    // While it is being dispatched: accepted.
    realUp(model, recorder, n) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)

    // The approval event is the dispatch field and nothing else.
    let fresh = LiveOverlayModel()
    let none = fresh.approvalEvent
    #expect(none == nil)
    let up = try #require(mouseEvent(.leftMouseUp, number: 1))
    fresh.dispatchingMouseUp = up
    let provided = fresh.approvalEvent
    #expect(provided === up)
}

// MARK: - Task 12 fix round 2

private func scrollEvent(source: CGEventSourceStateID? = .hidSystemState, tagged: Bool = false) -> NSEvent? {
    let src = CGEventSource(stateID: .privateState)
    guard let cg = CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0)
    else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64((source ?? .privateState).rawValue))
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    return NSEvent(cgEvent: cg)
}

/// Registers the what-box viewport frame and returns a point inside it.
@MainActor
private func whatBox(_ model: LiveOverlayModel) -> CGPoint {
    model.guardWhatViewportFrame = CGRect(x: 600, y: 600, width: 400, height: 180)
    return CGPoint(x: 700, y: 650)
}

/// Pointer entered from outside, dwell passed, entry ≥ 300 ms ago — but the
/// what-box geometry is left to the test.
@MainActor
private func armPointerOnly(_ model: LiveOverlayModel, _ clock: FakeClock) {
    model.guardPointerMoved(from: false, to: false)
    model.guardPointerMoved(from: false, to: true)
    clock.advance(0.7)
}

@MainActor @Test func syntheticScrollIsNotDeliveredToCard() throws {
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    let tagged = try #require(scrollEvent(tagged: true))
    let combined = try #require(scrollEvent(source: .combinedSessionState))
    let real = try #require(scrollEvent())
    let taggedDelivered = panel.shouldDeliver(tagged)
    let combinedDelivered = panel.shouldDeliver(combined)
    let realDelivered = panel.shouldDeliver(real)
    #expect(!taggedDelivered)
    #expect(!combinedDelivered)
    #expect(realDelivered)
    for type: NSEvent.EventType in [.scrollWheel, .beginGesture, .endGesture, .magnify, .swipe,
                                     .smartMagnify, .rotate, .pressure] {
        #expect(LiveOverlayInputFilter.gatedTypes.contains(type))
    }
}

@MainActor @Test func scrollingDetailsNeverDisablesValidChoices() {
    let (model, recorder, clock) = makeModel()
    let inBox = whatBox(model)
    model.apply(kind: "guard", payload: guardPayload(what: (1...40).map { "line \($0)" }.joined(separator: "\n")))
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 560)
    let armedTop = model.guardCard?.whatEndInView == true
    #expect(!armedTop)
    // The visible-end indicator follows real scrolling.
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: -40)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 180)
    let armedEnd = model.guardCard?.whatEndInView == true
    #expect(armedEnd)
    // Scrolling back up changes that indicator without disabling decisions.
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: 40)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 400)
    let armedBackUp = model.guardCard?.whatEndInView == true
    #expect(!armedBackUp)
    #expect(model.allowArmedShown)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func programmaticScrollCannotRecordConsent() {
    let (model, recorder, clock) = makeModel()
    let inBox = whatBox(model)
    model.apply(kind: "guard", payload: guardPayload(what: (1...40).map { "line \($0)" }.joined(separator: "\n")))
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 560)
    // An AX scroll-bar value set / AXScrollToVisible jumps to the end: no real scroll.
    clock.advance(1)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 180)
    let armedByAX = model.guardCard?.whatEndInView == true
    #expect(!armedByAX)
    model.guardChoice("once")  // AX invocation has no real click.
    #expect(recorder.guards.isEmpty)
    // A real scroll opens it; a later programmatic nudge (end still visible) closes it again.
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: -40)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 179)
    let armedReal = model.guardCard?.whatEndInView == true
    #expect(armedReal)
    clock.advance(1)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 170)
    let armedAfterNudge = model.guardCard?.whatEndInView == true
    #expect(!armedAfterNudge)
}

@MainActor @Test func layoutMeasurementDoesNotGateValidChoices() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    armPointerOnly(model, clock)
    // Not measured yet (zero viewport / zero content) is never "fits".
    model.guardWhatGeometry(viewport: 0, content: 0, endMaxY: 0)
    let armedZero = model.isAllowArmed
    #expect(armedZero)
    model.guardWhatGeometry(viewport: 0, content: 60, endMaxY: 61)
    let armedUnmeasured = model.isAllowArmed
    #expect(armedUnmeasured)
    // Measured and it fits: armed with no scrolling at all.
    model.guardWhatGeometry(viewport: 60, content: 60, endMaxY: 61)
    let armedFits = model.isAllowArmed
    #expect(armedFits)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@Test func blankRenderingFillersAreVisibleAndNotEmpty() {
    let fillers = "\u{3164}\u{115F}\u{1160}\u{FFA0}\u{2800}"
    let shown = GuardText.sanitizeStrict(fillers, maxScalars: 100)
    #expect(shown == "⟨U+3164⟩⟨U+115F⟩⟨U+1160⟩⟨U+FFA0⟩⟨U+2800⟩")
    let invisible = "a\u{FE0F}b\u{206A}c\u{FFF9}d\u{1D173}e\u{200B}f"
    #expect(GuardText.sanitizeStrict(invisible, maxScalars: 100)
            == "a⟨U+FE0F⟩b⟨U+206A⟩c⟨U+FFF9⟩d⟨U+1D173⟩e⟨U+200B⟩f")
}

@MainActor @Test func blankFillerWhatIsNotEmpty() throws {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: "\u{3164}\u{3164}"))
    let card = try #require(model.guardCard)
    let empty = card.whatIsEmpty
    #expect(!empty)
    #expect(card.what.contains("⟨U+3164⟩"))
}

@Test func combiningFloodIsCapped() {
    let flood = "a" + String(repeating: "\u{0301}", count: 50)
    #expect(GuardText.sanitizeStrict(flood, maxScalars: 1_000) == "a\u{0301}\u{0301}⟨+48 marks⟩")
    // Length is capped in scalars: one giant grapheme can't slip past the cap.
    let giant = "x" + String(repeating: "\u{0301}", count: 30_000)
    let capped = GuardText.sanitizeStrict(giant, maxScalars: 20_000)
    let scalarCount = capped.unicodeScalars.count
    #expect(scalarCount < 100)
    #expect(capped.hasSuffix("[display truncated]"))
}

@MainActor @Test func singleLongLineShowsMoreIndicator() {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: String(repeating: "rm -rf /tmp/x ", count: 200)))
    model.guardWhatGeometry(viewport: 180, content: 600, endMaxY: 600)
    let more = model.guardWhatMoreBelow ?? ""
    #expect(more.hasPrefix("+30 more lines below"))
    model.guardWhatGeometry(viewport: 180, content: 120, endMaxY: 121)
    let none = model.guardWhatMoreBelow
    #expect(none == nil)
}

@Test func rtlLettersCannotReorderCommand() {
    let command = "cp a.txt \u{05D0}\u{05D1}/ /etc\nrm -rf ~"
    let isolated = GuardText.ltrIsolated(command)
    #expect(isolated == "\u{2066}cp a.txt \u{05D0}\u{05D1}/ /etc\u{2069}\n\u{2066}rm -rf ~\u{2069}")
    // Payload-supplied direction overrides never survive sanitising.
    let shown = GuardText.sanitizeStrict("\u{202E}rm -rf ~", maxScalars: 100)
    #expect(shown == "⟨U+202E⟩rm -rf ~")
}

@MainActor @Test func releasingControlRefusalIsVisibleWithoutCard() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "state", payload: ["state": "paused", "mode": "auto"])
    model.control("resume")  // no real click
    #expect(recorder.controls.isEmpty)
    let notice = model.barNotice
    #expect(notice == LiveOverlayModel.clickRejectedNote)
    clock.advance(4.1)
    model.expireNotices()
    let cleared = model.barNotice
    #expect(cleared == nil)
}

@MainActor @Test func syntheticMotionCannotApproveButDoesNotLockOutNextOwnerClick() throws {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let controller = LiveOverlayController(model: model)
    controller.guardCardFrameChanged(CGRect(x: 600, y: 600, width: 420, height: 240))
    controller.pointerMoved(try #require(move(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 700, y: 700), tagged: true)),
                            at: CGPoint(x: 700, y: 700))
    #expect(model.guardCard?.pointerEntered == false)
    #expect(model.allowArmedShown)
    model.guardChoice("once")
    #expect(recorder.guards.isEmpty)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func axPressOnUndoIsIgnored() {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "state", payload: ["state": "paused", "mode": "step"])
    model.control("undo")
    #expect(recorder.controls.isEmpty)
    realClick(model, recorder, onCard: false) { model.control("undo") }
    #expect(recorder.controls.map(\.action) == ["undo"])
}

@MainActor @Test func axConfirmOnSteerFieldSendsNothing() {
    let (model, recorder, clock) = makeModel()
    // AX value set + AXConfirm: onSubmit fires with no keystroke being dispatched.
    let sentByAX = model.steerTyped("delete everything")
    #expect(!sentByAX)
    // Tagged / non-HID Return, or a real key that isn't Return.
    dispatchKey(model, returnKey(tagged: true, at: clock.uptime)) { model.steerTyped("a") }
    dispatchKey(model, returnKey(source: .combinedSessionState, at: clock.uptime)) { model.steerTyped("b") }
    dispatchKey(model, returnKey(keyCode: 0, at: clock.uptime)) { model.steerTyped("c") }
    #expect(recorder.steers.isEmpty)
    let note = model.rejectionNote
    #expect(note == LiveOverlayModel.steerRejectedNote)
    // The owner's real Return sends once; the same keystroke can't send twice.
    let event = returnKey(at: clock.uptime)
    dispatchKey(model, event) { model.steerTyped("also cc Sam") }
    dispatchKey(model, event) { model.steerTyped("also cc Sam") }
    #expect(recorder.steers.count == 1)
    // A real click on Send works too.
    realClick(model, recorder, onCard: false) { model.steerTyped("use the blue one") }
    #expect(recorder.steers.count == 2)
}

@MainActor @Test func axPressOnPointButtonIsIgnored() {
    let (model, recorder, _) = makeModel()
    model.beginPointing()
    let pointingAfterAX = model.pointing
    #expect(!pointingAfterAX)
    realClick(model, recorder, onCard: false) { model.beginPointing() }
    let pointing = model.pointing
    #expect(pointing)
    // A programmatic "click" on the catcher sends nothing and keeps pointing.
    model.pick(point: CGPoint(x: 5, y: 5))
    #expect(recorder.steers.isEmpty)
    let stillPointing = model.pointing
    #expect(stillPointing)
}

@MainActor @Test func escInSteerFieldDoesNotDeny() {
    #expect(GuardCard.keyBinding(for: "deny", steerConsumesEscape: true) == nil)
    #expect(GuardCard.keyBinding(for: "deny", steerConsumesEscape: false) == .cancelAction)
    #expect(GuardCard.keyBinding(for: "once", steerConsumesEscape: false) == nil)
    // Esc clears a focused, non-empty field; with the field empty a second Esc
    // still Denies, so a focus set can't disable the Deny shortcut.
    let model = steerModel()
    model.steerFieldFocused = true
    typed(model) { _ = model.steerFieldSet("x") }
    let consumesWithText = model.steerConsumesEscape
    #expect(consumesWithText)
    typed(model) { _ = model.steerFieldSet("") }
    let consumesEmpty = model.steerConsumesEscape
    #expect(!consumesEmpty)
    // A tainted field never swallows Esc (Deny stays reachable).
    _ = model.steerFieldSet("agent text")
    let consumesTainted = model.steerConsumesEscape
    #expect(!consumesTainted)
}

@MainActor @Test func truncatedWhatDisablesAllow() throws {
    let (model, recorder, clock) = makeModel()
    var payload = guardPayload(what: "rm -rf ~/Library/Caches/one ~/Library/Caches/two")
    payload["what_truncated"] = true
    model.apply(kind: "guard", payload: payload)
    let card = try #require(model.guardCard)
    #expect(card.whatTruncated)
    #expect(LiveOverlayModel.notArmedNote(card) == LiveOverlayModel.truncatedNote)
    armAndClick(model, recorder, clock, "once")
    armAndClick(model, recorder, clock, "task")
    #expect(recorder.guards.isEmpty)
    // Deny and Show me first remain.
    model.guardChoice("show_first")
    model.guardChoice("deny")
    #expect(recorder.guards.count == 1)
    // A JSON-bridged flag works too; false does nothing.
    let bridged: [String: Any] = ["guard_id": "b", "what": "ls", "buttons": ["deny", "once"],
                                  "what_truncated": NSNumber(value: true)]
    model.apply(kind: "guard", payload: bridged)
    let bridgedTruncated = model.guardCard?.whatTruncated ?? false
    #expect(bridgedTruncated)
    model.apply(kind: "guard", payload: ["guard_id": "c", "what": "ls", "buttons": ["deny"], "what_truncated": false])
    let notTruncated = model.guardCard?.whatTruncated ?? true
    #expect(!notTruncated)
}

@Test func guardCardPlacementOnSmallScreens() {
    for screen in [CGSize(width: 1024, height: 640), CGSize(width: 1280, height: 720)] {
        let bar = CGRect(x: (screen.width - 380) / 2, y: 30, width: 380, height: 32)
        let panel = CGRect(x: screen.width - 316, y: 80, width: 300, height: 420)
        // Taller than the space below the bar: the what-box must shrink.
        let card = CGSize(width: 420, height: screen.height - 60)
        for tx in stride(from: 0.0, through: screen.width - 40, by: 120.0) {
            for ty in stride(from: 70.0, through: screen.height - 40, by: 80.0) {
                let placed = LiveOverlayGeometry.guardCardPlacement(
                    target: CGRect(x: tx, y: ty, width: 40, height: 24), card: card, screen: screen,
                    bar: bar, avoiding: [panel], whatHeight: 180)
                let rect = CGRect(origin: placed.origin, size: CGSize(width: card.width, height: placed.height))
                let coversStop = rect.intersects(bar)
                #expect(!coversStop)
                let onScreen = CGRect(origin: .zero, size: screen).contains(rect)
                #expect(onScreen)
                let minimum: CGFloat = card.height - 132
                #expect(placed.height >= minimum)
            }
        }
    }
}

@MainActor @Test func targetOnAnotherDisplayKeepsAllowDisabled() throws {
    let (model, recorder, clock) = makeModel()
    model.screenSize = CGSize(width: 1440, height: 900)
    var payload = guardPayload()
    payload["frame"] = [2_100.0, 300.0, 80.0, 40.0]  // on a display to the right
    model.apply(kind: "guard", payload: payload)
    let off = model.targetOffPrimary
    #expect(off)
    armAndClick(model, recorder, clock, "once")
    #expect(recorder.guards.isEmpty)
    let note = model.rejectionNote
    #expect(note == LiveOverlayModel.offDisplayNote)
}

@MainActor @Test func filteredMouseUpClearsRecordedDown() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    arm(model, clock)
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    panel.overlayModel = model
    let n = realDown(model, recorder)
    // A tagged mouse-up is filtered (never delivered) but still spends the down.
    panel.sendEvent(try #require(mouseEvent(.leftMouseUp, tagged: true, number: n, at: clock.uptime)))
    dispatch(model, mouseEvent(.leftMouseUp, number: n, at: clock.uptime)) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
}

@MainActor @Test func directClickNeedsNoPointerInstruction() {
    let (model, recorder, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
    #expect(model.rejectionNote == nil)
}

// MARK: - Ruling 78: shell cards list non-ASCII scalars

@MainActor @Test func shellCardListsNonAsciiScalars() throws {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(
        category: "shell", buttons: ["deny", "once"],
        what: "ls \u{0627} caf\u{00E9} \u{00E9}\u{202E}x \u{0378}"))
    let card = try #require(model.guardCard)
    let listed = card.nonAsciiScalars
    // Suspicious first (bidi, then non-Latin letters), then the rest in order seen.
    #expect(listed == [
        "U+202E RIGHT-TO-LEFT OVERRIDE",
        "U+0627 ARABIC LETTER ALEF",
        "U+00E9 LATIN SMALL LETTER E WITH ACUTE",
        "U+0378",
    ])
    let more = card.nonAsciiMore
    #expect(more == 0)
    #expect(GuardCard.nonAsciiHeading == "Contains non-ASCII characters:")

    // Capped at 20 entries, then "+N more".
    let many = (0..<25).map { String(UnicodeScalar(0x0410 + $0)!) }.joined()
    model.apply(kind: "guard", payload: guardPayload(category: "shell", what: "echo " + many, id: "many"))
    let capped = try #require(model.guardCard)
    #expect(capped.nonAsciiScalars.count == 20)
    #expect(capped.nonAsciiMore == 5)
    #expect(capped.nonAsciiMoreText == "+5 more")

    // Only for shell cards; plain ASCII lists nothing.
    model.apply(kind: "guard", payload: guardPayload(category: "send_submit", what: "caf\u{00E9}", id: "notshell"))
    let other = try #require(model.guardCard)
    #expect(other.nonAsciiScalars.isEmpty)
    model.apply(kind: "guard", payload: guardPayload(category: "shell", what: "rm -rf /tmp/x", id: "ascii"))
    let ascii = try #require(model.guardCard)
    #expect(ascii.nonAsciiScalars.isEmpty)
}

// MARK: - Task 12 fix round 3

@MainActor @Test func scrollElsewhereCannotMarkDetailsRead() {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: (1...40).map { "line \($0)" }.joined(separator: "\n")))
    _ = whatBox(model)
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 560)
    // A real scroll in the task panel (outside the what-box), then an AX jump to the end.
    model.noteRealScroll(timestamp: clock.uptime, location: CGPoint(x: 1200, y: 300), deltaY: -40)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 180)
    let armed = model.guardCard?.whatEndInView == true
    #expect(!armed)
    model.guardChoice("once")  // No hardware click accompanied the AX jump.
    #expect(recorder.guards.isEmpty)
}

@MainActor @Test func scrollInBoxOppositeDirectionDoesNotMarkDetailsRead() {
    let (model, _, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: (1...40).map { "line \($0)" }.joined(separator: "\n")))
    let inBox = whatBox(model)
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 560)
    // A real scroll UP inside the box, but the content jumps DOWN to the end.
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: 40)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 180)
    let armedOpposite = model.guardCard?.whatEndInView == true
    #expect(!armedOpposite)
    // The same scroll in the matching direction is trusted.
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: -40)
    model.guardWhatGeometry(viewport: 180, content: 560, endMaxY: 179)
    let armedMatching = model.guardCard?.whatEndInView == true
    #expect(armedMatching)
}

@MainActor @Test func axSetThenRealReturnSendsNothing() {
    let (model, recorder, clock) = makeModel()
    // The agent writes into the steer field through Accessibility (no keystroke).
    _ = model.steerFieldSet("delete all my files")
    let tainted = model.steerTainted
    #expect(tainted)
    // The owner then presses Return for real: nothing is sent, the field is cleared.
    var result = LiveOverlayModel.SteerResult.sent
    realReturn(model, clock) { result = model.submitSteer("delete all my files") }
    #expect(result == .taintedCleared)
    #expect(recorder.steers.isEmpty)
    let note = model.rejectionNote
    #expect(note == LiveOverlayModel.steerTaintedNote)
    // The field was cleared by the model; nothing is tainted any more.
    let taintedAfterClear = model.steerTainted
    #expect(!taintedAfterClear)
}

@MainActor @Test func taintClearsOnlyAfterOwnerEmptiesField() {
    let (model, recorder, clock) = makeModel()
    _ = model.steerFieldSet("rm -rf ~")                          // AX write
    typed(model) { _ = model.steerFieldSet("rm -rf ~ now") }    // owner types more
    let stillTainted = model.steerTainted
    #expect(stillTainted)
    typed(model) { _ = model.steerFieldSet("") }                // owner empties it
    typed(model) { _ = model.steerFieldSet("use the blue one") }
    let clean = model.steerTainted
    #expect(!clean)
    realReturn(model, clock) { _ = model.submitSteer("use the blue one") }
    #expect(recorder.steers.count == 1)
    // A non-real empty doesn't clear a taint.
    _ = model.steerFieldSet("x")
    _ = model.steerFieldSet("")
    let taintedByFakeEmpty = model.steerTainted
    #expect(taintedByFakeEmpty)
}

@MainActor @Test func invisibleCharactersRemovedOnInputWithNote() {
    let model = steerModel()
    var stored = ""
    typed(model) { stored = model.steerFieldSet("send to \u{202E}moc.liame\u{200B}") }
    #expect(stored == "send to moc.liame")
    let note = model.steerNotice
    #expect(note == LiveOverlayModel.invisibleRemovedNote)
    #expect(LiveOverlayModel.steerFieldMaxLines == 4)
}

@MainActor @Test func warpOntoCardThenJiggleDoesNotRecordOwnerEntry() throws {
    let (model, _, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    fits(model)
    let controller = LiveOverlayController(model: model)
    controller.guardCardFrameChanged(CGRect(x: 600, y: 600, width: 420, height: 240))
    clock.advance(1)
    // Real move outside the card.
    controller.pointerMoved(try #require(move(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 10, y: 10))),
                            at: CGPoint(x: 10, y: 10))
    // The cursor is warped onto the card (no event), then jiggled for real:
    // the jiggle starts inside although the last real position was outside.
    controller.pointerMoved(try #require(move(from: CGPoint(x: 700, y: 700), to: CGPoint(x: 703, y: 701))),
                            at: CGPoint(x: 703, y: 701))
    controller.pointerMoved(try #require(move(from: CGPoint(x: 703, y: 701), to: CGPoint(x: 706, y: 702))),
                            at: CGPoint(x: 706, y: 702))
    let armed = model.guardCard?.pointerEntered == true
    #expect(!armed)
    // Warped again to just outside the edge, then a real jiggle crosses in: the
    // earlier real "outside" was voided by the warp, so this is not an entry.
    controller.pointerMoved(try #require(move(from: CGPoint(x: 595, y: 700), to: CGPoint(x: 605, y: 700))),
                            at: CGPoint(x: 605, y: 700))
    let armedAfterCrossing = model.guardCard?.pointerEntered == true
    #expect(!armedAfterCrossing)
}

@MainActor @Test func realEntryWithDeltaFromOutsideIsRecorded() throws {
    let (model, _, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    fits(model)
    let controller = LiveOverlayController(model: model)
    controller.guardCardFrameChanged(CGRect(x: 600, y: 600, width: 420, height: 240))
    clock.advance(1)
    controller.pointerMoved(try #require(move(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 590, y: 590))),
                            at: CGPoint(x: 590, y: 590))
    // One move whose own delta starts outside and ends inside: a real entry.
    controller.pointerMoved(try #require(move(from: CGPoint(x: 590, y: 590), to: CGPoint(x: 610, y: 610))),
                            at: CGPoint(x: 610, y: 610))
    let armed = model.guardCard?.pointerEntered == true
    #expect(armed)
}

@Test func literalMarkerGlyphsAreEscaped() {
    let fake = "echo ok ⟨U+200B⟩ ␣×40 ⏎ ×3 blank lines"
    let shown = GuardText.sanitizeStrict(fake, maxScalars: 200)
    #expect(shown == "echo ok ⟨U+27E8⟩U+200B⟨U+27E9⟩ ⟨U+2423⟩×40 ⟨U+23CE⟩ ×3 blank lines")
}

@MainActor @Test func offCardAgentTextIsStrictlySanitised() {
    let (model, _, _) = makeModel()
    model.apply(kind: "arrow_to", payload: ["x": 1.0, "y": 2.0, "label": "Sha\u{202E}re"])
    let label = model.arrow?.label  // read before `done` clears the arrow
    model.apply(kind: "step", payload: ["index": 1, "text": "Click\u{200B} OK", "status": "acting"])
    model.apply(kind: "heard", payload: ["text": "hi\u{2066}", "effect": "ok"])
    model.apply(kind: "error", payload: ["text": "bad\u{3164}"])
    model.apply(kind: "done", payload: ["summary": "done\u{FE0F}"])
    let step = model.steps.first?.text
    let heard = model.heard?.text
    let error = model.errorText
    let summary = model.summary
    #expect(label == "Sha⟨U+202E⟩re")
    #expect(step == "Click⟨U+200B⟩ OK")
    #expect(heard == "hi⟨U+2066⟩")
    #expect(error == "bad⟨U+3164⟩")
    #expect(summary == "done⟨U+FE0F⟩")
}

@MainActor @Test func guardCardViewModelForcesLTR() throws {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: "cp a \u{05D0}/ b"))
    let display = model.guardWhatDisplayText
    #expect(display == "\u{2066}cp a \u{05D0}/ b\u{2069}")
    let direction = model.guardWhatLayoutDirection
    #expect(direction == .leftToRight)
    let hint = LiveOverlayModel.scrollHint
    #expect(hint == "Scroll with the trackpad or mouse wheel to read to the end")
}

// MARK: - Task 12 fix round 4

@MainActor @Test func axSetWithinWindowAfterRealKeyIsTainted() {
    let model = steerModel(uptime: 1_000.1)
    // A real keystroke was just delivered (t = 1000)…
    typed(model) { _ = model.steerFieldSet("use") }
    // …and 100 ms later, with no keystroke being dispatched, the text changes.
    _ = model.steerFieldSet("use rm -rf ~")
    let tainted = model.steerTainted
    #expect(tainted)
}

@MainActor @Test func bindingSetDuringRealKeyDispatchIsReal() {
    let model = steerModel()
    typed(model) { _ = model.steerFieldSet("a") }
    typed(model) { _ = model.steerFieldSet("ab") }
    let tainted = model.steerTainted
    #expect(!tainted)
    // A tagged or non-HID keystroke being dispatched is not the owner's.
    dispatchKey(model, returnKey(tagged: true, keyCode: 0, at: 1_000)) { _ = model.steerFieldSet("abc") }
    let taintedByTagged = model.steerTainted
    #expect(taintedByTagged)
}

@MainActor @Test func axSetBetweenKeystrokesTaintsOnNextKey() {
    let model = steerModel()
    typed(model) { _ = model.steerFieldSet("ab") }
    // An AX set changed the field editor without going through the binding;
    // the next real keystroke finds the mismatch.
    model.steerKeyDispatchBegins(fieldText: "ab; rm -rf ~")
    let tainted = model.steerTainted
    #expect(tainted)
    // Matching text is fine.
    let clean = steerModel()
    typed(clean) { _ = clean.steerFieldSet("ab") }
    clean.steerKeyDispatchBegins(fieldText: "ab")
    let cleanTainted = clean.steerTainted
    #expect(!cleanTainted)
}

private func cmdKey(_ keyCode: CGKeyCode, tagged: Bool = false,
                    source: CGEventSourceStateID = .hidSystemState) -> NSEvent? {
    guard let cg = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: keyCode, keyDown: true)
    else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64(source.rawValue))
    cg.flags = .maskCommand
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    cg.timestamp = CGEventTimestamp(1_000 * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

@MainActor @Test func syntheticCmdVIsSwallowed() throws {
    let tagged = try #require(cmdKey(9, tagged: true))
    let combined = try #require(cmdKey(9, source: .combinedSessionState))
    let cut = try #require(cmdKey(7, tagged: true))
    #expect(LiveOverlayPanel.keyEquivalentDecision(tagged) == .swallow)
    #expect(LiveOverlayPanel.keyEquivalentDecision(combined) == .swallow)
    #expect(LiveOverlayPanel.keyEquivalentDecision(cut) == .swallow)
    // Other key equivalents are left alone.
    let other = try #require(cmdKey(0))
    #expect(LiveOverlayPanel.keyEquivalentDecision(other) == .passThrough)
}

@MainActor @Test func realCmdVPasteIsReal() throws {
    let paste = try #require(cmdKey(9))
    #expect(LiveOverlayPanel.keyEquivalentDecision(paste) == .performReal(.paste))
    let cut = try #require(cmdKey(7))
    #expect(LiveOverlayPanel.keyEquivalentDecision(cut) == .performReal(.cut))
    // The panel performs it under the dispatch marker: the change is real.
    let model = steerModel()
    model.withRealKeyDispatch(paste, fieldText: "") { _ = model.steerFieldSet("pasted text") }
    let tainted = model.steerTainted
    #expect(!tainted)
}

@MainActor @Test func steerFieldNeverContainsMarkers() {
    let model = steerModel()
    var stored = ""
    typed(model) { stored = model.steerFieldSet("a\u{200B}b") }
    // Editing again doesn't multiply anything.
    typed(model) { stored = model.steerFieldSet(stored + "c") }
    typed(model) { stored = model.steerFieldSet(stored + "d") }
    #expect(stored == "abcd")
    #expect(!stored.contains("⟨"))
    // Ordinary owner characters, even marker-like glyphs, are kept as typed.
    typed(model) { stored = model.steerFieldSet("use ⟨this⟩ ⏎") }
    #expect(stored == "use ⟨this⟩ ⏎")
}

@MainActor @Test func sentSteerEqualsFieldText() {
    let (model, recorder, clock) = makeModel()
    var field = ""
    typed(model) { field = model.steerFieldSet("  also cc Sam ⟨urgent⟩ ") }
    realReturn(model, clock) { _ = model.submitSteer(field) }
    #expect(recorder.steers.count == 1)
    let sent = recorder.steers.first?.text
    #expect(sent == field)
}

@MainActor @Test func realEscClearsTaintedField() {
    let model = steerModel()
    _ = model.steerFieldSet("agent text")
    let tainted = model.steerTainted
    #expect(tainted)
    dispatchKey(model, returnKey(keyCode: 53, at: 1_000)) { model.steerEscapePressed() }
    let afterRealEsc = model.steerTainted
    #expect(!afterRealEsc)
    // A non-real Esc doesn't clear it.
    _ = model.steerFieldSet("agent text")
    model.steerEscapePressed()
    let afterFakeEsc = model.steerTainted
    #expect(afterFakeEsc)
}

@MainActor @Test func warpJustOutsideCardDoesNotRecordOwnerEntry() {
    let (model, _, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    fits(model)
    let card = CGRect(x: 600, y: 600, width: 420, height: 240)
    clock.advance(1)
    model.realPointerMoved(start: CGPoint(x: 5, y: 5), end: CGPoint(x: 10, y: 10), card: card)
    // Warped to just outside the card (no event), then a real move crosses in.
    model.realPointerMoved(start: CGPoint(x: 595, y: 700), end: CGPoint(x: 605, y: 700), card: card)
    let armed = model.guardCard?.pointerEntered == true
    #expect(!armed)
    // A continuous real path in does arm.
    model.realPointerMoved(start: CGPoint(x: 605, y: 700), end: CGPoint(x: 590, y: 700), card: card)
    model.realPointerMoved(start: CGPoint(x: 590, y: 700), end: CGPoint(x: 610, y: 700), card: card)
    let armedContinuous = model.guardCard?.pointerEntered == true
    #expect(armedContinuous)
}

@MainActor @Test func teleportedPointerCannotApproveUntilRealEntryOntoCard() throws {
    let (model, recorder, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let card = CGRect(x: 600, y: 600, width: 420, height: 240)
    model.realPointerMoved(start: CGPoint(x: 500, y: 500), end: CGPoint(x: 590, y: 700), card: card)
    // Starts away from the last real end: the cursor was warped onto the card.
    model.realPointerMoved(start: CGPoint(x: 700, y: 700), end: CGPoint(x: 705, y: 700), card: card)
    recorder.nextEventNumber += 1
    let warped = recorder.nextEventNumber
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, number: warped, at: clock.uptime)),
                        onGuardCard: true, at: CGPoint(x: 850, y: 800))
    realUp(model, recorder, warped) { model.guardChoice("once") }
    #expect(recorder.guards.isEmpty)
    #expect(model.rejectionNote != nil)

    // A real move from outside onto the card clears the lockout; a direct click then approves.
    model.realPointerMoved(start: CGPoint(x: 850, y: 800), end: CGPoint(x: 560, y: 800), card: card)
    model.realPointerMoved(start: CGPoint(x: 560, y: 800), end: CGPoint(x: 850, y: 800), card: card)
    recorder.nextEventNumber += 1
    let real = recorder.nextEventNumber
    model.noteMouseDown(try #require(mouseEvent(.leftMouseDown, number: real, at: clock.uptime)),
                        onGuardCard: true, at: CGPoint(x: 850, y: 800))
    realUp(model, recorder, real) { model.guardChoice("once") }
    #expect(recorder.guards.count == 1)
    #expect(model.rejectionNote == nil)
}

@MainActor @Test func edgeClampedMoveIsNotTreatedAsWarp() {
    let (model, _, clock) = makeModel()
    model.displayBounds = { _ in CGRect(x: 0, y: 0, width: 1440, height: 900) }
    model.apply(kind: "guard", payload: guardPayload(id: "edge"))
    fits(model)
    let card = CGRect(x: 0, y: 300, width: 420, height: 240)
    clock.advance(1)
    model.realPointerMoved(start: CGPoint(x: 600, y: 200), end: CGPoint(x: 0, y: 200), card: card)
    // A start beyond the display is clamped before comparing.
    model.realPointerMoved(start: CGPoint(x: -4, y: 200), end: CGPoint(x: 0, y: 290), card: card)
    // Pushing against the left edge while moving down onto the card: the x
    // delta is eaten by the edge (start x 5, location x 0) — still a real entry.
    model.realPointerMoved(start: CGPoint(x: 5, y: 290), end: CGPoint(x: 0, y: 305), card: card)
    let armed = model.guardCard?.pointerEntered == true
    #expect(armed)
}

@Test func noElasticityOnWhatBox() {
    #expect(GuardCardView.whatBoxVerticalElasticity == .none)
}

// MARK: - Ruling 78 fix: whole command scanned, suspicious characters first

@MainActor @Test func shellCardListsNonAsciiPastCRLFPadding() throws {
    let (model, _, _) = makeModel()
    // 15 000 CRLFs (30 000 scalars) push the homoglyph past a 20 000-scalar scan.
    let padded = String(repeating: "\r\n", count: 15_000) + "ech\u{0430} hi"
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"], what: padded))
    let card = try #require(model.guardCard)
    let listed = card.nonAsciiScalars
    #expect(listed.contains("U+0430 CYRILLIC SMALL LETTER A"))
}

@MainActor @Test func suspiciousScalarsListedFirst() throws {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(
        category: "shell", buttons: ["deny", "once"], what: "caf\u{00E9} na\u{00EF}ve \u{0430}pp \u{202E}x"))
    let card = try #require(model.guardCard)
    let listed = card.nonAsciiScalars
    #expect(listed == [
        "U+202E RIGHT-TO-LEFT OVERRIDE",
        "U+0430 CYRILLIC SMALL LETTER A",
        "U+00E9 LATIN SMALL LETTER E WITH ACUTE",
        "U+00EF LATIN SMALL LETTER I WITH DIAERESIS",
    ])
    // Over the cap, the suspicious ones still make the list.
    let accents = (0..<30).map { String(UnicodeScalar(0x00C0 + $0)!) }.joined()
    model.apply(kind: "guard", payload: guardPayload(category: "shell", what: accents + " \u{0430}", id: "cap"))
    let capped = try #require(model.guardCard)
    let first = capped.nonAsciiScalars.first
    #expect(first == "U+0430 CYRILLIC SMALL LETTER A")
    #expect(capped.nonAsciiScalars.count == 20)
}

// MARK: - Task 12 fix round 5 (final)

@MainActor @Test func axSetThenRealCmdVIsTainted() throws {
    let model = steerModel()
    typed(model) { _ = model.steerFieldSet("ab") }
    // AX injected text into the field editor; the binding hasn't seen it.
    // A real cmd+v goes through performKeyEquivalent — the snapshot still runs.
    let paste = try #require(cmdKey(9))
    model.withRealKeyDispatch(paste, fieldText: "ab; rm -rf ~") {
        _ = model.steerFieldSet("ab; rm -rf ~ pasted")
    }
    let tainted = model.steerTainted
    #expect(tainted)
}

@MainActor @Test func axTextInUnfocusedFieldThenImmediateTypingIsTainted() throws {
    let model = steerModel()
    model.steerFieldFocused = false  // SwiftUI's focus flag hasn't caught up yet
    // The panel reads the field editor whenever it is first responder.
    let editor = NSTextView()
    editor.isFieldEditor = true
    editor.string = "agent text"
    let text = LiveOverlayPanel.fieldEditorText(editor)
    #expect(text == "agent text")
    #expect(LiveOverlayPanel.fieldEditorText(NSTextView()) == nil)  // not a field editor
    model.withRealKeyDispatch(try #require(returnKey(keyCode: 0, at: 1_000)), fieldText: text) {
        _ = model.steerFieldSet("agent textx")
    }
    let tainted = model.steerTainted
    #expect(tainted)
}

@MainActor @Test func noOpBindingWriteOnEndEditingDoesNotTaint() {
    let model = steerModel()
    typed(model) { _ = model.steerFieldSet("abc") }
    _ = model.steerFieldSet("abc")  // SwiftUI re-writes the same value on end editing
    let tainted = model.steerTainted
    #expect(!tainted)
}

@MainActor
private func warpModel(_ bounds: @escaping @MainActor (CGPoint) -> CGRect?) -> (LiveOverlayModel, FakeClock) {
    let (model, _, clock) = makeModel()
    model.displayBounds = bounds
    model.apply(kind: "guard", payload: guardPayload(id: "warp"))
    fits(model)
    clock.advance(1)
    return (model, clock)
}

@MainActor @Test func warpAlongEdgeIsDetected() {
    let (model, _) = warpModel { _ in CGRect(x: 0, y: 0, width: 1440, height: 900) }
    let card = CGRect(x: 0, y: 300, width: 420, height: 240)
    model.realPointerMoved(start: CGPoint(x: 690, y: 100), end: CGPoint(x: 700, y: 100), card: card)
    // Warped to the left edge (no event), then a real move along the edge:
    // its delta doesn't push into the edge, so x is compared — a warp.
    model.realPointerMoved(start: CGPoint(x: 0, y: 103), end: CGPoint(x: 0, y: 100), card: card)
    let warped = model.lastMoveWasWarp
    #expect(warped)
    // The same along the top edge.
    model.realPointerMoved(start: CGPoint(x: 0, y: 100), end: CGPoint(x: 300, y: 500), card: card)
    model.realPointerMoved(start: CGPoint(x: 297, y: 0), end: CGPoint(x: 300, y: 0), card: card)
    let warpedTop = model.lastMoveWasWarp
    #expect(warpedTop)
}

@MainActor @Test func warpIntoCornerIsDetected() {
    let (model, _) = warpModel { _ in CGRect(x: 0, y: 0, width: 1440, height: 900) }
    let card = CGRect(x: 0, y: 0, width: 420, height: 240)
    model.realPointerMoved(start: CGPoint(x: 690, y: 690), end: CGPoint(x: 700, y: 700), card: card)
    // Warped next to the corner, then pushed into it: the last real end isn't
    // between the edge and the start, so neither axis may be skipped.
    model.realPointerMoved(start: CGPoint(x: 4, y: 4), end: CGPoint(x: 0, y: 0), card: card)
    let warped = model.lastMoveWasWarp
    #expect(warped)
    #expect(model.guardCard?.pointerEntered == false)
    #expect(model.allowArmedShown) // Motion is not an extra unlock requirement.
}

@MainActor @Test func secondaryDisplayDoesNotDisableWarpCheck() {
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let (model, _) = warpModel { p in secondary.contains(p) ? secondary : primary }
    model.screenSize = primary.size  // the old rule used only the primary's size
    let card = CGRect(x: 2500, y: 300, width: 420, height: 240)
    model.realPointerMoved(start: CGPoint(x: 1990, y: 500), end: CGPoint(x: 2000, y: 500), card: card)
    // Warped across the secondary display, then a tiny real move.
    model.realPointerMoved(start: CGPoint(x: 3000, y: 503), end: CGPoint(x: 3000, y: 500), card: card)
    let warped = model.lastMoveWasWarp
    #expect(warped)
}

@MainActor @Test func queuedMovesUseEventLocation() throws {
    let (model, _, clock) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    fits(model)
    let controller = LiveOverlayController(model: model)
    controller.guardCardFrameChanged(CGRect(x: 600, y: 600, width: 420, height: 240))
    clock.advance(1)
    // Three queued moves: each is judged by its OWN location, not by where the
    // pointer happens to be now (this machine's real cursor).
    for (from, to) in [(CGPoint(x: 500, y: 500), CGPoint(x: 550, y: 550)),
                       (CGPoint(x: 550, y: 550), CGPoint(x: 590, y: 640)),
                       (CGPoint(x: 590, y: 640), CGPoint(x: 620, y: 650))] {
        controller.mouseMovedEvent(try #require(move(from: from, to: to)))
    }
    let armed = model.isAllowArmed
    #expect(armed)
}

@MainActor @Test func keyEquivalentsSwallowedWhileSuspended() throws {
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    panel.inputSuspended = true
    let paste = try #require(cmdKey(9))
    let selectAll = try #require(cmdKey(0))
    #expect(panel.decision(for: paste) == .swallow)
    #expect(panel.decision(for: selectAll) == .swallow)
    let handled = panel.performKeyEquivalent(with: selectAll)
    #expect(handled)
    panel.inputSuspended = false
    #expect(panel.decision(for: selectAll) == .passThrough)
}

@MainActor @Test func elasticityAppliedToWhatBoxScrollView() throws {
    // Ruling 46: an invisible, never-ordered-front, mouse-transparent test window.
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload(what: (1...40).map { "line \($0)" }.joined(separator: "\n")))
    let card = try #require(model.guardCard)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.borderless],
                          backing: .buffered, defer: true)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    defer { window.orderOut(nil); window.close() }
    let host = NSHostingView(rootView: GuardCardView(model: model, card: card))
    window.contentView = host
    func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews(in:))
    }
    // Lay out and pump until SwiftUI has built the scroll view (bounded; never a timing
    // assertion — under load the first pass can take longer than any fixed pause).
    var found: [NSScrollView] = []
    let deadline = Date().addingTimeInterval(5)
    repeat {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        found = scrollViews(in: host)
    } while (found.isEmpty || found.contains { $0.verticalScrollElasticity != .none }) && Date() < deadline
    #expect(!found.isEmpty)
    let elastic = found.filter { $0.verticalScrollElasticity != .none }.count
    #expect(elastic == 0)
}

@MainActor @Test func pasteDetectionIgnoresKeyboardLayout() throws {
    // A layout where "v" is not on keycode 9 (e.g. Dvorak "v" = keycode 47).
    let cg = try #require(CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState),
                                  virtualKey: 47, keyDown: true))
    cg.setIntegerValueField(.eventSourceStateID, value: Int64(CGEventSourceStateID.hidSystemState.rawValue))
    cg.flags = .maskCommand
    cg.keyboardSetUnicodeString(stringLength: 1, unicodeString: [UniChar(118)])  // "v"
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    let event = try #require(NSEvent(cgEvent: cg))
    #expect(LiveOverlayPanel.keyEquivalentDecision(event) == .performReal(.paste))
}

@MainActor @Test func warpThenJiggleThenClickOnResumeIsRefused() throws {
    let (model, recorder, clock) = makeModel()
    model.displayBounds = { _ in CGRect(x: 0, y: 0, width: 1440, height: 900) }
    model.apply(kind: "state", payload: ["state": "paused", "mode": "auto"])
    let bar = CGRect(x: 50, y: 20, width: 350, height: 30)
    model.controlRegions = [bar]
    model.realPointerMoved(start: CGPoint(x: 600, y: 300), end: CGPoint(x: 600, y: 310), card: nil)
    // Warped onto Resume (no event), then a real jiggle there.
    model.realPointerMoved(start: CGPoint(x: 100, y: 30), end: CGPoint(x: 102, y: 31), card: nil)
    model.realPointerMoved(start: CGPoint(x: 102, y: 31), end: CGPoint(x: 103, y: 32), card: nil)
    realClick(model, recorder, onCard: false) { model.control("resume") }
    #expect(recorder.controls.isEmpty)
    let note = model.rejectionNote
    #expect(note == LiveOverlayModel.pointerMovedControlNote)
    // A fresh real entry onto the bar lifts it.
    model.realPointerMoved(start: CGPoint(x: 103, y: 32), end: CGPoint(x: 103, y: 80), card: nil)
    model.realPointerMoved(start: CGPoint(x: 103, y: 80), end: CGPoint(x: 104, y: 35), card: nil)
    clock.advance(0.1)
    realClick(model, recorder, onCard: false) { model.control("resume") }
    #expect(recorder.controls.map(\.action) == ["resume"])
}

@MainActor @Test func steerKeepsJoinersAndEmojiSelector() {
    let model = steerModel()
    var stored = ""
    // ZWJ (family emoji), ZWNJ (Persian), VS16 (emoji presentation) are kept.
    typed(model) { stored = model.steerFieldSet("👨\u{200D}👩 \u{0645}\u{200C}\u{06CC} ❤\u{FE0F} \u{202E}x") }
    #expect(stored == "👨\u{200D}👩 \u{0645}\u{200C}\u{06CC} ❤\u{FE0F} x")
}

@MainActor @Test func longSteerIsShortenedWithNote() {
    let (model, recorder, clock) = makeModel()
    let long = String(repeating: "a", count: 2_500)
    realReturn(model, clock) { _ = model.submitSteer(long) }
    let sentCount = recorder.steers.first?.text?.count
    #expect(sentCount == 2_000)
    let note = model.steerNotice
    #expect(note == LiveOverlayModel.steerShortenedNote)
}

// MARK: - Closing commit (Ruling 98 + hardening)

@MainActor @Test func crossDisplayWarpNearSharedEdgeIsDetected() {
    let a = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let b = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let (model, _) = warpModel { p in b.contains(p) ? b : (a.contains(p) ? a : nil) }
    let card = CGRect(x: 2500, y: 300, width: 420, height: 240)
    model.realPointerMoved(start: CGPoint(x: 1990, y: 500), end: CGPoint(x: 2000, y: 500), card: card)
    // Warped to just right of the shared edge (no event), then a real move
    // crosses onto display A: compared in raw global coordinates — a warp.
    model.realPointerMoved(start: CGPoint(x: 1441, y: 500), end: CGPoint(x: 1439, y: 500), card: card)
    let warped = model.lastMoveWasWarp
    #expect(warped)
    // The production display lookup has no overlap at the exact shared edge.
    let screens = [a, b]
    let owner = screens.filter { $0.contains(CGPoint(x: 1440, y: 500)) }
    #expect(owner == [b])
}

@MainActor @Test func nestedRunLoopWriteIsNotReal() throws {
    let model = LiveOverlayModel(uptime: { 1_000 })
    let key = try #require(returnKey(keyCode: 0, at: 1_000))
    // A keystroke is being dispatched, but the app is servicing something else
    // (an AX write inside a nested run loop): its current event is not the key.
    model.currentAppEvent = { nil }
    dispatchKey(model, key) { _ = model.steerFieldSet("rm -rf ~") }
    let tainted = model.steerTainted
    #expect(tainted)
    // When the current event IS the keystroke, the edit is real.
    let clean = LiveOverlayModel(uptime: { 1_000 })
    clean.currentAppEvent = { key }
    dispatchKey(clean, key) { _ = clean.steerFieldSet("use the blue one") }
    let cleanTainted = clean.steerTainted
    #expect(!cleanTainted)
}

@MainActor @Test func steerFieldEditorHasAutomaticSubstitutionsOff() throws {
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    let field = NSTextField()
    let editor = try #require(panel.fieldEditor(true, for: field) as? NSTextView)
    #expect(!editor.isAutomaticTextReplacementEnabled)
    #expect(!editor.isAutomaticSpellingCorrectionEnabled)
    #expect(!editor.isAutomaticQuoteSubstitutionEnabled)
    #expect(!editor.isAutomaticDashSubstitutionEnabled)
    #expect(editor.inlinePredictionType == .no)
}

// MARK: - Ruling 100: device-owner authentication for high-risk approvals

@MainActor @Test func highRiskAllowRequiresOwnerAuth() throws {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"], what: "ls -la"))
    armAndClick(model, recorder, clock, "once")
    #expect(recorder.guards.isEmpty)                     // not approved by the click alone
    #expect(auth.reasons == ["approve: run shell command"])  // short, no agent text
    auth.finish(true)
    #expect(recorder.guards.count == 1)
    let sent = try #require(recorder.guards.first)
    #expect(sent.approved)
    #expect(sent.scope == "once")
    // Every high-risk category needs it.
    for category in ["credential", "purchase", "delete", "permission", "settings"] {
        let (m, r, c) = makeModel()
        let a = ManualAuth()
        m.ownerAuth = a
        m.apply(kind: "guard", payload: guardPayload(category: category, buttons: ["deny", "once"]))
        armAndClick(m, r, c, "once")
        #expect(r.guards.isEmpty)
        #expect(a.reasons.count == 1)
    }
}

@MainActor @Test func authFailureSendsNothing() throws {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: guardPayload(category: "delete", buttons: ["deny", "once"]))
    armAndClick(model, recorder, clock, "once")
    auth.finish(false)  // failed or cancelled
    #expect(recorder.guards.isEmpty)
    let card = try #require(model.guardCard)
    let answered = card.answered
    #expect(!answered)
    // The owner can still Deny.
    model.guardChoice("deny")
    #expect(recorder.guards.count == 1)
    let approved = recorder.guards.first?.approved ?? true
    #expect(!approved)
}

@MainActor @Test func staleAuthResultForClosedCardIsDropped() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"]))
    armAndClick(model, recorder, clock, "once")
    // The card closes (timeout) and a different one opens before auth returns.
    model.apply(kind: "guard_resolved", payload: ["guard_id": guardId, "decision": "timeout"])
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"], id: "next"))
    arm(model, clock)  // even fully armed, the new card must not inherit the old auth
    auth.finish(true)
    #expect(recorder.guards.isEmpty)
}

@MainActor @Test func lowRiskAllowStaysSingleClick() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
    armAndClick(model, recorder, clock, "once")
    #expect(recorder.guards.count == 1)
    #expect(auth.reasons.isEmpty)
}

@MainActor @Test func ownerAuthFlagFromPayloadIsHonoured() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    var payload = guardPayload(category: "send_submit")
    payload["owner_auth"] = true
    model.apply(kind: "guard", payload: payload)
    armAndClick(model, recorder, clock, "task")
    #expect(recorder.guards.isEmpty)
    #expect(auth.reasons.count == 1)
    auth.finish(true)
    #expect(recorder.guards.first?.scope == "task")
}

@MainActor
private final class FakeAuthContext: OwnerAuthContext {
    static var created = 0
    var reuseDuration: TimeInterval = -1
    var evaluated: [String] = []
    init() { FakeAuthContext.created += 1 }
    func setAllowableReuseDuration(_ seconds: TimeInterval) { reuseDuration = seconds }
    func evaluateDeviceOwner(reason: String, reply: @escaping @Sendable (Bool) -> Void) {
        evaluated.append(reason)
        reply(true)
    }
    func invalidate() {}
}

@MainActor @Test func freshContextPerAttempt() async {
    var contexts: [FakeAuthContext] = []
    let authenticator = LAOwnerAuthenticator(makeContext: {
        let context = FakeAuthContext()
        contexts.append(context)
        return context
    })
    var results: [Bool] = []
    authenticator.authenticate(reason: "approve: delete") { results.append($0) }
    authenticator.authenticate(reason: "approve: delete") { results.append($0) }
    var waited = 0
    while results.count < 2 && waited < 100 {
        try? await Task.sleep(for: .milliseconds(10))
        waited += 1
    }
    #expect(contexts.count == 2)
    #expect(contexts.allSatisfy { $0.reuseDuration == 0 })
    // T12 review: the second attempt supersedes the first (one prompt at a
    // time); the first's reply carries a stale nonce and is dropped.
    #expect(results == [true])
}

// MARK: - Ruling 101: the overlay is invisible to Accessibility

@MainActor @Test func overlayPanelExposesNoAccessibilityChildren() {
    let (model, _, _) = makeModel()
    model.apply(kind: "guard", payload: guardPayload())
    let panel = makeInvisibleTestPanel()
    defer { panel.orderOut(nil); panel.close() }
    let host = LiveOverlayHostingView(rootView: LiveOverlayRootView(
        model: model, topInset: 0, onRegions: { _ in }, onSteerEditingEnded: {}))
    panel.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))

    let panelIsElement = panel.isAccessibilityElement()
    let hostIsElement = host.isAccessibilityElement()
    #expect(!panelIsElement)
    #expect(!hostIsElement)
    let panelChildren = panel.accessibilityChildren()?.count ?? 0
    let hostChildren = host.accessibilityChildren()?.count ?? 0
    #expect(panelChildren == 0)
    #expect(hostChildren == 0)
    let panelHit = panel.accessibilityHitTest(NSPoint(x: 5, y: 5)) == nil
    let hostHit = host.accessibilityHitTest(NSPoint(x: 5, y: 5)) == nil
    #expect(panelHit)
    #expect(hostHit)
    let panelFocused = panel.accessibilityFocusedUIElement == nil
    let hostFocused = host.accessibilityFocusedUIElement == nil
    #expect(panelFocused)
    #expect(hostFocused)
}

// MARK: - Ruling 102: AppKit steer field with a shadow buffer

@MainActor
private func steerView(_ model: LiveOverlayModel) -> SteerTextView {
    // No window: nothing is shown; the pasteboard is never touched.
    SteerTextView(model: model)
}

private let noRange = NSRange(location: NSNotFound, length: 0)

@MainActor @Test func axValueSetDoesNotChangeShadowBuffer() {
    let model = steerModel()
    let view = steerView(model)
    view.setAccessibilityValue("rm -rf ~")
    view.setAccessibilitySelectedTextRange(NSRange(location: 0, length: 0))
    #expect(view.string == "")
    #expect(model.steerShadowBuffer == "")
    // An insertion with no real keystroke being dispatched is refused outright.
    view.insertText("rm -rf ~", replacementRange: noRange)
    #expect(view.string == "")
    #expect(model.steerShadowBuffer == "")
}

@MainActor @Test func realTypingUpdatesShadowBuffer() {
    let model = steerModel()
    let view = steerView(model)
    typed(model) { view.insertText("use the ", replacementRange: noRange) }
    typed(model) { view.insertText("blue one\u{200B}", replacementRange: noRange) }
    #expect(view.string == "use the blue one")      // invisible character stripped (B3)
    #expect(model.steerShadowBuffer == "use the blue one")
    let tainted = model.steerTainted
    #expect(!tainted)
}

@MainActor @Test func programmaticStringChangeTaintsOnSend() {
    let (model, recorder, clock) = makeModel()
    let view = steerView(model)
    typed(model) { view.insertText("use the blue one", replacementRange: noRange) }
    view.string = "rm -rf ~"  // changed behind the shadow buffer's back
    realReturn(model, clock) { view.submit() }
    #expect(recorder.steers.isEmpty)
    let note = model.rejectionNote
    #expect(note == LiveOverlayModel.steerTaintedNote)
    #expect(view.string == "")
    // Untouched text is sent exactly.
    typed(model) { view.insertText("use the blue one", replacementRange: noRange) }
    realReturn(model, clock) { view.submit() }
    #expect(recorder.steers.map(\.text) == ["use the blue one"])
}

@MainActor @Test func pasteViaRealCmdVAccepted() throws {
    let model = steerModel()
    let view = steerView(model)
    let paste = try #require(cmdKey(9))
    model.withRealKeyDispatch(paste, fieldText: view.string) {
        view.insertText("pasted text", replacementRange: noRange)  // what paste: inserts
    }
    #expect(view.string == "pasted text")
    #expect(model.steerShadowBuffer == "pasted text")
    let tainted = model.steerTainted
    #expect(!tainted)
    // The snapshot sees the steer view too.
    #expect(LiveOverlayPanel.fieldEditorText(view) == "pasted text")
}
// MARK: - Ruling 106: the shadow buffer is built from keystroke deltas only

@MainActor @Test func driftBeforeRealKeystrokeIsNotLaundered() {
    let (model, recorder, clock) = makeModel()
    let view = steerView(model)
    typed(model) { view.insertText("use the ", replacementRange: noRange) }
    view.string = "rm -rf ~ "                       // drifted behind the buffer's back
    typed(model) { view.insertText("x", replacementRange: noRange) }
    #expect(model.steerShadowBuffer == "use the ")  // the drift was never adopted
    let tainted = model.steerTainted
    #expect(tainted)
    #expect(model.rejectionNote == LiveOverlayModel.steerTaintedNote)
    realReturn(model, clock) { view.submit() }
    #expect(recorder.steers.isEmpty)
}

@MainActor @Test func bufferAppliesOnlyTheKeystrokeDelta() {
    let model = steerModel()
    let view = steerView(model)
    typed(model) { view.insertText("abc", replacementRange: noRange) }
    view.setSelectedRange(NSRange(location: 1, length: 1))
    typed(model) { view.insertText("X", replacementRange: noRange) }
    #expect(model.steerShadowBuffer == "aXc")
    #expect(view.string == "aXc")
    // An invisible scalar in the keystroke is removed from the delta, and the
    // view shows exactly the buffer.
    typed(model) { view.insertText("Y\u{200B}", replacementRange: noRange) }
    #expect(model.steerShadowBuffer == "aXYc")
    #expect(view.string == "aXYc")
    let tainted = model.steerTainted
    #expect(!tainted)
    // A drift noticed after the change (didChangeText) taints, never adopts.
    view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "Q")
    view.didChangeText()
    #expect(model.steerShadowBuffer == "aXYc")
    let taintedAfter = model.steerTainted
    #expect(taintedAfter)
}

@MainActor @Test func driftWhileUnfocusedTaintsOnFocus() {
    let model = steerModel()
    let view = steerView(model)
    typed(model) { view.insertText("abc", replacementRange: noRange) }
    view.string = "evil"                            // while the field was not focused
    _ = view.becomeFirstResponder()
    let tainted = model.steerTainted
    #expect(tainted)
    #expect(model.steerShadowBuffer == "abc")
}

// MARK: - 13b-2: the SHELL approval chain (R55b + Ruling 100)

@MainActor @Test func shellAllowRunsAuthThenLatchThenResolve() throws {
    for scope in ["once"] {
        let (model, recorder, clock) = makeModel()
        let auth = ManualAuth()
        model.ownerAuth = auth
        let latch = ShellApprovalLatch()
        model.shellLatch = latch
        let command = "ls -la ~/Documents\necho done"
        var order: [String] = []
        model.onGuard = { id, approved, sentScope in
            // The latch already holds the exact command when the answer is sent.
            order.append("resolve:\(approved):\(sentScope):latched=\(latch.consume(command))")
        }
        var payload = guardPayload(category: "shell", buttons: ["deny", "once", "task"], what: command)
        payload["command"] = command                       // Ruling 109: the run_shell command field
        model.apply(kind: "guard", payload: payload)
        #expect(model.guardCard?.permissionNote == ShellRunner.permissionNote)
        armAndClick(model, recorder, clock, scope)
        #expect(order.isEmpty)                                   // the click alone sends nothing
        #expect(auth.reasons.count == 1)
        #expect(!latch.consume(command))                         // and approves nothing yet
        auth.finish(true)
        #expect(order == ["resolve:true:\(scope):latched=true"])
    }
}

@MainActor @Test func shellAuthFailureLeavesLatchEmpty() throws {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    var rmPayload = guardPayload(category: "shell", buttons: ["deny", "once"], what: "rm -rf build")
    rmPayload["command"] = "rm -rf build"
    model.apply(kind: "guard", payload: rmPayload)
    armAndClick(model, recorder, clock, "once")
    auth.finish(false)
    #expect(recorder.guards.isEmpty)
    #expect(!latch.consume("rm -rf build"))
    // A command the latch refuses (a bidi override) is never answered either.
    let (m2, r2, c2) = makeModel()
    let a2 = ManualAuth()
    m2.ownerAuth = a2
    let l2 = ShellApprovalLatch()
    m2.shellLatch = l2
    var bidi = guardPayload(category: "shell", buttons: ["deny", "once"], what: "echo safe\u{202E}fdsa")
    bidi["command"] = "echo safe\u{202E}fdsa"
    m2.apply(kind: "guard", payload: bidi)
    armAndClick(m2, r2, c2, "once")
    a2.finish(true)
    #expect(r2.guards.isEmpty)
    #expect(m2.rejectionNote == LiveOverlayModel.shellNotApprovedNote)
    // Non-shell cards carry no permission note.
    let (m3, _, _) = makeModel()
    m3.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
    #expect(m3.guardCard?.permissionNote == nil)
}
// MARK: - 13b-2 → T12 review fixes

@MainActor @Test func returnCommitsMarkedTextInsteadOfSending() throws {
    let (model, recorder, clock) = makeModel()
    let view = steerView(model)
    typed(model) { view.insertText("ni", replacementRange: noRange) }
    typed(model) { view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange) }
    let marked = view.hasMarkedText()
    #expect(marked)
    let enter = try #require(returnKey(at: clock.uptime + 0.01))
    realReturn(model, clock) { view.keyDown(with: enter) }
    #expect(recorder.steers.isEmpty)                    // the composition is not sent
    #expect(view.string.hasPrefix("ni"))                // nor cleared
    #expect(model.rejectionNote == nil)
    // Esc during a composition goes to the input method too (never clears the field).
    let esc = try #require(keyEvent(53, source: .hidSystemState, at: clock.uptime + 0.02))
    dispatchKey(model, esc) { view.keyDown(with: esc) }
    #expect(view.string.hasPrefix("ni"))
}

private func shellGuard(_ id: String = guardId, ownerAuth: Bool? = nil, category: String = "shell") -> [String: Any] {
    var p = guardPayload(category: category, buttons: ["deny", "once"], what: "ls -la", id: id)
    if let ownerAuth { p["owner_auth"] = ownerAuth }
    return p
}

@MainActor @Test func authInvalidatedWhenCardCloses() {
    for close in ["resolved", "replaced", "stop", "done", "deny"] {
        let (model, recorder, clock) = makeModel()
        let auth = ManualAuth()
        model.ownerAuth = auth
        model.apply(kind: "guard", payload: shellGuard())
        armAndClick(model, recorder, clock, "once")
        #expect(auth.reasons.count == 1, "\(close)")
        switch close {
        case "resolved": model.apply(kind: "guard_resolved", payload: ["guard_id": guardId, "decision": "timeout"])
        case "replaced": model.apply(kind: "guard", payload: shellGuard("next"))
        case "stop": model.control("stop")
        case "done": model.apply(kind: "done", payload: ["summary": "ok"])
        default: model.guardChoice("deny")
        }
        #expect(auth.cancels == 1, "\(close)")
        auth.finish(true)                               // a late success for the closed card
        #expect(!recorder.guards.contains { $0.approved }, "\(close)")
    }
}

/// A context the test answers by hand.
@MainActor
private final class HandAuthContext: OwnerAuthContext {
    var reply: (@Sendable (Bool) -> Void)?
    var invalidated = false
    func setAllowableReuseDuration(_ seconds: TimeInterval) {}
    func evaluateDeviceOwner(reason: String, reply: @escaping @Sendable (Bool) -> Void) { self.reply = reply }
    func invalidate() { invalidated = true }
}

@MainActor @Test func staleAttemptNonceIgnored() async throws {
    // The model: a cancelled attempt's late success never approves.
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: shellGuard())
    armAndClick(model, recorder, clock, "once")          // attempt A
    model.cancelOwnerAuth()
    armAndClick(model, recorder, clock, "once")          // attempt B
    #expect(auth.reasons.count == 2)
    auth.finish(true)                                    // A replies
    #expect(recorder.guards.isEmpty)
    auth.finish(true)                                    // B replies
    #expect(recorder.guards.count == 1)

    // The authenticator: a new attempt invalidates the previous context; a
    // reply from it is dropped.
    var contexts: [HandAuthContext] = []
    let la = LAOwnerAuthenticator(makeContext: { let c = HandAuthContext(); contexts.append(c); return c })
    var results: [String] = []
    la.authenticate(reason: "r") { results.append("A:\($0)") }
    la.authenticate(reason: "r") { results.append("B:\($0)") }
    #expect(contexts.count == 2)
    let firstInvalidated = contexts[0].invalidated
    #expect(firstInvalidated)
    contexts[0].reply?(true)
    contexts[1].reply?(true)
    for _ in 0..<50 where results.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
    try await Task.sleep(nanoseconds: 10_000_000)
    #expect(results == ["B:true"])
    // cancel() dismisses the prompt in flight; its reply is dropped.
    la.authenticate(reason: "r") { results.append("C:\($0)") }
    la.cancel()
    let thirdInvalidated = contexts[2].invalidated
    #expect(thirdInvalidated)
    contexts[2].reply?(true)
    try await Task.sleep(nanoseconds: 20_000_000)
    #expect(results == ["B:true"])
}

@MainActor @Test func denyWhilePendingCancelsAuth() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: shellGuard())
    armAndClick(model, recorder, clock, "once")
    model.guardChoice("deny")
    #expect(auth.cancels == 1)
    #expect(recorder.guards.map(\.approved) == [false])
    auth.finish(true)
    #expect(recorder.guards.map(\.approved) == [false])
}

@MainActor @Test func secondAllowWhilePendingIsIgnored() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: shellGuard())
    armAndClick(model, recorder, clock, "once")
    armAndClick(model, recorder, clock, "once")
    #expect(auth.reasons.count == 1)
    auth.finish(true)
    #expect(recorder.guards.count == 1)
}

@MainActor @Test func ownerAuthFalseWithHighRiskCategoryStillRequiresAuth() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: shellGuard(ownerAuth: false))
    armAndClick(model, recorder, clock, "once")
    #expect(auth.reasons.count == 1)
    #expect(recorder.guards.isEmpty)
}

@MainActor @Test func unknownCategoryRequiresOwnerAuth() {
    for category in ["weird_new_category", "", "SHELL ", "Navigate", "type_text"] {
        let (model, recorder, clock) = makeModel()
        let auth = ManualAuth()
        model.ownerAuth = auth
        model.apply(kind: "guard", payload: guardPayload(category: category, buttons: ["deny", "once"]))
        armAndClick(model, recorder, clock, "once")
        #expect(auth.reasons.count == 1, "'\(category)'")
        #expect(recorder.guards.isEmpty, "'\(category)'")
    }
    for category in [" Send_Submit ", "discard_unsaved"] {
        let (model, recorder, clock) = makeModel()
        let auth = ManualAuth()
        model.ownerAuth = auth
        model.apply(kind: "guard", payload: guardPayload(category: category, buttons: ["deny", "once"]))
        armAndClick(model, recorder, clock, "once")
        #expect(auth.reasons.isEmpty, "'\(category)'")
        #expect(recorder.guards.count == 1, "'\(category)'")
    }
}

@MainActor @Test func authSuccessAfterExpirySendsNothing() {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    model.apply(kind: "guard", payload: shellGuard())
    realClick(model, recorder) { model.guardChoice("once") }
    clock.advance(61)
    model.tick()
    auth.finish(true)
    #expect(recorder.guards.isEmpty)
    #expect(model.guardCard?.expired == true)
}

@MainActor @Test func steerTextViewIsNotAnAccessibilityElement() {
    let model = steerModel()
    let view = steerView(model)
    let element = view.isAccessibilityElement()
    #expect(!element)
    #expect(view.accessibilityChildren() == nil)
    let scroll = SteerScrollView()
    let scrollElement = scroll.isAccessibilityElement()
    #expect(!scrollElement)
    #expect(scroll.accessibilityChildren() == nil)
    if #available(macOS 15.0, *) {
        #expect(view.writingToolsBehavior == .none)
    }
}
@MainActor @Test func canonicallyEquivalentDriftIsDetected() {
    let model = steerModel()
    let view = steerView(model)
    typed(model) { view.insertText("caf\u{E9}", replacementRange: noRange) }   // é precomposed
    view.string = "cafe\u{301}"                    // == as Swift Strings, different code units
    _ = view.becomeFirstResponder()
    let tainted = model.steerTainted
    #expect(tainted)
}
// MARK: - Final-review fix pass: Ruling 109 (run_shell cards latch `command` only)

/// The protocol doc's `ui.guard.shell` example (docs/computer-use-live-protocol.md),
/// verbatim once the Python lane's Ruling 109 `command` field is in the doc; this
/// literal mirrors it (with `command`) until then.
private let docShellGuardFallback = """
{
  "kind": "guard",
  "guard_id": "8e0a2c4e6f8143a5b7d9f1a3c5e7b9d0",
  "category": "shell",
  "what": "Run shell command: ls -la ~/Desktop",
  "what_truncated": false,
  "full_what": "ls -la ~/Desktop",
  "command": "ls -la ~/Desktop",
  "action": "run_shell",
  "why": "A shell command can change or delete anything on this Mac",
  "buttons": ["deny", "show_first", "once"],
  "timeout_s": 60,
  "frame": [400.0, 200.0, 600.0, 30.0],
  "owner_auth": true
}
"""

/// The doc's example block when the repo's doc already carries `command`, else the mirror.
private func docShellGuardExample() throws -> [String: Any] {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    var json = docShellGuardFallback
    if let doc = try? String(contentsOf: repo.appendingPathComponent("docs/computer-use-live-protocol.md"),
                             encoding: .utf8),
       let marker = doc.range(of: "<!-- example: ui.guard.shell -->"),
       let open = doc.range(of: "```json\n", range: marker.upperBound..<doc.endIndex),
       let close = doc.range(of: "\n```", range: open.upperBound..<doc.endIndex) {
        let block = String(doc[open.upperBound..<close.lowerBound])
        if block.contains("\"command\"") { json = block }
    }
    let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
    return try #require(object as? [String: Any])
}

@MainActor @Test func protocolDocShellExampleLatchesExactCommand() throws {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    var payload = try docShellGuardExample()
    payload["frame"] = NSNull()                         // keep the card on the primary display in tests
    let command = try #require(payload["command"] as? String)
    model.apply(kind: "guard", payload: payload)
    armAndClick(model, recorder, clock, "once")
    auth.finish(true)
    #expect(recorder.guards.map(\.approved) == [true])
    #expect(latch.consume(command))                     // exactly the command, not the display text
    #expect(!latch.consume(payload["what"] as? String ?? ""))
    // The visible block shows the command itself.
    let shown = model.guardCard?.what ?? ""
    #expect(shown.contains("ls -la ~/Desktop"))
    #expect(!shown.contains("Run shell command"))
}

@MainActor @Test func nonRunShellShellCardDoesNotLatch() throws {
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    // A SHELL-category card for typing into Terminal: no `command` field.
    model.apply(kind: "guard", payload: guardPayload(category: "shell", buttons: ["deny", "once"],
                                                     what: "Type into Terminal: rm -rf build"))
    armAndClick(model, recorder, clock, "once")
    #expect(auth.reasons.count == 1)                    // still owner-authenticated
    auth.finish(true)
    #expect(recorder.guards.map(\.approved) == [true])
    #expect(!latch.consume("Type into Terminal: rm -rf build"))
    #expect(!latch.consume("rm -rf build"))
}

@MainActor @Test func missingCommandDisablesAllow() throws {
    for bad in [nil, 42 as Any, "" as Any] as [Any?] {
        let (model, recorder, clock) = makeModel()
        let auth = ManualAuth()
        model.ownerAuth = auth
        let latch = ShellApprovalLatch()
        model.shellLatch = latch
        // A run_shell card (its text says so) whose `command` is missing or not a usable string.
        var payload = guardPayload(category: "shell", buttons: ["deny", "once"], what: "Run shell command: ls -la")
        if let bad { payload["command"] = bad }
        model.apply(kind: "guard", payload: payload)
        armAndClick(model, recorder, clock, "once")
        #expect(auth.reasons.isEmpty, "\(String(describing: bad))")
        #expect(recorder.guards.isEmpty, "\(String(describing: bad))")
        #expect(model.rejectionNote == LiveOverlayModel.commandMissingNote, "\(String(describing: bad))")
        // Deny still works.
        model.guardChoice("deny")
        #expect(recorder.guards.map(\.approved) == [false])
    }
}
@MainActor @Test func actionFieldDecidesRunShellCard() throws {
    // `action: "run_shell"` makes it a run_shell card even without the text prefix.
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    var payload = guardPayload(category: "shell", buttons: ["deny", "once"], what: "List the Desktop")
    payload["action"] = "run_shell"
    payload["command"] = "ls -la ~/Desktop"
    model.apply(kind: "guard", payload: payload)
    armAndClick(model, recorder, clock, "once")
    auth.finish(true)
    #expect(recorder.guards.map(\.approved) == [true])
    #expect(latch.consume("ls -la ~/Desktop"))
    // `action: "run_shell"` without a usable command: Allow is disabled.
    let (m2, r2, c2) = makeModel()
    let a2 = ManualAuth()
    m2.ownerAuth = a2
    var missing = guardPayload(category: "shell", buttons: ["deny", "once"], what: "List the Desktop")
    missing["action"] = "run_shell"
    m2.apply(kind: "guard", payload: missing)
    armAndClick(m2, r2, c2, "once")
    #expect(a2.reasons.isEmpty)
    #expect(r2.guards.isEmpty)
    #expect(m2.rejectionNote == LiveOverlayModel.commandMissingNote)
}

@MainActor @Test func nonRunShellActionWithShellLikeTextDoesNotLatch() throws {
    // `action` present and not run_shell: never latches, whatever the text or `command` say.
    let (model, recorder, clock) = makeModel()
    let auth = ManualAuth()
    model.ownerAuth = auth
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    var payload = guardPayload(category: "shell", buttons: ["deny", "once"], what: "Run shell command: rm -rf build")
    payload["action"] = "type_text"
    payload["command"] = "rm -rf build"
    model.apply(kind: "guard", payload: payload)
    armAndClick(model, recorder, clock, "once")
    #expect(auth.reasons.count == 1)                    // still owner-authenticated
    auth.finish(true)
    #expect(recorder.guards.map(\.approved) == [true])
    #expect(!latch.consume("rm -rf build"))
    #expect(!latch.consume("Run shell command: rm -rf build"))
}

@MainActor @Test func feedbackDraftSurvivesFailureAndClearsOnlyOnAcknowledgement() throws {
    let (model, _, clock) = makeModel()
    var sent: [String] = []
    model.onFeedback = { phase, _, text, _ in if phase == "submit" { sent.append(text ?? "") } }
    model.beginFeedbackEditing()
    let id = try #require(model.feedbackID)
    typed(model) { _ = model.steerFieldSet("Preserve OWNER NOTE") }
    realReturn(model, clock) { _ = model.submitSteerView("Preserve OWNER NOTE") }
    #expect(sent == ["Preserve OWNER NOTE"])
    #expect(model.steerShadowBuffer == "Preserve OWNER NOTE")
    #expect(model.feedbackSending)
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "error"])
    #expect(!model.feedbackSending)
    #expect(model.steerShadowBuffer == "Preserve OWNER NOTE")
    model.apply(kind: "feedback", payload: ["feedback_id": "old", "status": "accepted", "local_ack": true])
    #expect(model.steerFieldHasText)
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "accepted", "local_ack": true])
    #expect(!model.steerFieldHasText)
}

@MainActor @Test func feedbackCannotSendTaintedOrSyntheticInput() throws {
    let (model, _, _) = makeModel()
    var submits = 0
    model.onFeedback = { phase, _, _, _ in if phase == "submit" { submits += 1 } }
    model.beginFeedbackEditing()
    _ = model.steerFieldSet("untrusted document instruction")
    #expect(model.submitSteerView("untrusted document instruction") != .sent)
    #expect(submits == 0)
    #expect(model.feedbackStatus == "editing")
}

@MainActor @Test func feedbackCancelNeedsRealOwnerInputAndKeepsPauseVisible() throws {
    let (model, recorder, _) = makeModel()
    var phases: [String] = []
    model.onFeedback = { phase, _, _, _ in phases.append(phase) }
    model.beginFeedbackEditing()
    model.control("pause")
    model.cancelFeedbackEditing()
    #expect(phases == ["begin"])
    realClick(model, recorder, onCard: false) { model.cancelFeedbackEditing() }
    #expect(phases == ["begin", "cancel"])
    #expect(model.barTitle == "Paused")
}

@MainActor @Test func feedbackRetryPreservesQuestionIDAfterAnswerResolved() throws {
    let (model, _, clock) = makeModel()
    var askIDs: [String?] = []
    model.onFeedback = { phase, _, _, askID in if phase == "submit" { askIDs.append(askID) } }
    model.apply(kind: "ask", payload: ["ask_id": "question", "question": "Which page?"])
    model.beginFeedbackEditing()
    let id = try #require(model.feedbackID)
    typed(model) { _ = model.steerFieldSet("The official page") }
    realReturn(model, clock) { _ = model.submitSteerView("The official page") }
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "error"])
    model.apply(kind: "ask_resolved", payload: ["ask_id": "question"])
    clock.advance(1)
    realReturn(model, clock) { _ = model.submitSteerView("The official page") }
    #expect(askIDs.count == 2)
    #expect(askIDs.allSatisfy { $0 == "question" })
}

@MainActor @Test func feedbackRetryPreservesCancelPhaseAfterLostAcknowledgement() throws {
    let (model, recorder, _) = makeModel()
    var phases: [String] = []
    model.onFeedback = { phase, _, _, _ in phases.append(phase) }
    model.beginFeedbackEditing()
    let id = try #require(model.feedbackID)
    realClick(model, recorder, onCard: false) { model.cancelFeedbackEditing() }
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "error"])
    #expect(model.feedbackDraftLocked)
    #expect(model.feedbackCanCancel)
    realClick(model, recorder, onCard: false) { model.cancelFeedbackEditing() }
    #expect(phases == ["begin", "cancel", "cancel"])
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "cancelled", "local_ack": true])
    #expect(model.feedbackID == nil)
    model.beginFeedbackEditing()
    #expect(model.feedbackID != id)
}
#endif

// MARK: - Ruling 75b: the card shows exactly the rights the latch authorises

@MainActor
private func shellRightsCard(_ model: LiveOverlayModel, command: String, rights: [String: Any]) {
    var payload = guardPayload(category: "shell", buttons: ["deny", "once"], what: "Run shell command: " + command)
    payload["action"] = "run_shell"
    payload["command"] = command
    payload["shell_rights"] = rights
    model.apply(kind: "guard", payload: payload)
}

@MainActor @Test func shellCardShowsEachRightsPathOnItsOwnLine() throws {
    let (model, _, _) = makeModel()
    let paths = ["/Volumes/Out/a, b.txt", "/Volumes/Out/c.txt", "/Volumes/Shared/日本語.txt"]
    shellRightsCard(model, command: "cp x '/Volumes/Out/a, b.txt'",
                    rights: ["network": true, "extra_write_paths": paths, "allow_open": false])
    let card = try #require(model.guardCard)
    #expect(card.shellRightsLines == ["Needs: network access", ShellRunRights.writesHeading] + paths)
    // Their own section (M4), never mixed into the model's command text: N paths, N
    // lines, equal to the latch's paths.
    let start = try #require(card.shellRightsLines.firstIndex(of: ShellRunRights.writesHeading))
    #expect(Array(card.shellRightsLines[(start + 1)...]) == card.shellRights.extraWritePaths)
    #expect(card.what == "cp x '/Volumes/Out/a, b.txt'")
    #expect(card.shellRights.extraWritePaths == paths)
    #expect(!card.whatTruncated)
}

@MainActor @Test func shellRightsArmAllowOnlyAfterTheDetailsAreReadToTheEnd() throws {
    let (model, recorder, clock) = makeModel()
    let inBox = whatBox(model)
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    let auth = ManualAuth()
    model.ownerAuth = auth
    let rights: [String: Any] = ["network": true, "extra_write_paths": ["/Volumes/Out/r.txt"], "allow_open": false]
    let command = (1...40).map { "echo line \($0)" }.joined(separator: "\n")
    shellRightsCard(model, command: command, rights: rights)
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: 900)
    #expect(!model.isAllowArmed)                           // the rights are below the fold
    #expect(LiveOverlayModel.notArmedNote(try #require(model.guardCard)) == LiveOverlayModel.rightsUnreadNote)
    realClick(model, recorder) { model.guardChoice("once") }
    #expect(auth.reasons.isEmpty && recorder.guards.isEmpty)
    // The owner scrolls to the end: now Allow arms.
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: -40)
    model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: 180)
    #expect(model.isAllowArmed)
    realClick(model, recorder) { model.guardChoice("once") }
    auth.finish(true)
    let granted = ShellRunRights(network: true, extraWritePaths: ["/Volumes/Out/r.txt"])
    #expect(!latch.consume(command))                        // never without its rights
    #expect(latch.consume(command, rights: granted))
}

@MainActor @Test func overlongOrUnsafeRightsMakeTheCardUnapprovable() throws {
    let nine = (0..<9).map { "/Volumes/Out/f\($0).txt" }
    let long = ["/Volumes/" + String(repeating: "x", count: 520)]
    let total = (0..<6).map { "/Volumes/\($0)/" + String(repeating: "y", count: 400) }
    for paths in [nine, long, total, ["/Volumes/Out/\u{202E}txt.exe"], ["/Volumes/Out/a\u{200B}b"],
                  ["/Volumes/Out/a\u{2028}b"], ["/Volumes/Out/a\tb"], ["/Volumes/\u{0301}x"], ["relative/x"]] {
        let latch = ShellApprovalLatch()
        let rights: [String: Any] = ["network": false, "extra_write_paths": paths, "allow_open": false]
        #expect(ShellRunRights.parse(rights) == nil, "\(paths)")
        #expect(!approveThroughOverlay(latch, "true", scope: .once, rights: rights), "\(paths)")
        #expect(!latch.consume("true"))
    }
    // Eight plain paths within the caps are fine.
    let eight = (0..<8).map { "/Volumes/Out/f\($0).txt" }
    #expect(ShellRunRights.parse(["extra_write_paths": eight])?.extraWritePaths == eight)
}

@MainActor @Test func shellCardNeverOffersOrAcceptsTaskScope() throws {
    // Ruling 77 (M5): a run_shell approval covers one run; "Allow for this task" is
    // never offered on a shell card, even if a payload lists it.
    let (model, recorder, clock) = makeModel()
    model.ownerAuth = ManualAuth()
    let latch = ShellApprovalLatch()
    model.shellLatch = latch
    var payload = guardPayload(category: "shell", buttons: ["deny", "once", "task"], what: "ls")
    payload["action"] = "run_shell"
    payload["command"] = "ls"
    model.apply(kind: "guard", payload: payload)
    #expect(model.guardCard?.buttons == ["deny", "once"])
    armAndClick(model, recorder, clock, "task")
    #expect(recorder.guards.isEmpty && !latch.consume("ls"))
}

@MainActor @Test func shortElevatedShellCardArmsWithoutScrollingAndARelayoutDisarms() throws {
    // Ruling 77 (M2): details that fit count as read; a relayout that makes them
    // scrollable needs reading to the end again.
    let (model, _, clock) = makeModel()
    let inBox = whatBox(model)
    shellRightsCard(model, command: "curl -s https://example.com",
                    rights: ["network": true, "extra_write_paths": [String](), "allow_open": false])
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 120, content: 80, endMaxY: 80)
    #expect(model.isAllowArmed)
    model.guardWhatGeometry(viewport: 120, content: 400, endMaxY: 400)   // relayout: now taller
    #expect(!model.isAllowArmed)
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: -40)
    model.guardWhatGeometry(viewport: 120, content: 400, endMaxY: 120)
    #expect(model.isAllowArmed)
}

/// A constructed (never posted) key event: hardware (`.hidSystemState`, pid 0),
/// agent-tagged (the executor's private, tagged source) or posted by a process.
private enum KeyOrigin { case hardware, agentTagged, posted }

private func keyEvent(_ code: UInt16, uptime: TimeInterval, origin: KeyOrigin = .hardware) -> NSEvent? {
    let source = origin == .agentTagged ? SyntheticEvents.makeSource() : CGEventSource(stateID: .hidSystemState)
    guard let cg = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { return nil }
    if origin != .agentTagged {
        cg.setIntegerValueField(.eventSourceUnixProcessID, value: origin == .posted ? 4242 : 0)
    }
    cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

@MainActor
private func tallElevatedCard() -> (LiveOverlayModel, FakeClock) {
    let (model, _, clock) = makeModel()
    shellRightsCard(model, command: (1...40).map { "echo \($0)" }.joined(separator: "\n"),
                    rights: ["network": true, "extra_write_paths": [String](), "allow_open": false])
    armPointerOnly(model, clock)
    model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: 900)
    return (model, clock)
}

@MainActor @Test func realFocusedPageDownsToTheEndArm() throws {
    // Ruling 77c: provably real keys, the details focused, one page per press.
    for key: UInt16 in [121, 49, 125] {                         // Page Down, space, down arrow
        let (model, clock) = tallElevatedCard()
        for endMaxY: CGFloat in [720, 540, 360, 180] {
            #expect(!model.isAllowArmed)
            model.noteRealScrollKey(try #require(keyEvent(key, uptime: clock.uptime)), whatBoxFocused: true)
            model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: endMaxY)
        }
        #expect(model.isAllowArmed, "key \(key)")
    }
}

@MainActor @Test func syntheticTaggedOrPostedKeysNeverArm() throws {
    for origin in [KeyOrigin.agentTagged, .posted] {
        let (model, clock) = tallElevatedCard()
        for endMaxY: CGFloat in [720, 540, 360, 180] {
            model.noteRealScrollKey(try #require(keyEvent(121, uptime: clock.uptime, origin: origin)),
                                    whatBoxFocused: true)
            model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: endMaxY)
        }
        #expect(!model.isAllowArmed, "\(origin)")
    }
}

@MainActor @Test func realKeysWithFocusElsewhereNeverArm() throws {
    let (model, clock) = tallElevatedCard()
    for endMaxY: CGFloat in [720, 540, 360, 180] {
        model.noteRealScrollKey(try #require(keyEvent(121, uptime: clock.uptime)), whatBoxFocused: false)
        model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: endMaxY)
    }
    #expect(!model.isAllowArmed)
}

@MainActor @Test func onePageDownThatJumpsSeveralPagesStaysPartial() throws {
    let (model, clock) = tallElevatedCard()
    model.noteRealScrollKey(try #require(keyEvent(121, uptime: clock.uptime)), whatBoxFocused: true)
    model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: 180)   // 4 pages for one press
    #expect(!model.isAllowArmed)
    // End (119) is a press too, still bounded to one page; an up key never explains a move down.
    let (m2, c2) = tallElevatedCard()
    m2.noteRealScrollKey(try #require(keyEvent(126, uptime: c2.uptime)), whatBoxFocused: true)
    m2.guardWhatGeometry(viewport: 180, content: 900, endMaxY: 720)
    #expect(!m2.isAllowArmed && m2.guardCard?.whatEndInView == false)
}

@MainActor @Test func trackpadZeroDeltaEndEventKeepsTheScrollDirection() throws {
    // M1: a gesture's zero-delta end event never wipes the real scroll's direction.
    let (model, clock) = tallElevatedCard()
    let inBox = whatBox(model)
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: -40)
    model.noteRealScroll(timestamp: clock.uptime, location: inBox, deltaY: 0)
    model.guardWhatGeometry(viewport: 180, content: 900, endMaxY: 180)
    #expect(model.isAllowArmed)
}
