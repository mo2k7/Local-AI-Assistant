#if os(macOS)
import AppKit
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

    /// Returns true exactly when this event means the owner took over; the
    /// detector then disarms until `rearm`.
    mutating func consider(kind: Kind, location: CGPoint, synthetic: Bool, ownedByOverlay: Bool) -> Bool {
        guard kind != .ignore else { return false }
        if synthetic {
            // The agent moved / clicked: the cursor may now be anywhere (and it
            // may be restored by a warp that posts no event), so forget the
            // anchor; the owner's next real move re-anchors without firing.
            if kind == .move || kind == .press { anchor = nil }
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
}

@MainActor
final class UserInputMonitor {
    private let onRealInput: @MainActor () -> Void
    private let isOverlayInput: @MainActor (CGEvent) -> Bool
    private var detector = OwnerInputDetector()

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
    init(
        onRealInput: @escaping @MainActor () -> Void,
        isOverlayInput: @escaping @MainActor (CGEvent) -> Bool = { LiveOverlayController.shared.ownsInput($0) }
    ) {
        self.onRealInput = onRealInput
        self.isOverlayInput = isOverlayInput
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
        let owned = !synthetic && detector.isArmed && (Self.isKillSwitch(event) || isOverlayInput(event))
        if detector.consider(kind: kind, location: event.location, synthetic: synthetic, ownedByOverlay: owned) {
            onRealInput()
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        rearm()
        if installTap() {
            usesEventTap = true
        } else {
            usesEventTap = false
            installFallback()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        detector.disarm()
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
        if let fallbackMonitor { NSEvent.removeMonitor(fallbackMonitor) }
        fallbackMonitor = nil
    }

    fileprivate func tapReceived(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        process(event)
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
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel,
        ]
        fallbackMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                if let cg = event.cgEvent { self?.process(cg) }
            }
        }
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
