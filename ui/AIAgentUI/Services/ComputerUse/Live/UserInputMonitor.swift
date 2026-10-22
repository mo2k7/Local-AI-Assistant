#if os(macOS)
import AppKit
import Carbon
import CoreGraphics
import Foundation

// Owner-input monitor (Task 11).
//
// While the agent drives the Mac, any real mouse / keyboard input from the
// owner means "I'm taking over" (spec §6.5, Global Constraints). This monitor
// watches the session's input with a listen-only CGEventTap (it never blocks,
// changes or posts events) and calls `onRealInput` once; the glue layer
// (Task 13) sends `computer.control {take_over}` and re-arms the monitor on
// hand-back.
//
// Two predicates, deliberately asymmetric (Ruling 41), each failing toward safety:
// - Take-over (`isAgentTagged`): ANY event not stamped with
//   `LiveInput.syntheticTag` is the owner's — an untagged event from a
//   combined-session or private source still means "stop driving", because
//   wrongly taking over is harmless and wrongly ignoring the owner is not.
// - Approval (`isProvablyRealHardware`, the overlay's filter, Ruling 32): only
//   untagged AND `.hidSystemState` events may press a guard / control button.

extension LiveInput {
    /// Stamped by the agent's executor. The take-over monitor ignores exactly these.
    static func isAgentTagged(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == syntheticTag
    }

    /// Untagged and from the HID system state: the only input the overlay
    /// accepts (guard card, control bar, steer field).
    static func isProvablyRealHardware(_ event: CGEvent) -> Bool {
        let hid = Int64(CGEventSourceStateID.hidSystemState.rawValue)
        return !isAgentTagged(event) && event.getIntegerValueField(.eventSourceStateID) == hid
    }
}

/// Pure take-over state machine (no I/O), so it is fully testable.
struct OwnerInputDetector: Sendable {
    /// Real pointer movement below this distance from the anchor is jitter.
    static let movementThreshold: CGFloat = 6

    enum Kind: Sendable, Equatable { case move, press, key, scroll, ignore }

    private(set) var isArmed = false
    /// Where the owner's cursor was when we last knew it; nil = take the next
    /// real move as the new anchor.
    private var anchor: CGPoint?

    static func kind(of type: CGEventType) -> Kind {
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return .move
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return .press
        case .keyDown: return .key
        case .scrollWheel: return .scroll
        default: return .ignore
        }
    }

    mutating func rearm(at cursor: CGPoint?) {
        isArmed = true
        anchor = cursor
    }

    mutating func disarm() { isArmed = false }

    /// Forget where the cursor was (e.g. after the tap was down and events
    /// were missed); the next real move re-anchors without firing.
    mutating func resetAnchor() { anchor = nil }

    /// Returns true exactly when this event means the owner took over; the
    /// detector then disarms until `rearm`.
    mutating func consider(kind: Kind, location: CGPoint, synthetic: Bool, ownedByOverlay: Bool) -> Bool {
        guard kind != .ignore else { return false }
        if synthetic {
            // The agent moved / clicked: the cursor may now be anywhere (and it
            // may be restored by a warp that posts no event), so forget the
            // anchor; the owner's next real move re-anchors without firing.
            if kind == .move || kind == .press || kind == .scroll { anchor = nil }
            return false
        }
        guard isArmed, !ownedByOverlay else { return false }
        if kind == .move {
            guard let anchor else {
                self.anchor = location
                return false
            }
            let distance = hypot(location.x - anchor.x, location.y - anchor.y)
            guard distance >= Self.movementThreshold else { return false }
        }
        isArmed = false
        return true
    }

    /// A take-over decided outside the event stream (secure input turned on):
    /// fires once if armed, then disarms like a real event would.
    mutating func fireIfArmed() -> Bool {
        guard isArmed else { return false }
        isArmed = false
        return true
    }
}

/// Health of the event tap, as the watchdog sees it.
enum TapHealth: Sendable, Equatable { case enabled, disabled, gone }

/// How the watchdog reads and repairs the tap. The real probe reads the
/// CGEventTap; tests inject one.
struct TapHealthProbe {
    let status: @MainActor () -> TapHealth
    let reenable: @MainActor () -> Void
}

/// Installs / removes the no-tap fallback monitor. The default is an NSEvent
/// global monitor; tests inject a fake so nothing real is installed.
struct FallbackMonitorHooks {
    let install: @MainActor (_ sink: @escaping @MainActor (CGEvent) -> Void) -> Any?
    let remove: @MainActor (_ token: Any) -> Void

    @MainActor
    static func nsEventGlobalMonitor() -> FallbackMonitorHooks {
        FallbackMonitorHooks(
            install: { sink in
                let mask: NSEvent.EventTypeMask = [
                    .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                    .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel,
                ]
                return NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
                    MainActor.assumeIsolated {
                        if let cg = event.cgEvent { sink(cg) }
                    }
                }
            },
            remove: { token in NSEvent.removeMonitor(token) }
        )
    }
}

/// Owner-input monitor. **`stop()` is mandatory**: while the tap exists the
/// monitor retains itself (so the C callback can never see a freed monitor)
/// and a 1 s watchdog runs; only `stop()` releases both.
@MainActor
final class UserInputMonitor {
    private let onRealInput: @MainActor () -> Void
    /// Reports untagged activity even while disarmed, so an owner-approved
    /// handoff can wait for the exit gesture to finish before releasing work.
    var onOwnerActivity: (@MainActor (OwnerInputDetector.Kind) -> Void)?
    private let isOverlayInput: @MainActor (CGEvent) -> Bool
    private let onDegraded: (@MainActor (String) -> Void)?
    private let onLimited: (@MainActor (String?) -> Void)?
    private var detector = OwnerInputDetector()
    private let injectedProbe: TapHealthProbe?
    private let fallbackHooks: FallbackMonitorHooks
    private let eventTapInstaller: (@MainActor () -> Bool)?
    private let isSecureInputEnabled: @MainActor () -> Bool
    private var watchdog: Task<Void, Never>?
    /// The tap was given up on (gone or stuck); the fallback watches instead.
    private var tapRetired = false
    private var secureInputOn = false

    static let watchdogInterval: Duration = .seconds(1)
    static let tapUnavailableReason =
        "Owner-input detection limited: the event tap is unavailable (Input Monitoring not granted). "
        + "Mouse moves and clicks are still watched; key presses only with Accessibility. Use ⌘⌥Esc to stop."
    static let tapGoneReason =
        "Owner-input detection limited: the event tap stopped. "
        + "Mouse moves and clicks are still watched; key presses only with Accessibility. Use ⌘⌥Esc to stop."
    static let tapStuckReason =
        "Owner-input detection limited: the event tap was disabled and could not be re-enabled. "
        + "Mouse moves and clicks are still watched; key presses only with Accessibility. Use ⌘⌥Esc to stop."
    /// Ruling 60: shown while a password field holds secure event input.
    static let secureInputReason =
        "A password field is active — keystrokes can't be watched; use the mouse or ⌘⌥Esc"

    /// A temporary, clearable limitation (secure input); nil when none.
    private(set) var limitation: String?

    /// True once detection fell back or the tap could not be kept alive; T13
    /// shows "Owner-input detection limited — use ⌘⌥Esc" in the panel.
    private(set) var isDegraded = false
    private(set) var degradedReason: String?
    /// How many times the tap was found disabled and re-enabled.
    private(set) var reenableCount = 0

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retainedSelf: Unmanaged<UserInputMonitor>?
    private var fallbackMonitor: Any?

    private(set) var isRunning = false
    /// False when the event tap could not be created (no Input Monitoring /
    /// Accessibility grant) and the NSEvent global-monitor fallback is in use.
    private(set) var usesEventTap = false

    /// - Parameters:
    ///   - onRealInput: called once per take-over (until `rearm`).
    ///   - isOverlayInput: real input aimed at the live overlay (Pause, Stop,
    ///     the guard card, typing a steer) is the owner talking to the agent,
    ///     not taking over.
    ///   - onDegraded: called once each time detection becomes limited (fallback
    ///     monitor, dead or stuck tap), with a reason the panel can show.
    ///   - onLimited: a temporary limitation (secure input) began (reason) or
    ///     ended (nil). Separate from `onDegraded`, which is permanent.
    ///   - tapHealth, fallback, eventTapInstaller, isSecureInputEnabled: test
    ///     seams for the tap probe, the fallback monitor, tap creation and
    ///     `IsSecureEventInputEnabled()`.
    init(
        onRealInput: @escaping @MainActor () -> Void,
        isOverlayInput: @escaping @MainActor (CGEvent) -> Bool = { LiveOverlayController.shared.ownsInput($0) },
        onDegraded: (@MainActor (String) -> Void)? = nil,
        onLimited: (@MainActor (String?) -> Void)? = nil,
        tapHealth: TapHealthProbe? = nil,
        fallback: FallbackMonitorHooks? = nil,
        eventTapInstaller: (@MainActor () -> Bool)? = nil,
        isSecureInputEnabled: (@MainActor () -> Bool)? = nil
    ) {
        self.onRealInput = onRealInput
        self.isOverlayInput = isOverlayInput
        self.onDegraded = onDegraded
        self.onLimited = onLimited
        self.injectedProbe = tapHealth
        self.fallbackHooks = fallback ?? .nsEventGlobalMonitor()
        self.eventTapInstaller = eventTapInstaller
        self.isSecureInputEnabled = isSecureInputEnabled ?? { IsSecureEventInputEnabled() }
    }

    /// Synthetic = stamped with the agent's tag (Ruling 41). Every untagged
    /// event, whatever its source, is treated as the owner's.
    nonisolated static func isSynthetic(_ event: CGEvent) -> Bool {
        LiveInput.isAgentTagged(event)
    }

    /// ⌘⌥Esc is the kill switch (handled as `stop`), never a take-over.
    nonisolated static func isKillSwitch(_ event: CGEvent) -> Bool {
        guard event.type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 else {
            return false
        }
        return event.flags.contains(.maskCommand) && event.flags.contains(.maskAlternate)
    }

    var isArmed: Bool { detector.isArmed }

    // MARK: Arming

    /// Arm with the owner's current cursor as the jitter anchor.
    func rearm() { rearm(at: CGEvent(source: nil)?.location) }

    func rearm(at cursor: CGPoint?) { detector.rearm(at: cursor) }

    /// Stop reacting (e.g. while paused, taken over or a guard is showing).
    func disarm() { detector.disarm() }

    // MARK: Classification

    /// Feed one event. Called by the tap / fallback monitor; tests call it directly.
    func process(_ event: CGEvent) {
        let kind = OwnerInputDetector.kind(of: event.type)
        guard kind != .ignore else { return }
        let synthetic = Self.isSynthetic(event)
        if !synthetic { onOwnerActivity?(kind) }
        // The overlay / kill-switch exemptions apply only to provably real
        // hardware input; anything else untagged still takes over (Ruling 41).
        let owned = !synthetic && detector.isArmed && LiveInput.isProvablyRealHardware(event)
            && (Self.isKillSwitch(event) || isOverlayInput(event))
        if detector.consider(kind: kind, location: event.location, synthetic: synthetic, ownedByOverlay: owned) {
            onRealInput()
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isDegraded = false
        degradedReason = nil
        tapRetired = false
        secureInputOn = false
        limitation = nil
        rearm()
        if eventTapInstaller?() ?? installTap() {
            usesEventTap = true
        } else {
            usesEventTap = false
            installFallback()
            degrade(Self.tapUnavailableReason)
        }
        startWatchdog()
    }

    /// Mandatory: tears down the tap, the fallback and the watchdog, and
    /// releases the monitor's self-retain.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        watchdog?.cancel()
        watchdog = nil
        detector.disarm()
        removeTap()
        if let fallbackMonitor { fallbackHooks.remove(fallbackMonitor) }
        fallbackMonitor = nil
        usesEventTap = false
        tapRetired = false
        isDegraded = false
        degradedReason = nil
        secureInputOn = false
        if limitation != nil {
            limitation = nil
            onLimited?(nil)
        }
    }

    func tapReceived(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Events were missed while it was off: re-enable and re-anchor.
            probe?.reenable()
            reenableCount += 1
            detector.resetAnchor()
            return
        }
        process(event)
    }

    // MARK: Tap health

    private var probe: TapHealthProbe? {
        guard !tapRetired else { return nil }
        if let injectedProbe { return injectedProbe }
        guard usesEventTap else { return nil }
        return TapHealthProbe(
            status: { [weak self] in
                guard let port = self?.tap else { return .gone }
                guard CFMachPortIsValid(port) else { return .gone }
                return CGEvent.tapIsEnabled(tap: port) ? .enabled : .disabled
            },
            reenable: { [weak self] in
                if let port = self?.tap { CGEvent.tapEnable(tap: port, enable: true) }
            }
        )
    }

    /// One watchdog pass (every `watchdogInterval` while started; tests call it).
    func checkTapHealth() {
        guard let probe else { return }
        switch probe.status() {
        case .enabled:
            return
        case .disabled:
            probe.reenable()
            reenableCount += 1
            detector.resetAnchor()
            if probe.status() != .enabled {
                retireTap()
                degrade(Self.tapStuckReason)
            }
        case .gone:
            retireTap()
            degrade(Self.tapGoneReason)
        }
    }

    /// Give up on the tap and watch with the fallback (fix round 2, M1).
    private func retireTap() {
        tapRetired = true
        removeTap()
        usesEventTap = false
        detector.resetAnchor()
        if fallbackMonitor == nil { installFallback() }
    }

    /// Ruling 60: while secure event input is on (a password field has focus)
    /// key presses reach neither the tap nor the fallback. Turning on counts as
    /// the owner taking over (once) and shows a clearable notice; turning off
    /// clears it. Called every watchdog tick; tests call it directly.
    func checkSecureInput() {
        let on = isSecureInputEnabled()
        guard on != secureInputOn else { return }
        secureInputOn = on
        if on {
            if detector.fireIfArmed() { onRealInput() }
            limitation = Self.secureInputReason
            onLimited?(Self.secureInputReason)
        } else {
            limitation = nil
            onLimited?(nil)
        }
    }

    private func degrade(_ reason: String) {
        guard degradedReason != reason else { return }
        isDegraded = true
        degradedReason = reason
        onDegraded?(reason)
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchdogInterval)
                guard !Task.isCancelled, let self, self.isRunning else { return }
                self.checkSecureInput()
                self.checkTapHealth()
            }
        }
    }

    private func removeTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        retainedSelf?.release()
        retainedSelf = nil
    }

    private func installTap() -> Bool {
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        // Retained while the tap exists so the C callback never sees a freed monitor.
        let retained = Unmanaged.passRetained(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: userInputTapCallback,
            userInfo: retained.toOpaque()
        ) else {
            retained.release()
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            retained.release()
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        runLoopSource = source
        retainedSelf = retained
        return true
    }

    /// Without a tap: NSEvent global monitors (mouse always; keys need
    /// Accessibility). They don't see events aimed at this app, which are
    /// overlay interactions anyway.
    private func installFallback() {
        fallbackMonitor = fallbackHooks.install { [weak self] event in self?.process(event) }
    }
}

/// Listen-only tap callback; runs on the main run loop. Always passes the event through.
private func userInputTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        let monitor = Unmanaged<UserInputMonitor>.fromOpaque(refcon).takeUnretainedValue()
        // Same thread (main run loop), read-only use, finished before we return it.
        nonisolated(unsafe) let observed = event
        MainActor.assumeIsolated { monitor.tapReceived(type: type, event: observed) }
    }
    return Unmanaged.passUnretained(event)
}
#endif
