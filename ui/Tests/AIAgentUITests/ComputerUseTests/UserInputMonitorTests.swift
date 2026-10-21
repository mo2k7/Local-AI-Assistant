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
    let armedAfterFire = monitor.isArmed
    #expect(!armedAfterFire)

    // Hand back re-arms it; the next real input fires again, once.
    monitor.rearm(at: CGPoint(x: 600, y: 600))
    let armedAfterRearm = monitor.isArmed
    #expect(armedAfterRearm)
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
                                   onDegraded: { tap.degradedReasons.append($0) }, tapHealth: tap.probe,
                                   fallback: FakeFallback().hooks)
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
    let noDegradation = tap.degradedReasons.isEmpty
    #expect(noDegradation)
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
    let fallback = FakeFallback()
    let monitor = UserInputMonitor(onRealInput: {}, isOverlayInput: { _ in false },
                                   onDegraded: { tap.degradedReasons.append($0) }, tapHealth: tap.probe,
                                   fallback: fallback.hooks)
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

// MARK: - Task 11 fix round 2

/// Stands in for the NSEvent global-monitor fallback; never installs anything real.
@MainActor
private final class FakeFallback {
    var installs = 0
    var removes = 0
    var sink: (@MainActor (CGEvent) -> Void)?

    var hooks: FallbackMonitorHooks {
        FallbackMonitorHooks(
            install: { [self] sink in
                self.installs += 1
                self.sink = sink
                return self.installs as AnyObject
            },
            remove: { [self] _ in
                self.removes += 1
                self.sink = nil
            }
        )
    }
}

@MainActor
private final class SecureFlag {
    var on = false
    var limits: [String?] = []
    var degraded: [String] = []
}

@MainActor @Test func stuckTapFallsBackToMonitor() {
    let tap = FakeTap()
    let fallback = FakeFallback()
    let counter = FireCounter()
    let monitor = UserInputMonitor(onRealInput: { counter.count += 1 }, isOverlayInput: { _ in false },
                                   onDegraded: { tap.degradedReasons.append($0) }, tapHealth: tap.probe,
                                   fallback: fallback.hooks, eventTapInstaller: { true },
                                   isSecureInputEnabled: { false })
    monitor.start()
    defer { monitor.stop() }
    let usesTapAtStart = monitor.usesEventTap
    #expect(usesTapAtStart)
    #expect(fallback.installs == 0)
    monitor.rearm(at: CGPoint(x: 100, y: 100))

    // Disabled and won't come back: retire the tap and watch with the fallback.
    tap.health = .disabled
    tap.reenableResult = .disabled
    monitor.checkTapHealth()
    #expect(fallback.installs == 1)
    let usesTapAfter = monitor.usesEventTap
    #expect(!usesTapAfter)
    #expect(tap.degradedReasons == [UserInputMonitor.tapStuckReason])

    // The retired tap is not poked again, and the fallback isn't installed twice.
    let reenablesSoFar = tap.reenables
    monitor.checkTapHealth()
    monitor.checkTapHealth()
    #expect(tap.reenables == reenablesSoFar)
    #expect(fallback.installs == 1)

    // The fallback really watches. The anchor was reset when the tap was
    // retired (events were missed), so the first real move re-anchors without
    // firing, and real movement after that takes over.
    fallback.sink?(mouse(at: CGPoint(x: 600, y: 600)))
    #expect(counter.count == 0)
    fallback.sink?(mouse(at: CGPoint(x: 610, y: 600)))
    #expect(counter.count == 1)
}

@MainActor @Test func secureInputOnFiresTakeOverOnce() {
    let flag = SecureFlag()
    let counter = FireCounter()
    let monitor = UserInputMonitor(onRealInput: { counter.count += 1 }, isOverlayInput: { _ in false },
                                   onLimited: { flag.limits.append($0) },
                                   fallback: FakeFallback().hooks, eventTapInstaller: { true },
                                   isSecureInputEnabled: { flag.on })
    monitor.start()
    defer { monitor.stop() }

    monitor.checkSecureInput()
    #expect(counter.count == 0)
    let nothingLimited = flag.limits.isEmpty
    #expect(nothingLimited)

    // A password field takes focus: keystrokes are now invisible, so take over.
    flag.on = true
    monitor.checkSecureInput()
    #expect(counter.count == 1)
    #expect(flag.limits == [UserInputMonitor.secureInputReason])
    #expect(monitor.limitation == UserInputMonitor.secureInputReason)
    #expect(UserInputMonitor.secureInputReason.contains("⌘⌥Esc"))

    // Still on: no repeat take-over, no repeat notice (even if re-armed).
    monitor.rearm(at: .zero)
    monitor.checkSecureInput()
    monitor.checkSecureInput()
    #expect(counter.count == 1)
    #expect(flag.limits.count == 1)

    // A permanent tap problem is still reported through onDegraded, separately.
    let degraded = monitor.isDegraded
    #expect(!degraded)
}

@MainActor @Test func secureInputLimitationClearsWhenOff() {
    let flag = SecureFlag()
    let counter = FireCounter()
    let monitor = UserInputMonitor(onRealInput: { counter.count += 1 }, isOverlayInput: { _ in false },
                                   onLimited: { flag.limits.append($0) },
                                   fallback: FakeFallback().hooks, eventTapInstaller: { true },
                                   isSecureInputEnabled: { flag.on })
    monitor.start()
    defer { monitor.stop() }

    // Disarmed (agent paused): the notice still shows, but nothing fires.
    monitor.disarm()
    flag.on = true
    monitor.checkSecureInput()
    #expect(counter.count == 0)
    #expect(flag.limits == [UserInputMonitor.secureInputReason])

    // Focus leaves the password field: the notice clears.
    flag.on = false
    monitor.checkSecureInput()
    #expect(flag.limits.count == 2)
    let cleared = flag.limits.last ?? "not cleared"
    #expect(cleared == nil)
    #expect(monitor.limitation == nil)

    // Next time it turns on while armed, it fires again (once).
    monitor.rearm(at: .zero)
    flag.on = true
    monitor.checkSecureInput()
    #expect(counter.count == 1)
}

@MainActor @Test func untaggedNonHIDOnOverlayStillTakesOver() {
    // The overlay exemption only applies to provably real hardware input: an
    // untagged, non-HID click "on the overlay" is not the owner talking to it.
    let (monitor, fired) = makeMonitor(overlayOwns: { _ in true })
    monitor.process(mouse(.leftMouseDown, at: CGPoint(x: 700, y: 40), source: .combinedSessionState))
    #expect(fired.count == 1)

    let (hidMonitor, hidFired) = makeMonitor(overlayOwns: { _ in true })
    hidMonitor.process(mouse(.leftMouseDown, at: CGPoint(x: 700, y: 40)))
    #expect(hidFired.count == 0)

    // Same for the kill-switch exemption.
    let (killMonitor, killFired) = makeMonitor()
    killMonitor.process(key(53, flags: [.maskCommand, .maskAlternate], source: .combinedSessionState))
    #expect(killFired.count == 1)
}

@MainActor @Test func stopResetsDegradationAndLimitation() {
    let flag = SecureFlag()
    let fallback = FakeFallback()
    let monitor = UserInputMonitor(onRealInput: {}, isOverlayInput: { _ in false },
                                   onDegraded: { flag.degraded.append($0) },
                                   onLimited: { flag.limits.append($0) },
                                   fallback: fallback.hooks, eventTapInstaller: { false },
                                   isSecureInputEnabled: { flag.on })
    monitor.start()  // no tap: fallback + degraded
    #expect(fallback.installs == 1)
    #expect(flag.degraded == [UserInputMonitor.tapUnavailableReason])
    flag.on = true
    monitor.checkSecureInput()
    let limitedBeforeStop = monitor.limitation != nil
    #expect(limitedBeforeStop)

    monitor.stop()
    let degraded = monitor.isDegraded
    let usesTap = monitor.usesEventTap
    let running = monitor.isRunning
    #expect(!degraded)
    #expect(monitor.degradedReason == nil)
    #expect(!usesTap)
    #expect(!running)
    #expect(monitor.limitation == nil)
    #expect(fallback.removes == 1)
    let lastLimit = flag.limits.last ?? "not cleared"
    #expect(lastLimit == nil)  // the panel is told to clear the notice
}
#endif
