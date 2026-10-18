#if os(macOS)
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Owner-input monitor (Task 11). Every test builds CGEvents and feeds them to
// the classifier / monitor directly. Nothing is posted, no event tap is
// installed and the real mouse never moves.

private func mouse(
    _ type: CGEventType = .mouseMoved,
    at point: CGPoint,
    source: CGEventSourceStateID? = .hidSystemState,
    tagged: Bool = false
) -> CGEvent {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    let button: CGMouseButton = (type == .rightMouseDown) ? .right : .left
    let event = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: point, mouseButton: button)!
    if tagged { event.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    return event
}

private func key(
    _ code: CGKeyCode,
    flags: CGEventFlags = [],
    source: CGEventSourceStateID? = .hidSystemState,
    tagged: Bool = false
) -> CGEvent {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    let event = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)!
    event.flags = flags
    if tagged { event.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    return event
}

private func scroll(source: CGEventSourceStateID? = .hidSystemState, tagged: Bool = false) -> CGEvent {
    let src = source.flatMap { CGEventSource(stateID: $0) }
    let event = CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
    if tagged { event.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    return event
}

@MainActor
private final class FireCounter {
    var count = 0
}

@MainActor
private func makeMonitor(
    anchor: CGPoint = CGPoint(x: 100, y: 100),
    overlayOwns: @escaping @MainActor (CGEvent) -> Bool = { _ in false }
) -> (UserInputMonitor, FireCounter) {
    let counter = FireCounter()
    let monitor = UserInputMonitor(onRealInput: { counter.count += 1 }, isOverlayInput: overlayOwns)
    monitor.rearm(at: anchor)
    return (monitor, counter)
}

@MainActor @Test func syntheticEventsAreIgnoredRealOnesTriggerTakeOver() {
    // The classifier (Ruling 41): only events stamped with the agent's tag are
    // synthetic; every untagged event is the owner's, whatever its source.
    let p = CGPoint(x: 400, y: 300)
    #expect(UserInputMonitor.isSynthetic(mouse(.leftMouseDown, at: p, tagged: true)))
    #expect(UserInputMonitor.isSynthetic(mouse(.leftMouseDown, at: p, source: .combinedSessionState, tagged: true)))
    #expect(UserInputMonitor.isSynthetic(key(0, tagged: true)))
    #expect(!UserInputMonitor.isSynthetic(mouse(.leftMouseDown, at: p)))
    #expect(!UserInputMonitor.isSynthetic(key(0)))
    #expect(!UserInputMonitor.isSynthetic(mouse(.leftMouseDown, at: p, source: .combinedSessionState)))

    // The agent's own clicks, typing, scrolling and big cursor moves never fire.
    let (monitor, fired) = makeMonitor()
    monitor.process(mouse(at: CGPoint(x: 900, y: 700), tagged: true))
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 900, y: 700), tagged: true))
    monitor.process(mouse(.rightMouseDown, at: CGPoint(x: 900, y: 700), source: .combinedSessionState, tagged: true))
    monitor.process(key(0, tagged: true))
    monitor.process(scroll(tagged: true))
    #expect(fired.count == 0)

    // A real click is the owner taking over.
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10)))
    #expect(fired.count == 1)

    // Real key presses and real scrolls count too (each on a freshly armed monitor).
    for event in [key(0), scroll(), mouse(.rightMouseDown, at: CGPoint(x: 5, y: 5))] {
        let (m, f) = makeMonitor()
        m.process(event)
        #expect(f.count == 1)
    }
}

@MainActor @Test func jitterBelowThresholdIgnored() {
    let (monitor, fired) = makeMonitor(anchor: CGPoint(x: 100, y: 100))
    // Tiny real wobble around the anchor: below 6 pt, ignored.
    monitor.process(mouse(at: CGPoint(x: 102, y: 101)))
    monitor.process(mouse(at: CGPoint(x: 97, y: 99)))
    monitor.process(mouse(at: CGPoint(x: 103, y: 104)))  // distance 5
    #expect(fired.count == 0)

    // The agent moves the cursor far away (synthetic) and may warp it back
    // without an event: the anchor is dropped, the owner's next real move
    // re-anchors without firing, and wobble around it is still jitter.
    monitor.process(mouse(at: CGPoint(x: 800, y: 500), tagged: true))
    monitor.process(mouse(at: CGPoint(x: 100, y: 100)))  // re-anchor (cursor was warped back)
    monitor.process(mouse(at: CGPoint(x: 103, y: 104)))  // distance 5
    #expect(fired.count == 0)

    // Real movement of 6 pt or more from the anchor is the owner.
    monitor.process(mouse(at: CGPoint(x: 106, y: 100)))
    #expect(fired.count == 1)

    // The detector's threshold is exactly 6 pt.
    let threshold = OwnerInputDetector.movementThreshold
    let expected: CGFloat = 6
    #expect(threshold == expected)
}

@MainActor @Test func firesOnceUntilRearmed() {
    let (monitor, fired) = makeMonitor()
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10)))
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20)))
    monitor.process(key(0))
    monitor.process(mouse(at: CGPoint(x: 600, y: 600)))
    #expect(fired.count == 1)
    #expect(!monitor.isArmed)

    // Hand back re-arms it; the next real input fires again, once.
    monitor.rearm(at: CGPoint(x: 600, y: 600))
    #expect(monitor.isArmed)
    monitor.process(mouse(at: CGPoint(x: 601, y: 601)))  // jitter
    #expect(fired.count == 1)
    monitor.process(key(0))
    monitor.process(key(1))
    #expect(fired.count == 2)

    // Disarmed (e.g. paused / guard showing): nothing fires.
    monitor.rearm(at: .zero)
    monitor.disarm()
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10)))
    #expect(fired.count == 2)
}

@MainActor @Test func overlayClicksAndKillSwitchAreNotTakeOver() {
    // Clicking Pause / Stop / the guard card, or typing a steer into the
    // overlay, is the owner talking to the agent, not taking over.
    let bar = CGRect(x: 600, y: 30, width: 300, height: 30)
    let (monitor, fired) = makeMonitor(overlayOwns: { event in bar.contains(event.location) })
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 700, y: 40)))
    #expect(fired.count == 0)

    // ⌘⌥Esc is the kill switch (handled separately as stop), not a take-over.
    monitor.process(key(53, flags: [.maskCommand, .maskAlternate]))
    #expect(fired.count == 0)
    // A plain Escape is ordinary owner input.
    monitor.process(key(53))
    #expect(fired.count == 1)
}
// MARK: - Ruling 41: asymmetric predicates

@MainActor @Test func untaggedNonHIDEventStillTriggersTakeOver() {
    // An untagged event from a combined-session, private or missing source is
    // not provably hardware, but it is not the agent's either: take over.
    let sources: [CGEventSourceStateID?] = [.combinedSessionState, .privateState, nil]
    for source in sources {
        let click = mouse(.leftMouseDown, at: CGPoint(x: 50, y: 50), source: source)
        #expect(!UserInputMonitor.isSynthetic(click))
        let (monitor, fired) = makeMonitor()
        monitor.process(click)
        #expect(fired.count == 1)

        let (keyMonitor, keyFired) = makeMonitor()
        keyMonitor.process(key(0, source: source))
        #expect(keyFired.count == 1)
    }
}

@MainActor @Test func untaggedNonHIDEventCannotApprove() {
    // The overlay's approval filter stays strict: untagged is not enough, the
    // event must also come from the HID system state.
    let p = CGPoint(x: 50, y: 50)
    let sources: [CGEventSourceStateID?] = [.combinedSessionState, .privateState, nil]
    for source in sources {
        let click = mouse(.leftMouseDown, at: p, source: source)
        #expect(!LiveInput.isAgentTagged(click))
        #expect(!LiveInput.isProvablyRealHardware(click))
        #expect(!LiveOverlayInputFilter.isProvablyRealInput(click))
        #expect(!LiveOverlayInputFilter.isProvablyRealInput(key(36, source: source)))
    }
    #expect(LiveOverlayInputFilter.isProvablyRealInput(mouse(.leftMouseDown, at: p)))
    #expect(!LiveOverlayInputFilter.isProvablyRealInput(mouse(.leftMouseDown, at: p, tagged: true)))
}
// MARK: - Task 11 fix round 1: tap health

@MainActor
private final class FakeTap {
    var health: TapHealth = .enabled
    /// What a re-enable turns a disabled tap into.
    var reenableResult: TapHealth = .enabled
    var reenables = 0
    var degradedReasons: [String] = []

    var probe: TapHealthProbe {
        TapHealthProbe(status: { [unowned self] in self.health },
                       reenable: { [unowned self] in
                           self.reenables += 1
                           if self.health == .disabled { self.health = self.reenableResult }
                       })
    }
}

@MainActor @Test func disabledTapIsReenabledAndStateReset() {
    let tap = FakeTap()
    let counter = FireCounter()
    let monitor = UserInputMonitor(onRealInput: { counter.count += 1 }, isOverlayInput: { _ in false },
                                   onDegraded: { tap.degradedReasons.append($0) }, tapHealth: tap.probe)
    monitor.rearm(at: CGPoint(x: 100, y: 100))

    // Healthy tap: the watchdog does nothing.
    monitor.checkTapHealth()
    #expect(tap.reenables == 0)

    // The system disabled the tap: the watchdog re-enables it and forgets the
    // anchor (events were missed), so the owner's cursor, now elsewhere, does
    // not look like a jump.
    tap.health = .disabled
    monitor.checkTapHealth()
    #expect(tap.reenables == 1)
    #expect(tap.health == .enabled)
    #expect(monitor.reenableCount == 1)
    #expect(tap.degradedReasons.isEmpty)
    let degradedAfterReenable = monitor.isDegraded
    #expect(!degradedAfterReenable)
    monitor.process(mouse(at: CGPoint(x: 400, y: 400)))  // re-anchor, no fire
    #expect(counter.count == 0)
    monitor.process(mouse(at: CGPoint(x: 410, y: 400)))
    #expect(counter.count == 1)

    // The tap's own "disabled by timeout" notification does the same.
    monitor.rearm(at: CGPoint(x: 100, y: 100))
    tap.health = .disabled
    monitor.tapReceived(type: .tapDisabledByTimeout, event: mouse(at: .zero))
    #expect(tap.reenables == 2)
    monitor.process(mouse(at: CGPoint(x: 700, y: 700)))  // re-anchor, no fire
    #expect(counter.count == 1)

    // A tap that won't come back is reported as degraded.
    tap.health = .disabled
    tap.reenableResult = .disabled
    monitor.checkTapHealth()
    #expect(tap.degradedReasons == [UserInputMonitor.tapStuckReason])
    let degradedWhenStuck = monitor.isDegraded
    #expect(degradedWhenStuck)
}

@MainActor @Test func deadTapReportsDegraded() {
    let tap = FakeTap()
    let monitor = UserInputMonitor(onRealInput: {}, isOverlayInput: { _ in false },
                                   onDegraded: { tap.degradedReasons.append($0) }, tapHealth: tap.probe)
    let healthyDegraded = monitor.isDegraded
    #expect(!healthyDegraded)

    tap.health = .gone
    monitor.checkTapHealth()
    let degraded = monitor.isDegraded
    #expect(degraded)
    #expect(monitor.degradedReason == UserInputMonitor.tapGoneReason)
    #expect(tap.degradedReasons == [UserInputMonitor.tapGoneReason])
    #expect(UserInputMonitor.tapGoneReason.contains("⌘⌥Esc"))
    let usesTap = monitor.usesEventTap
    #expect(!usesTap)

    // Reported once, not on every watchdog pass.
    monitor.checkTapHealth()
    monitor.checkTapHealth()
    #expect(tap.degradedReasons.count == 1)
    #expect(tap.reenables == 0)
}
#endif
