#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import Foundation

// MARK: - AX action seam

/// Every AX write the executor makes, so tests can record them.
protocol AXActing: Sendable {
    func perform(_ action: String, on element: AXUIElement) -> AXError
    func set(_ attribute: String, to value: AnyObject, on element: AXUIElement) -> AXError
    func isSettable(_ attribute: String, on element: AXUIElement) -> Bool
    /// Reads one attribute. Only ever called for value/range attributes AFTER
    /// `describe` showed the element is not secure.
    func copy(_ attribute: String, of element: AXUIElement) -> AnyObject?
    func pid(of element: AXUIElement) -> pid_t?
    /// The system-wide keyboard focus.
    func focusedElement() -> AXUIElement?
    /// The keyboard focus inside one app.
    func focusedElement(ofPid pid: pid_t) -> AXUIElement?
    func windows(ofPid pid: pid_t) -> [AXUIElement]
    /// The element of app `pid` at a global point (X1: hit-test the TARGET
    /// app, never the system-wide element, which could return our overlay).
    func element(at point: CGPoint, inPid pid: pid_t) -> AXUIElement?
    func parent(of element: AXUIElement) -> AXUIElement?
}

struct LiveAXActions: AXActing {
    var timeout: Float = 0.25

    func perform(_ action: String, on element: AXUIElement) -> AXError {
        AXUIElementSetMessagingTimeout(element, timeout)
        return AXUIElementPerformAction(element, action as CFString)
    }

    func set(_ attribute: String, to value: AnyObject, on element: AXUIElement) -> AXError {
        AXUIElementSetMessagingTimeout(element, timeout)
        return AXUIElementSetAttributeValue(element, attribute as CFString, value)
    }

    func isSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, timeout)
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
            && settable.boolValue
    }

    func copy(_ attribute: String, of element: AXUIElement) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value else { return nil }
        return AXElementMapBuilder.asElement(value)
    }

    func focusedElement(ofPid pid: pid_t) -> AXUIElement? {
        copy(kAXFocusedUIElementAttribute, of: AXUIElementCreateApplication(pid)).flatMap(AXElementMapBuilder.asElement)
    }

    func windows(ofPid pid: pid_t) -> [AXUIElement] {
        AXElementMapBuilder.asElements(copy(kAXWindowsAttribute, of: AXUIElementCreateApplication(pid)))
    }

    func element(at point: CGPoint, inPid pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    func parent(of element: AXUIElement) -> AXUIElement? {
        copy(kAXParentAttribute, of: element).flatMap(AXElementMapBuilder.asElement)
    }
}

// MARK: - Overlay hit testing

/// The live overlay's interactive regions (control bar, task panel, guard
/// card). The overlay is a full-screen panel owned by this app, so a frame
/// check is not enough: these regions must never receive agent input
/// (Ruling 43). Task 13 wires `LiveOverlayController.shared` to this.
@MainActor
protocol OverlayHitTesting: AnyObject, Sendable {
    /// `point` is global, top-left origin.
    func containsInteractivePoint(_ point: CGPoint) -> Bool
    /// The overlay panel's window number(s) (X8: our only window that may be
    /// on top of a point and still let it through, where it is click-through).
    var overlayWindowNumbers: Set<Int> { get }
}

extension OverlayHitTesting {
    var overlayWindowNumbers: Set<Int> { [] }
}

// MARK: - Executor

/// Performs one `act` payload and returns the exact `computer.act_result`
/// params (docs/computer-use-live-protocol.md, C2–C4).
///
/// - Accessibility first (`AXPress`, `AXShowMenu`, `AXValue`, `AXSelectedText`,
///   `AXSelectedTextRange`, `AXRaise` + `AXMain`); CGEvents only when no AX path
///   exists. Events come from `SyntheticEvents` (tagged, private source) and the
///   owner's cursor is put back afterwards (`CursorRestorer`).
/// - Pre-check before anything runs (Ruling 6/10/11/16): the id resolves in the
///   shared registry (Ruling 20), the element still has the role/label the model
///   saw, has not moved more than 8 pt, is enabled and on screen. A refusal has
///   `ok:false`, `after:null` and executes nothing.
/// - Never acts on this app (Ruling 32): an element, point, focused element or
///   keyboard target owned by our pid is refused.
/// - The payload is untrusted: anything malformed is refused before it runs.
///
/// `perform` is `@concurrent`: AX calls, event posting and sleeps never run on
/// the main actor (only the key-window check hops there).
struct LiveActionExecutor: Sendable {
    var reader: any AXAttributeReading = LiveAXReader(perCallTimeout: 0.25)
    var ax: any AXActing = LiveAXActions()
    var events: any EventPosting = HIDEventPoster()
    var cursor: any CursorControlling = SystemCursor()
    var ownPid: pid_t = ProcessInfo.processInfo.processIdentifier
    /// True when `point` (global, top-left) is on one of this app's interactive windows.
    var ownsPoint: @Sendable (CGPoint) async -> Bool = { p in await MainActor.run { OwnWindows.interactive(at: p) } }
    var frontmostPid: @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    /// The app keyboard input is meant for when no element names it.
    var targetPid: @Sendable () -> pid_t? = { TargetApp.current()?.pid }
    /// The system seams below get the EXECUTOR's halt check as their second
    /// argument (Q1: never `LiveHalt.shared` — tests and future sessions use
    /// their own `LiveHalt`) and check it at the last moment before acting.
    typealias HaltCheck = @Sendable () -> Bool
    /// Brings `pid` to the front; true once it is frontmost.
    var activate: @Sendable (pid_t, @escaping HaltCheck) async -> Bool = { pid, isHalted in
        await LiveActionExecutor.activateApp(pid, isHalted: isHalted)
    }
    var openURL: @Sendable (URL, @escaping HaltCheck) async -> Bool = { url, isHalted in
        await LiveActionExecutor.openInWorkspace(url, isHalted: isHalted)
    }
    /// nil on success, else a sentence for the model.
    var openApp: @Sendable (String, @escaping HaltCheck) async -> String? = { name, isHalted in
        await LiveActionExecutor.launchApp(named: name, isHalted: isHalted)
    }
    var findApp: @Sendable (String) -> pid_t? = { name in LiveActionExecutor.runningApp(named: name) }
    /// Runs an approved command (S7): in this computer-use session's sandboxed
    /// `ShellSession` (`ComputerUseShell.shared`), within the 60 s cap / the
    /// act's expiry. The outcome's `output` is the run's model text.
    var runShell: @Sendable (LiveShellRun, @escaping HaltCheck) async -> LiveShellOutcome = { run, isHalted in
        await ComputerUseShell.shared.run(run, isHalted: isHalted)
    }
    /// K2: the stop flag every injection point checks (`.shared` in the app).
    var halt: LiveHalt = .shared
    /// Ruling 84: the clock act expiry is checked against.
    var now: @Sendable () -> Date = { Date() }
    /// Ruling 55b: run_shell needs the owner's on-screen approval of that exact command.
    var shellLatch: ShellApprovalLatch = .shared
    var sleep: @Sendable (Int) async throws -> Void = { ms in try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    /// Ruling 55a: printable keys are looked up on the current keyboard layout.
    var keyboard: any KeyboardLayoutProviding = SystemKeyboardLayout()
    /// I3: true while one of this app's windows is key (keys would land in it).
    var ourWindowIsKey: @Sendable () async -> Bool = { await MainActor.run { NSApp?.keyWindow != nil } }
    /// The same check, evaluated INSIDE the MainActor hop that posts each typed
    /// chunk (X6).
    var ourWindowIsKeyNow: @MainActor @Sendable () -> Bool = { NSApp?.keyWindow != nil }
    /// X8: the topmost on-screen window at a point is one of ours (from the CG
    /// window list: menus, status items, tooltips included). Arguments: point,
    /// the overlay's window numbers, whether the overlay is interactive there.
    var topWindowIsOurs: @Sendable (CGPoint, Set<Int>, Bool) -> Bool = { p, overlayNumbers, interactive in
        OwnWindows.topWindowIsOurs(at: p, windows: OwnWindows.cgWindows(),
                                   ownPid: ProcessInfo.processInfo.processIdentifier,
                                   overlayWindowNumbers: overlayNumbers, overlayInteractive: interactive)
    }
    var screen: @Sendable () -> CGRect = { AXElementMapBuilder.screenBounds() }
    /// nil until Task 13 wires `LiveOverlayController.shared`.
    var overlay: (any OverlayHitTesting)?
    /// The pid owning the topmost other-app window at `point` (ours skipped), or nil.
    var windowOwner: @Sendable (CGPoint) -> pid_t? = { p in LiveActionExecutor.topWindowOwner(at: p) }

    init() {}

    static let ownAppError = "The target is the AI Agent app itself; nothing was done."
    static let staleIdsError = "The screen was re-read while this action was starting, so its element ids are out of "
        + "date; nothing was done. Re-read the screen before acting."

    /// The registry epoch this act started with (Ruling 81).
    @TaskLocal static var actEpoch: Int?
    /// The act's `expires_at_ms` (Ruling 84).
    @TaskLocal static var actExpiryMs: Double?
    /// The act's `shell` sandbox (S7, protocol C19); nil when missing or invalid.
    @TaskLocal static var actShell: ComputerUseShell.Sandbox?

    static let expiredError = "expired — nothing was done"

    /// Ruling 111: a shell command's limit is the 60 s cap or the time left
    /// until its act's `expires_at_ms`, whichever is shorter; at that point the
    /// process group is killed, so the command never outlives its act.
    static let shellTimeoutCap: TimeInterval = 60

    static func shellTimeout(now: Date = Date()) -> TimeInterval {
        guard let expiryMs = actExpiryMs else { return shellTimeoutCap }
        let left = expiryMs / 1000 - now.timeIntervalSince1970
        return max(0.05, min(shellTimeoutCap, left))
    }

    static let shellExpiredError = "expired — the command was stopped at the action's expiry"
    static let screenChangedError = "screen changed since this action was planned — nothing was done"

    /// `perceive_id` of an act payload, when it is an integer.
    static func perceiveId(of payload: [String: Any]) -> Int? {
        guard let n = payload["perceive_id"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, abs(d) < 1e15 else { return nil }
        return Int(d)
    }

    /// `expires_at_ms` of an act payload: a finite number, or nil (missing /
    /// not a number ⇒ treated as expired). Top level of the payload (Ruling
    /// 84); also accepted inside `action`.
    static func expiry(of payload: [String: Any]) -> Double? {
        let raw = payload["expires_at_ms"] ?? (payload["action"] as? [String: Any])?["expires_at_ms"]
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func isExpired(_ expiryMs: Double?, now: Date) -> Bool {
        guard let expiryMs else { return true }
        return now.timeIntervalSince1970 * 1000 > expiryMs
    }

    /// Past this act's expiry (only inside `perform`).
    private var expired: Bool {
        guard let e = Self.actExpiryMs else { return false }
        return Self.isExpired(e, now: now())
    }

    /// False once the registry was swapped since this act started, and
    /// (fail closed) outside an act, where there is no starting epoch.
    private func idsCurrent(_ registry: ElementRegistry) -> Bool {
        guard let start = Self.actEpoch else { return false }
        return registry.epoch == start
    }
    static let haltedError = "Stopped by the owner — nothing was done"

    /// K2 + Ruling 84: stopped by the owner (halt), the task was cancelled,
    /// or the act's expiry passed.
    private var stopped: Bool { halt.isHalted || Task.isCancelled || expired }

    /// The full `stopped` predicate (halt, cancellation, this act's expiry) as
    /// a closure, for the system seams (Q1) and the typing hop (T10 r4).
    private var haltCheck: HaltCheck {
        let (halt, now, expiry) = (self.halt, self.now, Self.actExpiryMs)
        return { halt.isHalted || Task.isCancelled || (expiry.map { Self.isExpired($0, now: now()) } ?? false) }
    }

    private var stopReason: String { expired ? Self.expiredError : Self.haltedError }

    private func haltedResult(_ pre: Precheck, used: String = "ax") -> RunResult {
        RunResult(outcome: .refused(expired ? Self.expiredError : Self.haltedError, pre), used: used)
    }

    /// The ONLY way press events are posted outside the typing hop: never once
    /// stopped. Returns whether it was posted. A release (mouse up / key up)
    /// for a press that WAS posted always goes out (`release`), so a halt can
    /// never leave a button or key held down.
    @discardableResult
    private func post(_ event: CGEvent) -> Bool {
        guard !stopped else { return false }
        events.post(event)
        return true
    }

    private func release(_ event: CGEvent) { events.post(event) }

    /// The only AX writes: refused (`.apiDisabled`) once stopped.
    private func axPerform(_ action: String, on element: AXUIElement) -> AXError {
        guard !stopped else { return .apiDisabled }
        return ax.perform(action, on: element)
    }

    private func axSet(_ attribute: String, to value: AnyObject, on element: AXUIElement) -> AXError {
        guard !stopped else { return .apiDisabled }
        return ax.set(attribute, to: value, on: element)
    }
    /// `kAXErrorCannotComplete` on a press or set: the app may or may not have
    /// done it. Never success and never retried (Ruling 50); the backend
    /// treats the `outcome_unknown:` prefix as "re-perceive".
    static let busyError = "outcome_unknown: app busy"

    private func busy(_ pre: Precheck) -> RunResult {
        RunResult(outcome: .failed(Self.busyError, pre), used: "ax")
    }
    static let movedTolerance: CGFloat = 8
    static let maxWaitMs = 10_000

    @concurrent
    func perform(
        _ payload: sending [String: Any],
        registry: ElementRegistry = .shared
    ) async -> sending [String: Any] {
        let opId = payload["op_id"] as? String ?? ""
        if Task.isCancelled {
            return Self.result(opId, .refused("Stopped before anything was done.", .neutral), used: "ax")
        }
        let expiry = Self.expiry(of: payload)
        if Self.isExpired(expiry, now: now()) {
            return Self.result(opId, .refused(Self.expiredError, .neutral), used: "ax")
        }
        // Ruling 86: the act must have been planned against the perceive whose
        // ids the registry holds now.
        let epoch = registry.epoch          // bound once: the R86 guard and the act's ids
        guard Self.perceiveId(of: payload) == epoch else {
            return Self.result(opId, .refused(Self.screenChangedError, .notFound), used: "ax")
        }
        guard let raw = payload["action"] as? [String: Any] else {
            return Self.result(opId, .refused("The action was missing; nothing was done.", .neutral), used: "ax")
        }
        let request: ActRequest
        switch ActRequest.parse(raw) {
        case let .success(r): request = r
        case let .failure(e): return Self.result(opId, .refused(e.text, .neutral), used: "ax")
        }
        // Ruling 81: ids are resolved against the registry as it was when
        // this act started; a perceive adopted meanwhile makes them stale.
        let sandbox = request.type == "run_shell" ? ComputerUseShell.Sandbox.parse(payload["shell"]) : nil
        let outcome = await Self.$actExpiryMs.withValue(expiry) {
            await Self.$actShell.withValue(sandbox) {
                await Self.$actEpoch.withValue(epoch) {
                    await run(request, registry: registry)
                }
            }
        }
        return Self.result(opId, outcome.outcome, used: outcome.used, after: outcome.after,
                           typedChars: outcome.typedChars, document: outcome.document, output: outcome.output,
                           shellReport: outcome.shellReport)
    }

    // MARK: Outcome

    struct Precheck: Equatable {
        var found: Bool
        var frame: CGRect?
        var enabled: Bool
        static let neutral = Precheck(found: true, frame: nil, enabled: true)
        static let notFound = Precheck(found: false, frame: nil, enabled: true)
    }

    enum Outcome {
        case done(Precheck)
        case refused(String, Precheck)
        /// The action was attempted and failed.
        case failed(String, Precheck)
    }

    private struct RunResult {
        var outcome: Outcome
        var used: String
        var after: LiveElement?
        var typedChars: Int?
        var document: [String: Any]?
        /// S7: a `run_shell`'s model text, whenever the command ran.
        var output: String?
        /// S7: how a `run_shell` that reached the shell engine ended.
        var shellReport: ShellRunReport?
    }

    static func result(_ opId: String, _ outcome: Outcome, used: String, after: LiveElement? = nil,
                       typedChars: Int? = nil, document: [String: Any]? = nil,
                       output: String? = nil, shellReport: ShellRunReport? = nil) -> [String: Any] {
        let ok: Bool, error: String, pre: Precheck
        switch outcome {
        case let .done(p): ok = true; error = ""; pre = p
        case let .refused(e, p), let .failed(e, p): ok = false; error = e; pre = p
        }
        let frame: Any = pre.frame.map { [$0.origin.x, $0.origin.y, $0.width, $0.height].map(Double.init) } ?? NSNull()
        var payload: [String: Any] = [
            "op_id": opId,
            "ok": ok,
            "error": error,
            "used": used,
            "precheck": ["found": pre.found, "frame": frame, "enabled": pre.enabled],
            "after": ok ? (after?.wirePayload ?? NSNull()) : NSNull(),
        ]
        // Rulings 92/T3: how much of `text` was entered, in UTF-16 units
        // (Return/Tab included), on every partial type_text reply.
        if let typedChars { payload["typed_chars"] = typedChars }
        if ok, let document { payload["document"] = document }
        // S7 (C19): the run's model text (`ShellRunResult.modelOutput`, one
        // redaction pass), on success and failure alike once the command ran.
        if let output { payload["output"] = output }
        if let shellReport { payload["shell"] = shellReport.wirePayload }
        return payload
    }

    // MARK: Pre-check

    struct Target {
        let element: AXUIElement
        let id: Int
        let now: LiveElement
        var precheck: Precheck { Precheck(found: true, frame: now.frameRect, enabled: now.enabled) }
        var centre: CGPoint { CGPoint(x: now.frameRect.midX, y: now.frameRect.midY) }
    }

    /// Resolves `id` and checks it is still the element the model saw.
    private func resolve(
        _ id: Int, expectRole: String?, expectLabel: String?, registry: ElementRegistry
    ) async -> Result<Target, RefusalError> {
        let checked = resolveSync(id, expectRole: expectRole, expectLabel: expectLabel, registry: registry)
        if case let .success(t) = checked, await onOverlay(t.centre) {
            return .failure(.init(Self.ownAppError, .notFound))
        }
        return checked
    }

    private func onOverlay(_ p: CGPoint) async -> Bool {
        guard let overlay else { return false }
        return await overlay.containsInteractivePoint(p)
    }

    private func overlayNumbers() async -> Set<Int> {
        guard let overlay else { return [] }
        return await overlay.overlayWindowNumbers
    }

    private func resolveSync(_ id: Int, expectRole: String?, expectLabel: String?,
                             registry: ElementRegistry) -> Result<Target, RefusalError> {
        let gone = "Element \(id) is not on the screen any more; nothing was done. Re-read the screen before acting."
        guard idsCurrent(registry) else { return .failure(.init(Self.staleIdsError, .notFound)) }
        guard let element = registry.resolve(id) else { return .failure(.init(gone, .notFound)) }
        if ax.pid(of: element) == ownPid { return .failure(.init(Self.ownAppError, .notFound)) }
        guard let now = AXElementMapBuilder.describe(element, id: id, reader: reader) else {
            return .failure(.init(gone, .notFound))
        }
        let snapshot = registry.snapshot(id)
        guard idsCurrent(registry) else { return .failure(.init(Self.staleIdsError, .notFound)) }
        let role = expectRole ?? snapshot?.role
        let label = expectLabel ?? snapshot?.label
        if let role, role != now.role {
            return .failure(.init("Element \(id) is now a different element (a \(now.role)); nothing was done. "
                + "Re-read the screen before acting.", .notFound))
        }
        if let label, label != now.label {
            return .failure(.init("Element \(id) is now a different element (\"\(now.label)\"); nothing was done. "
                + "Re-read the screen before acting.", .notFound))
        }
        let target = Target(element: element, id: id, now: now)
        if let before = snapshot?.frameRect, !before.isNull {
            let dx = before.midX - now.frameRect.midX, dy = before.midY - now.frameRect.midY
            if (dx * dx + dy * dy).squareRoot() > Self.movedTolerance {
                return .failure(.init("Element \(id) is no longer where it was when the screen was read (it moved); "
                    + "nothing was done. Re-read the screen before acting.", target.precheck))
            }
        }
        if !now.enabled {
            return .failure(.init("Element \(id) is disabled; nothing was done.", target.precheck))
        }
        let frame = now.frameRect
        if frame.isNull || frame.width <= 0 || frame.height <= 0 || !frame.intersects(screen()) {
            return .failure(.init("Element \(id) is off screen; nothing was done. Re-read the screen before acting.",
                                  target.precheck))
        }
        return .success(target)
    }

    struct RefusalError: Error {
        let text: String
        let precheck: Precheck
        init(_ text: String, _ precheck: Precheck) { self.text = text; self.precheck = precheck }
    }

    /// A point we may send mouse input to: on screen and not on our own windows.
    private func checkPoint(_ p: CGPoint, expecting pid: pid_t?) async -> String? {
        guard screen().contains(p) else { return "The point (\(Int(p.x)), \(Int(p.y))) is off screen; nothing was done." }
        if await ownsPoint(p) { return Self.ownAppError }
        let overlayHere = await onOverlay(p)
        if overlayHere { return Self.ownAppError }
        let overlayNumbers = await overlayNumbers()
        if stopped { return stopReason }                     // after the MainActor hops
        if topWindowIsOurs(p, overlayNumbers, overlayHere) { return Self.ownAppError }
        // Mouse events land in whatever window is on top there, which may not
        // be the app the model (and the guard) were looking at.
        guard let expected = pid ?? targetPid() else {
            return "There is no app to send the click to; nothing was done."
        }
        if expected == ownPid { return Self.ownAppError }
        guard windowOwner(p) == expected else {
            return "Another window covers that point; nothing was done. Re-read the screen before acting."
        }
        return nil
    }

    /// Keyboard input goes to the frontmost app: make sure that is `pid` (or
    /// the current target app), never us.
    private func ensureKeyboardTarget(_ pid: pid_t?) async -> String? {
        guard let target = pid ?? targetPid() else { return "There is no app to send keys to; nothing was done." }
        if target == ownPid { return Self.ownAppError }
        if stopped { return stopReason }
        if frontmostPid() == target { return nil }
        _ = await activate(target, haltCheck)
        if stopped { return stopReason }
        guard frontmostPid() == target else {
            return "Could not bring the target app to the front; nothing was typed."
        }
        return nil
    }

    /// I5: the app the map was perceived from must still be the target.
    private func samePerceivedApp(_ registry: ElementRegistry) -> RefusalError? {
        guard let perceived = registry.perceivedPid, let now = targetPid(), now == perceived else {
            return RefusalError("Another app came to the front since the screen was read; nothing was done. "
                + "Re-read the screen before acting.", .notFound)
        }
        return nil
    }

    /// I3: keyboard events must never reach this app.
    private func keyboardIsSafe() async -> String? {
        if await ourWindowIsKey() { return Self.ownAppError }
        if stopped { return stopReason }                     // after the MainActor hop
        if let focused = ax.focusedElement(), ax.pid(of: focused) == ownPid { return Self.ownAppError }
        return nil
    }

    // MARK: Dispatch

    private func run(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        if stopped { return haltedResult(.neutral) }
        let pointBased = r.point != nil || r.toPoint != nil
        if r.type == "key" || r.type == "type_text" || (pointBased && ["click", "double_click", "right_click",
                                                                         "scroll", "drag"].contains(r.type)) {
            if let stale = samePerceivedApp(registry) { return refused(stale, used: r.type == "type_text" ? "ax" : "events") }
        }
        switch r.type {
        case "click", "double_click", "right_click": return await click(r, registry: registry)
        case "type_text": return await typeText(r, registry: registry)
        case "select_text": return await selectText(r, registry: registry)
        case "read_text", "edit_text": return await documentText(r, registry: registry)
        case "set_value": return await setValue(r, registry: registry)
        case "key": return await key(r)
        case "scroll": return await scroll(r, registry: registry)
        case "drag": return await drag(r, registry: registry)
        case "open_app":
            if stopped { return haltedResult(.neutral) }
            if let err = await openApp(r.name ?? "", haltCheck) { return RunResult(outcome: .failed(err, .neutral), used: "ax") }
            return RunResult(outcome: .done(.neutral), used: "ax")
        case "focus_window": return await focusWindow(r)
        case "navigate":
            guard let url = NavigateURLPolicy.validatedURL(r.url ?? "") else {
                return RunResult(outcome: .refused("Only http or https addresses with a host can be opened; nothing was done.",
                                                   .neutral), used: "ax")
            }
            if stopped { return haltedResult(.neutral) }
            return await openURL(url, haltCheck)
                ? RunResult(outcome: .done(.neutral), used: "ax")
                : RunResult(outcome: .failed("The address could not be opened.", .neutral), used: "ax")
        case "run_shell":
            let command = r.command ?? ""
            // K2: checked BEFORE the approval is used up.
            if stopped { return haltedResult(.neutral) }
            // R75: the approval covers this command with exactly these rights.
            guard shellLatch.consume(command, rights: r.shellRights) else {
                return RunResult(outcome: .refused("This command was not approved by the owner on screen; nothing was run.",
                                                   .neutral), used: "ax")
            }
            // S7: the chat shell's engine, sandbox and checks; the latch and the
            // 60 s cap / act expiry (Ruling 111) are unchanged.
            let shell = await runShell(LiveShellRun(command: command, sandbox: Self.actShell,
                                                    rights: r.shellRights, timeout: Self.shellTimeout()), haltCheck)
            if let err = shell.error {
                // Killed at the act's expiry (Ruling 111): say so, not "timed out".
                return RunResult(outcome: .failed(expired ? Self.shellExpiredError : err, .neutral), used: "ax",
                                 output: shell.output, shellReport: shell.report)
            }
            return RunResult(outcome: .done(.neutral), used: "ax", output: shell.output ?? "",
                             shellReport: shell.report)
        case "wait":
            do { try await sleep(r.ms ?? 0) } catch {
                return RunResult(outcome: .failed("Stopped while waiting.", .neutral), used: "ax")
            }
            return RunResult(outcome: .done(.neutral), used: "ax")
        default:
            return RunResult(outcome: .refused("Unknown action \"\(r.type)\"; nothing was done.", .neutral), used: "ax")
        }
    }

    private func refused(_ e: RefusalError, used: String) -> RunResult {
        RunResult(outcome: .refused(e.text, e.precheck), used: used)
    }

    // MARK: Click

    private func click(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        let count = r.type == "double_click" ? 2 : 1
        let button: CGMouseButton = r.type == "right_click" ? .right : .left
        if let id = r.elementId {
            let axAction = r.type == "click" ? kAXPressAction : (r.type == "right_click" ? kAXShowMenuAction : nil)
            let target: Target
            switch await resolve(id, expectRole: r.expectRole, expectLabel: r.expectLabel, registry: registry) {
            case let .success(t): target = t
            case let .failure(e): return refused(e, used: axAction == nil ? "events" : "ax")
            }
            if stopped { return haltedResult(target.precheck) }
            if let axAction, target.now.actions.contains(axAction as String) {
                let err = axPerform(axAction as String, on: target.element)
                // Never retry with events after an AX attempt (double action).
                if err == .cannotComplete { return busy(target.precheck) }
                guard err == .success else {
                    return RunResult(outcome: .failed("The app did not accept the press (AX error \(err.rawValue)); "
                        + "nothing else was tried. Re-read the screen.", target.precheck), used: "ax")
                }
                return RunResult(outcome: .done(target.precheck), used: "ax",
                                 after: AXElementMapBuilder.describe(target.element, id: id, reader: reader))
            }
            let point = target.centre
            if let err = await checkPoint(point, expecting: ax.pid(of: target.element)) {
                return RunResult(outcome: .refused(err, target.precheck), used: "events")
            }
            if stopped { return haltedResult(target.precheck, used: "events") }
            postClick(at: point, button: button, count: count)
            return RunResult(outcome: .done(target.precheck), used: "events",
                             after: AXElementMapBuilder.describe(target.element, id: id, reader: reader))
        }
        guard let point = r.point else {
            return RunResult(outcome: .refused("A click needs an element or a point; nothing was done.", .neutral), used: "events")
        }
        if let err = await checkPoint(point, expecting: nil) {
            return RunResult(outcome: .refused(err, .neutral), used: "events")
        }
        if stopped { return haltedResult(.neutral, used: "events") }
        postClick(at: point, button: button, count: count)
        return RunResult(outcome: .done(.neutral), used: "events")
    }

    private func postClick(at point: CGPoint, button: CGMouseButton, count: Int) {
        let source = SyntheticEvents.makeSource()
        let (down, up): (CGEventType, CGEventType) = button == .right
            ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        CursorRestorer(cursor: cursor).preserving {
            for i in 1...max(1, count) {
                guard let d = SyntheticEvents.mouse(down, at: point, button: button, clickState: Int64(i), source: source),
                      post(d) else { return }
                if let u = SyntheticEvents.mouse(up, at: point, button: button, clickState: Int64(i), source: source) {
                    release(u)
                }
            }
        }
    }

    // MARK: Text

    private func typeText(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        let text = r.text ?? ""
        var element: AXUIElement
        var id: Int?
        var now: LiveElement?
        var pre = Precheck.neutral
        if let eid = r.elementId {
            switch await resolve(eid, expectRole: r.expectRole, expectLabel: r.expectLabel, registry: registry) {
            case let .success(t): element = t.element; id = eid; now = t.now; pre = t.precheck
            case let .failure(e): return refused(e, used: "ax")
            }
        } else {
            if let point = r.point {
                return await typeAtPoint(point, r, registry: registry)
            }
            // Ruling 13: no element_id types into the focused element.
            guard let focused = ax.focusedElement() else {
                return RunResult(outcome: .failed("No text field has keyboard focus; nothing was typed.", pre), used: "ax")
            }
            if ax.pid(of: focused) == ownPid { return RunResult(outcome: .refused(Self.ownAppError, pre), used: "ax") }
            element = focused
            if r.point == nil {
                // I4: anchored to the element that had focus when the screen was
                // read: same element, same role and label, not a password field.
                let moved = "The keyboard focus is not where it was when the screen was read; nothing was typed. "
                    + "Re-read the screen before acting."
                guard idsCurrent(registry), let snap = registry.focusedSnapshot(), let snapElement = registry.resolve(snap.id),
                      CFEqual(snapElement, focused),
                      let current = AXElementMapBuilder.describe(focused, id: snap.id, reader: reader),
                      current.role == snap.role, current.label == snap.label, !current.secure else {
                    return RunResult(outcome: .refused(moved, .notFound), used: "ax")
                }
                id = snap.id
                now = current
            } else {
                id = registry.id(of: focused)
                now = AXElementMapBuilder.describe(focused, id: id ?? 0, reader: reader)
                guard now != nil else {
                    return RunResult(outcome: .refused("The focused element can't be read; nothing was typed.", .notFound),
                                     used: "ax")
                }
            }
        }
        return await typeInto(element, id: id, now: now, pre: pre, r)
    }

    /// Types `r.text` into `element` with `r.mode` (AX first, events otherwise).
    private func typeInto(_ element: AXUIElement, id: Int?, now: LiveElement?, pre: Precheck,
                          _ r: ActRequest) async -> RunResult {
        var text = r.text ?? ""
        // Ruling 92: only a multi-line field (AXTextArea) gets Return/Tab in
        // the middle of the text. Anywhere else (text field, combo box, web
        // input, unknown) a Return submits and a Tab moves on, so typing goes
        // up to and including the FIRST Return/Tab and stops there; the model
        // re-reads the screen and plans the rest.
        var terminator: String?
        if now?.role != (kAXTextAreaRole as String),
           let i = text.firstIndex(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" || $0 == "\t" }) {
            terminator = String(text[i])
            text = String(text[..<i])
        }
        // Unknown = secure (fail closed): no value or range is ever read.
        let secure = now?.secure ?? true
        var used = "ax"
        var done = false
        if stopped { return haltedResult(pre) }

        switch r.mode {
        case "replace_all":
            if ax.isSettable(kAXValueAttribute, on: element) {
                let e = axSet(kAXValueAttribute, to: text as NSString, on: element)
                if e == .cannotComplete { return busy(pre) }
                done = e == .success
            }
            if !done {
                if let failure = await typeWithEvents(text, into: element, secure: secure, selectAll: true, pre: pre) {
                    return failure
                }
                used = "events"; done = true
            }
        case "replace_selection":
            if ax.isSettable(kAXSelectedTextAttribute, on: element) {
                let e = axSet(kAXSelectedTextAttribute, to: text as NSString, on: element)
                if e == .cannotComplete { return busy(pre) }
                done = e == .success
            }
            if !done {
                if let failure = await typeWithEvents(text, into: element, secure: secure, pre: pre) { return failure }
                used = "events"; done = true
            }
        default: // insert
            var collapseWithArrow = false
            if !secure, let range = AXElementMapBuilder.range(ax.copy(kAXSelectedTextRangeAttribute, of: element)) {
                var caretOK = true
                if range[1] > 0 {
                    var caret = CFRange(location: range[0] + range[1], length: 0)
                    if let v = AXValueCreate(.cfRange, &caret) {
                        let e = axSet(kAXSelectedTextRangeAttribute, to: v, on: element)
                        if e == .cannotComplete { return busy(pre) }
                        caretOK = e == .success
                    } else { caretOK = false }
                    collapseWithArrow = !caretOK
                }
                if caretOK, ax.isSettable(kAXSelectedTextAttribute, on: element) {
                    let e = axSet(kAXSelectedTextAttribute, to: text as NSString, on: element)
                    if e == .cannotComplete { return busy(pre) }
                    done = e == .success
                }
            }
            if !done {
                if let failure = await typeWithEvents(text, into: element, secure: secure, collapseFirst: collapseWithArrow,
                                                      pre: pre) {
                    return failure
                }
                used = "events"; done = true
            }
        }
        if let terminator {
            // The Return/Tab is always a key press; the field is re-checked
            // first. The prefix is already in the field: the reply says so.
            let entered = text.utf16.count
            if let failure = await typeWithEvents(terminator, into: element, secure: secure, alreadyEntered: entered,
                                                  pre: pre) { return failure }
            let typedChars = entered + terminator.utf16.count
            return RunResult(outcome: .failed("stopped at Return/Tab after \(typedChars) characters — the rest was not typed",
                                              pre), used: "events", typedChars: typedChars)
        }
        let after = id.flatMap { AXElementMapBuilder.describe(element, id: $0, reader: reader) }
        return RunResult(outcome: .done(pre), used: used, after: after)
    }

    /// X1: click at `point`, then type only if the keyboard focus landed on a
    /// readable, non-password element of the target app that is (or contains)
    /// the element under the point and still matches what the map listed.
    private func typeAtPoint(_ point: CGPoint, _ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        // 1. Pre-check the point and the mapped element under it.
        if let err = await checkPoint(point, expecting: nil) {
            return RunResult(outcome: .refused(err, .neutral), used: "events")
        }
        guard let target = targetPid() else {
            return RunResult(outcome: .refused("There is no app to type into; nothing was done.", .notFound), used: "events")
        }
        guard idsCurrent(registry) else {
            return RunResult(outcome: .refused(Self.staleIdsError, .notFound), used: "events")
        }
        if let mapped = registry.snapshot(containing: point) {
            guard !mapped.secure else {
                return RunResult(outcome: .refused("The field at that point is a password field; nothing was done.",
                                                   .notFound), used: "events")
            }
            guard let el = registry.resolve(mapped.id),
                  let now = AXElementMapBuilder.describe(el, id: mapped.id, reader: reader),
                  now.role == mapped.role, now.label == mapped.label else {
                return RunResult(outcome: .refused("The element at that point is not the one on the screen that was read; "
                    + "nothing was done. Re-read the screen before acting.", .notFound), used: "events")
            }
        }
        let before = ax.focusedElement()
        // 2. Click.
        if stopped { return haltedResult(.neutral, used: "events") }
        postClick(at: point, button: .left, count: 1)
        // 3. Wait (≤ 300 ms) for the focus to move.
        var focused = ax.focusedElement()
        for _ in 0..<15 {
            if let f = focused, before.map({ !CFEqual($0, f) }) ?? true { break }
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch {
                return RunResult(outcome: .failed("Clicked at the point, but stopped before typing; nothing was typed.",
                                                  .notFound), used: "events")
            }
            focused = ax.focusedElement()
        }
        // 4. Where did the focus land?
        let clickedNothingTyped = "Clicked at (\(Int(point.x)), \(Int(point.y))), but nothing was typed: "
        guard let focused, ax.pid(of: focused) == target,
              let hit = ax.element(at: point, inPid: target), isSelfOrAncestor(focused, of: hit),
              let hitNow = AXElementMapBuilder.describe(hit, id: 0, reader: reader), !hitNow.secure else {
            return RunResult(outcome: .failed(clickedNothingTyped + "the keyboard focus is not on the field at that point "
                + "(clicked, but nothing was typed).", .notFound), used: "events")
        }
        guard idsCurrent(registry) else {
            return RunResult(outcome: .failed(clickedNothingTyped + "the screen was re-read meanwhile "
                + "(clicked, but nothing was typed).", .notFound), used: "events")
        }
        let id = registry.id(of: focused)
        guard let current = AXElementMapBuilder.describe(focused, id: id ?? 0, reader: reader), !current.secure else {
            return RunResult(outcome: .failed(clickedNothingTyped + "the focused field is a password field or can't be read "
                + "(clicked, but nothing was typed).", .notFound), used: "events")
        }
        if let id, let snap = registry.snapshot(id), snap.role != current.role || snap.label != current.label {
            return RunResult(outcome: .failed(clickedNothingTyped + "the focused field changed since the screen was read "
                + "(clicked, but nothing was typed).", .notFound), used: "events")
        }
        // 5. Type into it (same modes as an element target).
        var anchored = r
        anchored.point = nil
        return await typeInto(focused, id: id, now: current, pre: .neutral, anchored)
    }

    private enum Settle { case settled, moved, stopped }

    /// Ruling 92: `.settled` once the pid's focused element has been `element`
    /// on every read for at least 150 ms (polled every 20 ms). Time is counted
    /// as the sleeps actually requested — a lower bound on the real elapsed
    /// time — and the wait also gives up after 500 ms of wall-clock time (slow
    /// AX reads): `.moved`. A halt, cancellation or expiry: `.stopped` (T2:
    /// reported as such, not as "focus moved").
    private func focusSettlesOn(_ element: AXUIElement, pid: pid_t) async -> Settle {
        let (stableMs, budgetMs, pollMs) = (150, 500, 20)
        let started = ContinuousClock.now
        func onAnchor() -> Bool { ax.focusedElement(ofPid: pid).map { CFEqual($0, element) } ?? false }
        var slept = 0
        var anchoredSince: Int? = onAnchor() ? 0 : nil
        if stopped { return .stopped }
        while slept < budgetMs, ContinuousClock.now - started < .milliseconds(budgetMs) {
            do { try await sleep(pollMs) } catch { return .stopped }
            slept += pollMs
            if stopped { return .stopped }
            if onAnchor() {
                let since = anchoredSince ?? slept
                anchoredSince = since
                if slept - since >= stableMs { return .settled }
            } else {
                anchoredSince = nil
            }
        }
        return stopped ? .stopped : .moved
    }

    /// Role or subrole says password field, or can't be read (fail closed).
    private func looksSecure(_ element: AXUIElement) -> Bool {
        guard case let .values(v, errors) = reader.read(element, [kAXRoleAttribute, kAXSubroleAttribute]) else { return true }
        if errors[kAXSubroleAttribute] != nil || errors[kAXRoleAttribute] != nil { return true }
        let secure = AXElementMapBuilder.secureRole
        return (v[kAXRoleAttribute] as? String) == secure || (v[kAXSubroleAttribute] as? String) == secure
    }

    /// `hit` is `element` or one of its descendants (bounded walk up).
    private func isSelfOrAncestor(_ element: AXUIElement, of hit: AXUIElement) -> Bool {
        var node: AXUIElement? = hit
        for _ in 0..<12 {
            guard let n = node else { return false }
            if CFEqual(n, element) { return true }
            node = ax.parent(of: n)
        }
        return false
    }

    private func keyboardRefusal(_ pre: Precheck) -> RunResult {
        RunResult(outcome: .refused("Could not send the keys to the target app; nothing was typed.", pre), used: "events")
    }

    /// Focuses `element` and types `text` as tagged key events. Returns nil
    /// when typed, else the refusal/failure to report. Before any key event:
    /// the element's app is frontmost and none of our windows is key (I3), and
    /// the focus really moved to `element` (I1). Select-all for `replace_all`
    /// goes through `AXSelectedTextRange`, never cmd+A. A halt, cancellation
    /// or expiry (the full `stopped` predicate, R84) stops the typing between
    /// steps AND inside the hop that posts each one.
    ///
    /// `alreadyEntered`: UTF-16 units of the act's text the caller already
    /// entered (an AX-set prefix). Every reply after any text was entered
    /// carries `typed_chars` (UTF-16 units, Return/Tab included) and never
    /// says "nothing was typed" (T3).
    private func typeWithEvents(_ text: String, into element: AXUIElement, secure: Bool, selectAll: Bool = false,
                                collapseFirst: Bool = false, alreadyEntered: Int = 0,
                                pre: Precheck) async -> RunResult? {
        var typed = alreadyEntered
        func fail(_ reason: String) -> RunResult {
            typed == 0
                ? RunResult(outcome: .refused(reason + "; nothing was typed.", pre), used: "events")
                : RunResult(outcome: .failed(reason + "; \(typed) characters were typed before it stopped.", pre),
                            used: "events", typedChars: typed)
        }
        func stoppedResult() -> RunResult {
            if expired { return fail("expired") }
            if halt.isHalted { return fail("Stopped by the owner") }
            return fail("Stopped before the typing finished")
        }
        if stopped { return stoppedResult() }
        let pid = ax.pid(of: element)
        if await ensureKeyboardTarget(pid) != nil {
            return stopped ? stoppedResult() : fail("Could not send the keys to the target app")
        }
        if await keyboardIsSafe() != nil {
            return stopped ? stoppedResult() : fail("The keyboard focus is in the AI Agent app itself")
        }
        // T2: a refused focus write stops the typing (never ignored).
        let focusSet = axSet(kAXFocusedAttribute, to: kCFBooleanTrue, on: element)
        if stopped { return stoppedResult() }
        // A refused write is fine only when the field already has focus
        // (Terminal reports AXFocused as not settable); otherwise stop.
        guard let pid, let focused = ax.focusedElement(ofPid: pid), CFEqual(focused, element) else {
            if focusSet != .success { return fail("Could not focus the target field") }
            return fail("The app did not move the keyboard focus (could not focus the target field)")
        }
        if selectAll {
            // The length is needed for the range, and a secure value is never read.
            let raw = secure ? nil : ax.copy(kAXValueAttribute, of: element)
            let length = ((raw as? String) ?? (raw as? NSAttributedString)?.string).map { ($0 as NSString).length }
            var all = CFRange(location: 0, length: length ?? 0)
            guard let length, let value = AXValueCreate(.cfRange, &all), length >= 0,
                  axSet(kAXSelectedTextRangeAttribute, to: value, on: element) == .success else {
                return stopped ? stoppedResult() : fail("Could not select the field's text to replace it")
            }
        }
        // Build the posting plan: key taps and ≤ 20-unit chunks. Ruling 90:
        // Return (\n, \r, \r\n) and Tab are ALWAYS their own step — never
        // inside a Unicode chunk — so focus can be re-checked after each one.
        // `units`: UTF-16 units of the text each step enters (\r\n is 2).
        enum Step: Sendable { case key(CGKeyCode, units: Int), chunk([UniChar]) }
        var steps: [Step] = collapseFirst ? [.key(124, units: 0)] : []          // right arrow
        var pending: [UniChar] = []
        func flush() {
            var start = 0
            while start < pending.count {
                var end = min(start + 20, pending.count)
                // Never split a surrogate pair across two events.
                if end < pending.count, UTF16.isLeadSurrogate(pending[end - 1]) { end -= 1 }
                steps.append(.chunk(Array(pending[start..<end])))
                start = end
            }
            pending = []
        }
        for character in text {
            switch character {
            case "\n", "\r", "\r\n": flush(); steps.append(.key(36, units: character.utf16.count))   // return
            case "\t": flush(); steps.append(.key(48, units: 1))                                      // tab
            default: pending.append(contentsOf: character.utf16)
            }
        }
        flush()
        // X6: before EVERY step, in one MainActor hop that also posts it: not
        // stopped (halt, cancel, expiry), none of our windows is key and the
        // target is still frontmost.
        enum Hop: Sendable { case posted, stopped, notFrontmost }
        let (events, gate, frontmost, isStopped) = (self.events, self.ourWindowIsKeyNow, self.frontmostPid, self.haltCheck)
        for (index, step) in steps.enumerated() {
            if stopped { return stoppedResult() }
            // The focus must still be on the anchored element, and the element
            // focused NOW must not read as a password field (Ruling 90). A field
            // that was secure from the start (the model typing into a password
            // field it was shown as one) keeps that exemption.
            guard let now = ax.focusedElement(ofPid: pid), CFEqual(now, element), secure || !looksSecure(now) else {
                return fail("Stopped — the keyboard focus moved away from the field")
            }
            let hop: Hop = await MainActor.run {
                if isStopped() { return .stopped }
                guard !gate(), frontmost() == pid else { return .notFrontmost }
                let source = SyntheticEvents.makeSource()
                switch step {
                case let .key(code, _):
                    if let d = SyntheticEvents.key(code, down: true, flags: [], source: source) { events.post(d) }
                    if let u = SyntheticEvents.key(code, down: false, flags: [], source: source) { events.post(u) }
                case let .chunk(units):
                    if let d = SyntheticEvents.unicode(units, down: true, source: source) { events.post(d) }
                    if let u = SyntheticEvents.unicode(units, down: false, source: source) { events.post(u) }
                }
                return .posted
            }
            switch hop {
            case .posted: break
            case .stopped: return stoppedResult()
            case .notFrontmost: return fail("Stopped — focus left the target app")
            }
            switch step {
            case let .chunk(units): typed += units.count
            case let .key(_, units): typed += units
            }
            // Ruling 90/92: Return/Tab can move focus (submit a form, jump to
            // the password field). Before typing more, focus must stay on the
            // anchor for >= 150 ms (polled every 20 ms, at most 500 ms).
            if case let .key(code, _) = step, code == 36 || code == 48, index < steps.count - 1 {
                switch await focusSettlesOn(element, pid: pid) {
                case .settled: break
                case .stopped: return stoppedResult()
                case .moved: return fail("The keyboard focus moved after Return/Tab")
                }
            }
        }
        return nil
    }

    private func tap(_ code: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) {
        guard let d = SyntheticEvents.key(code, down: true, flags: flags, source: source), post(d) else { return }
        if let u = SyntheticEvents.key(code, down: false, flags: flags, source: source) { release(u) }
    }

    private func selectText(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        guard let id = r.elementId else {
            return RunResult(outcome: .refused("select_text needs an element; nothing was done.", .neutral), used: "ax")
        }
        let target: Target
        switch await resolve(id, expectRole: r.expectRole, expectLabel: r.expectLabel, registry: registry) {
        case let .success(t): target = t
        case let .failure(e): return refused(e, used: "ax")
        }
        guard !target.now.secure else {
            return RunResult(outcome: .refused("Text in a password field can't be selected; nothing was done.",
                                               target.precheck), used: "ax")
        }
        // The full value (the map's is capped at 200 characters), read only now
        // that the element is known not to be secure.
        let raw = ax.copy(kAXValueAttribute, of: target.element)
        let full = (raw as? String) ?? (raw as? NSAttributedString)?.string ?? ""
        let range: [Int]
        if let match = r.match {
            guard let found = Self.utf16Range(of: match, in: full) else {
                return RunResult(outcome: .failed("The text \"\(match)\" is not in element \(id); nothing was selected.",
                                                  target.precheck), used: "ax")
            }
            range = found
        } else if let given = r.range {
            guard given[0] + given[1] <= (full as NSString).length else {
                return RunResult(outcome: .failed("That range is outside the text of element \(id); nothing was selected.",
                                                  target.precheck), used: "ax")
            }
            range = given
        } else {
            return RunResult(outcome: .refused("select_text needs match or range; nothing was done.", target.precheck), used: "ax")
        }
        if stopped { return haltedResult(target.precheck) }
        var cf = CFRange(location: range[0], length: range[1])
        guard let value = AXValueCreate(.cfRange, &cf) else {
            return RunResult(outcome: .failed("The app did not accept the selection.", target.precheck), used: "ax")
        }
        let e = axSet(kAXSelectedTextRangeAttribute, to: value, on: target.element)
        if e == .cannotComplete { return busy(target.precheck) }
        guard e == .success else {
            return RunResult(outcome: .failed("The app did not accept the selection.", target.precheck), used: "ax")
        }
        return RunResult(outcome: .done(target.precheck), used: "ax",
                         after: AXElementMapBuilder.describe(target.element, id: id, reader: reader))
    }

    static func documentRevision(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func documentValue(_ element: AXUIElement) -> String? {
        let raw = ax.copy(kAXValueAttribute, of: element)
        let value = (raw as? String) ?? (raw as? NSAttributedString)?.string
        guard let value, value.utf16.count <= 2_000_000 else { return nil }
        return value
    }

    private func documentText(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        guard let id = r.elementId else {
            return RunResult(outcome: .refused("Document action needs a text element", .neutral), used: "ax")
        }
        let target: Target
        switch await resolve(id, expectRole: r.expectRole, expectLabel: r.expectLabel, registry: registry) {
        case let .success(t): target = t
        case let .failure(e): return refused(e, used: "ax")
        }
        let sensitiveLabel = target.now.label.range(
            of: #"\b(password|passcode|cvv|cvc|card number|api key|secret key|recovery phrase|verification code)\b"#,
            options: [.regularExpression, .caseInsensitive]) != nil
        guard !target.now.secure, !sensitiveLabel, ["AXTextArea", "AXTextField", "AXStaticText"].contains(target.now.role) else {
            return RunResult(outcome: .refused("This is not a readable nonsecure text control", target.precheck), used: "ax")
        }
        guard !stopped, let full = documentValue(target.element) else {
            return RunResult(outcome: .refused("Text unavailable or too large; nothing was changed", target.precheck), used: "ax")
        }
        if r.type == "read_text" {
            let start = r.offset, total = full.utf16.count
            guard start <= total else {
                return RunResult(outcome: .refused("Offset is outside the document", target.precheck), used: "ax")
            }
            let units = full.utf16
            let startUTF16 = units.index(units.startIndex, offsetBy: start)
            guard let startIndex = String.Index(startUTF16, within: full) else {
                return RunResult(outcome: .refused("Offset splits a Unicode character; use the previous next_offset", target.precheck), used: "ax")
            }
            var end = min(total, start + r.length)
            // Never cut a surrogate pair or extended grapheme at the chunk boundary.
            var endIndex = String.Index(units.index(units.startIndex, offsetBy: end), within: full)
            while end > start && endIndex == nil {
                end -= 1
                endIndex = String.Index(units.index(units.startIndex, offsetBy: end), within: full)
            }
            guard let endIndex,
                  end > start || start == total else {
                return RunResult(outcome: .refused("Offset splits a Unicode character; use the previous next_offset", target.precheck), used: "ax")
            }
            return RunResult(outcome: .done(target.precheck), used: "ax", document: [
                "text": String(full[startIndex..<endIndex]), "offset": start, "next_offset": end, "total_utf16": total,
                "revision": Self.documentRevision(full), "complete": end == total
            ])
        }
        guard target.now.role == "AXTextArea", let match = r.match, let replacement = r.text,
              r.revision == Self.documentRevision(full),
              ax.isSettable(kAXSelectedTextRangeAttribute, on: target.element),
              ax.isSettable(kAXSelectedTextAttribute, on: target.element) else {
            return RunResult(outcome: .refused("Revision changed or exact editing is unsupported; nothing was changed", target.precheck), used: "ax")
        }
        let ns = full as NSString
        let found = ns.range(of: match, options: .literal)
        guard found.location != NSNotFound else {
            return RunResult(outcome: .refused("Exact text was not found; nothing was changed", target.precheck), used: "ax")
        }
        let tailStart = found.location + 1
        guard ns.range(of: match, options: .literal, range: NSRange(location: tailStart, length: ns.length - tailStart)).location == NSNotFound,
              Range(found, in: full) != nil else {
            return RunResult(outcome: .refused("Text match is ambiguous; nothing was changed", target.precheck), used: "ax")
        }
        let expected = ns.replacingCharacters(in: found, with: replacement)
        guard expected.utf16.count <= 2_000_000, !stopped,
              documentValue(target.element) == full else {
            return RunResult(outcome: .refused("Document changed before selection; nothing was changed", target.precheck), used: "ax")
        }
        var cfRange = CFRange(location: found.location, length: found.length)
        guard let selection = AXValueCreate(.cfRange, &cfRange),
              axSet(kAXSelectedTextRangeAttribute, to: selection, on: target.element) == .success else {
            return RunResult(outcome: .refused("Exact selection was refused; no text was changed", target.precheck), used: "ax")
        }
        var selected = CFRange()
        let rawSelection = ax.copy(kAXSelectedTextRangeAttribute, of: target.element)
        guard let rawSelection, CFGetTypeID(rawSelection) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(rawSelection, to: AXValue.self), .cfRange, &selected),
              selected.location == found.location, selected.length == found.length,
              !stopped, documentValue(target.element) == full else {
            return RunResult(outcome: .refused("Selection or revision changed; no text was changed", target.precheck), used: "ax")
        }
        // Use only the app's native selection edit. Never flatten AXValue or post keys.
        let write = axSet(kAXSelectedTextAttribute, to: replacement as NSString, on: target.element)
        guard write == .success, documentValue(target.element) == expected else {
            return RunResult(outcome: .failed("outcome_unknown: replacement could not be verified; do not replay it", target.precheck), used: "ax")
        }
        let end = found.location + replacement.utf16.count
        return RunResult(outcome: .done(target.precheck), used: "ax", document: [
            "text": replacement, "offset": found.location, "next_offset": end,
            "total_utf16": expected.utf16.count, "revision": Self.documentRevision(expected),
            "complete": end == expected.utf16.count
        ])
    }

    /// `[location, length]` of the first `needle` in `haystack`, in UTF-16 units (C6).
    static func utf16Range(of needle: String, in haystack: String) -> [Int]? {
        guard !needle.isEmpty else { return nil }
        let r = (haystack as NSString).range(of: needle, options: .literal)
        return r.location == NSNotFound ? nil : [r.location, r.length]
    }

    /// Undo support: put an element's value back.
    private func setValue(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        guard let id = r.elementId else {
            return RunResult(outcome: .refused("set_value needs an element; nothing was done.", .neutral), used: "ax")
        }
        let target: Target
        switch await resolve(id, expectRole: r.expectRole, expectLabel: r.expectLabel, registry: registry) {
        case let .success(t): target = t
        case let .failure(e): return refused(e, used: "ax")
        }
        guard !target.now.secure else {
            return RunResult(outcome: .refused("A password field's value can't be set; nothing was done.", target.precheck),
                             used: "ax")
        }
        if stopped { return haltedResult(target.precheck) }
        let e = axSet(kAXValueAttribute, to: (r.text ?? "") as NSString, on: target.element)
        if e == .cannotComplete { return busy(target.precheck) }
        guard e == .success else {
            return RunResult(outcome: .failed("The app did not accept the new value.", target.precheck), used: "ax")
        }
        return RunResult(outcome: .done(target.precheck), used: "ax",
                         after: AXElementMapBuilder.describe(target.element, id: id, reader: reader))
    }

    // MARK: Keys, scroll, drag

    private func key(_ r: ActRequest) async -> RunResult {
        // X4: bring the target forward FIRST, then read the layout of the input
        // source that is active for it, then resolve the combo.
        if let err = await ensureKeyboardTarget(nil) { return RunResult(outcome: .refused(err, .neutral), used: "events") }
        if let unsafe = await keyboardIsSafe() { return RunResult(outcome: .refused(unsafe, .neutral), used: "events") }
        guard let combo = await SyntheticEvents.resolve(r.combo ?? "", layout: keyboard) else {
            return RunResult(outcome: .refused("That key is not available (key not available on this keyboard layout); "
                + "nothing was done.", .neutral), used: "events")
        }
        if stopped { return haltedResult(.neutral, used: "events") }
        tap(combo.keyCode, flags: combo.flags, source: SyntheticEvents.makeSource())
        return RunResult(outcome: .done(.neutral), used: "events")
    }

    /// Element centre or explicit point, pre-checked.
    private func point(elementId: Int?, point: CGPoint?, expectRole: String?, expectLabel: String?,
                       registry: ElementRegistry) async -> Result<(CGPoint, Target?), RefusalError> {
        if let id = elementId {
            switch await resolve(id, expectRole: expectRole, expectLabel: expectLabel, registry: registry) {
            case let .success(t):
                if let err = await checkPoint(t.centre, expecting: ax.pid(of: t.element)) {
                    return .failure(.init(err, t.precheck))
                }
                return .success((t.centre, t))
            case let .failure(e): return .failure(e)
            }
        }
        guard let point else { return .failure(.init("This action needs an element or a point; nothing was done.", .neutral)) }
        if let err = await checkPoint(point, expecting: nil) { return .failure(.init(err, .neutral)) }
        return .success((point, nil))
    }

    private func scroll(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        let at: CGPoint, target: Target?
        switch await point(elementId: r.elementId, point: r.point, expectRole: r.expectRole,
                           expectLabel: r.expectLabel, registry: registry) {
        case let .success((p, t)): at = p; target = t
        case let .failure(e): return refused(e, used: "events")
        }
        let n = Int32(r.amount)
        let (v, h): (Int32, Int32) = switch r.direction {
        case "up": (n, 0)
        case "down": (-n, 0)
        case "left": (0, n)
        default: (0, -n)
        }
        if stopped { return haltedResult(target?.precheck ?? .neutral, used: "events") }
        let source = SyntheticEvents.makeSource()
        CursorRestorer(cursor: cursor).preserving {
            guard !stopped else { return }   // no warp once stopped (halt, cancel or expiry)
            cursor.warp(to: at)   // scroll goes to the window under the pointer
            if let e = SyntheticEvents.scroll(lines: v, horizontal: h, at: at, source: source) { post(e) }
        }
        let pre = target?.precheck ?? .neutral
        let after = target.flatMap { AXElementMapBuilder.describe($0.element, id: $0.id, reader: reader) }
        return RunResult(outcome: .done(pre), used: "events", after: after)
    }

    private func drag(_ r: ActRequest, registry: ElementRegistry) async -> RunResult {
        let from: CGPoint, target: Target?
        switch await point(elementId: r.elementId, point: r.point, expectRole: r.expectRole,
                           expectLabel: r.expectLabel, registry: registry) {
        case let .success((p, t)): from = p; target = t
        case let .failure(e): return refused(e, used: "events")
        }
        let pre = target?.precheck ?? .neutral
        let to: CGPoint
        switch await point(elementId: r.toElementId, point: r.toPoint, expectRole: r.expectToRole,
                           expectLabel: r.expectToLabel, registry: registry) {
        case let .success((p, _)): to = p
        case let .failure(e): return RunResult(outcome: .refused("Destination: " + e.text, pre), used: "events")
        }
        if stopped { return haltedResult(pre, used: "events") }
        let source = SyntheticEvents.makeSource()
        // X7: on cancellation the button is released where the pointer IS (the
        // last posted point), never at the destination.
        let cancelled: Bool = CursorRestorer(cursor: cursor).preserving {
            var pressed = false
            if let e = SyntheticEvents.mouse(.leftMouseDown, at: from, button: .left, source: source) { pressed = post(e) }
            var last = from
            var stopped = false
            let steps = 10
            for i in 1...steps {
                // Checked BEFORE each move (halt, cancel or expiry, T2): a
                // stop after the final move still releases at the destination
                // the pointer is already on, and that drop is reported as done.
                if self.stopped { stopped = true; break }
                let t = CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                // The release lands on the last point actually posted.
                if let e = SyntheticEvents.mouse(.leftMouseDragged, at: p, button: .left, source: source), post(e) {
                    last = p
                } else {
                    stopped = true; break
                }
                if i < steps { usleep(8_000) }
            }
            let release = stopped ? last : to
            if pressed, let e = SyntheticEvents.mouse(.leftMouseUp, at: release, button: .left, source: source) {
                self.release(e)
            }
            return stopped
        }
        if cancelled {
            let why = expired ? "expired during the drag" : "Stopped during drag"
            return RunResult(outcome: .failed("\(why); the item was not dropped at the destination.", pre), used: "events")
        }
        let after = target.flatMap { AXElementMapBuilder.describe($0.element, id: $0.id, reader: reader) }
        return RunResult(outcome: .done(pre), used: "events", after: after)
    }

    // MARK: Windows

    private func focusWindow(_ r: ActRequest) async -> RunResult {
        let name = r.name ?? ""
        guard let pid = findApp(name) else {
            return RunResult(outcome: .failed("\"\(name)\" is not running.", .neutral), used: "ax")
        }
        if pid == ownPid { return RunResult(outcome: .refused(Self.ownAppError, .neutral), used: "ax") }
        guard await activate(pid, haltCheck) else {
            return RunResult(outcome: .failed("Could not bring \"\(name)\" to the front.", .neutral), used: "ax")
        }
        guard let title = r.title, !title.isEmpty else { return RunResult(outcome: .done(.neutral), used: "ax") }
        for window in ax.windows(ofPid: pid) {
            let t = (AXElementMapBuilder.values(reader.read(window, [kAXTitleAttribute]))[kAXTitleAttribute] as? String) ?? ""
            guard t.localizedCaseInsensitiveContains(title) else { continue }
            let raised = axPerform(kAXRaiseAction, on: window)
            let main = axSet(kAXMainAttribute, to: kCFBooleanTrue, on: window)
            if raised == .cannotComplete || main == .cannotComplete { return busy(.neutral) }
            guard raised == .success || main == .success else {
                return RunResult(outcome: .failed("The window \"\(title)\" could not be brought forward.", .neutral), used: "ax")
            }
            return RunResult(outcome: .done(.neutral), used: "ax")
        }
        return RunResult(outcome: .failed("\"\(name)\" has no window titled \"\(title)\".", .neutral), used: "ax")
    }

    // MARK: Live system helpers

    /// Brings `pid` forward. Aborts (false) the moment `isHalted` is true or
    /// the task is cancelled; never activates anything once halted.
    /// `frontmost` / `activateNow` are seams (tests never activate anything);
    /// `activateNow` asks the app to come forward and is false when there is
    /// no such app.
    static func activateApp(
        _ pid: pid_t, isHalted: @Sendable () -> Bool,
        frontmost: @Sendable () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        activateNow: @Sendable (pid_t) -> Bool = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            _ = app.activate()
            return true
        }
    ) async -> Bool {
        guard !isHalted(), !Task.isCancelled else { return false }
        guard activateNow(pid) else { return false }
        for _ in 0..<20 {
            if isHalted() || Task.isCancelled { return false }
            if frontmost() == pid { return true }
            do { try await Task.sleep(nanoseconds: 25_000_000) } catch { return false }
        }
        return !isHalted() && frontmost() == pid
    }

    /// `navigate`: opens `url` in the default browser. The halt is checked
    /// INSIDE the main-actor hop, immediately before `NSWorkspace.open` (Q1).
    static func openInWorkspace(_ url: URL, isHalted: @escaping @Sendable () -> Bool) async -> Bool {
        await MainActor.run {
            guard !isHalted(), !Task.isCancelled else { return false }
            return NSWorkspace.shared.open(url)
        }
    }

    static let stoppedOpenError = "Stopped by the owner — nothing was opened."

    static func runningApp(named name: String) -> pid_t? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        return NSWorkspace.shared.runningApplications.first {
            $0.localizedName?.caseInsensitiveCompare(wanted) == .orderedSame || $0.bundleIdentifier == wanted
        }?.processIdentifier
    }

    /// The folders apps may be opened from. A resolved app must sit DIRECTLY
    /// inside one of them (after resolving symlinks).
    static var appDirectories: [URL] {
        ["/Applications", "/System/Applications", "/System/Applications/Utilities",
         // Safari's /Applications entry links here on current macOS. Keep the
         // resolved-parent check: this adds only Apple's system app directory,
         // never arbitrary destinations of symlinks in /Applications.
         "/System/Cryptexes/App/System/Applications",
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// System apps outside the app folders that open_app may still open, each by its exact
    /// bundle path. Only Finder: it lives in /System/Library/CoreServices next to things the
    /// agent must never launch (System Events, Installer, …), so that folder is never searched.
    static var explicitSystemApps: [URL] {
        [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)]
    }

    /// Ruling 55c: roots whose direct subfolders may also hold apps (one level,
    /// e.g. `/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app`).
    static var nestedAppRoots: [URL] {
        ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Never open this app itself (by bundle URL or bundle id).
    static func isAllowedAppURL(_ url: URL, ownBundleURL: URL, ownBundleID: String?, bundleID: String?) -> Bool {
        let real = url.standardizedFileURL.resolvingSymlinksInPath().path
        if real == ownBundleURL.standardizedFileURL.resolvingSymlinksInPath().path { return false }
        if let ownBundleID, let bundleID, ownBundleID == bundleID { return false }
        return true
    }

    /// An app name from the model is never used to build a path. It must not
    /// contain a path separator, `..`, a control character, or start with `.`.
    /// Python `actions.MAX_APP_NAME_CHARS`.
    static let maxAppNameChars = 100

    static func isSafeAppName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= maxAppNameChars, !trimmed.hasPrefix("."),
              !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains("..") else { return false }
        return !trimmed.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// Resolves `name` to an app bundle without ever building a path from it:
    /// (a) as a bundle identifier through LaunchServices, or (b) by enumerating
    /// the `.app` bundles in `dirs` and matching their file name,
    /// `CFBundleName` or `CFBundleDisplayName` exactly (case-insensitive).
    /// Either way the bundle must resolve directly inside one of `dirs`, or be exactly one of
    /// `explicitApps` (matched by its own names; its folder is never searched).
    static func resolveApp(
        named name: String, in dirs: [URL], nestedIn nestedRoots: [URL] = [], explicitApps: [URL] = [],
        bundleLookup: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> URL? {
        guard isSafeAppName(name) else { return nil }
        let wanted = name.trimmingCharacters(in: .whitespaces)
        func real(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }
        let allowed = Set(dirs.map(real))
        let roots = Set(nestedRoots.map(real))
        let explicit = Set(explicitApps.map(real))
        func inside(_ url: URL) -> URL? {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.pathExtension == "app" else { return nil }
            if explicit.contains(resolved.path) { return resolved }
            let parent = resolved.deletingLastPathComponent()
            if allowed.contains(parent.path) { return resolved }
            // One subfolder level below a nested root (Ruling 55c).
            if roots.contains(parent.deletingLastPathComponent().path) { return resolved }
            return nil
        }
        if let byID = bundleLookup(wanted), let ok = inside(byID) { return ok }
        let fm = FileManager.default
        var folders = dirs
        for root in nestedRoots {
            let subs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            folders += subs.filter { $0.pathExtension != "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        }
        func matches(_ app: URL) -> Bool {
            let info = Bundle(url: app)?.infoDictionary
                ?? NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
            let names = [app.deletingPathExtension().lastPathComponent,
                         info?["CFBundleName"] as? String, info?["CFBundleDisplayName"] as? String]
            return names.contains(where: { $0?.caseInsensitiveCompare(wanted) == .orderedSame })
        }
        for dir in folders {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for app in items where app.pathExtension == "app" {
                guard matches(app) else { continue }
                if let ok = inside(app) { return ok }
            }
        }
        // Explicitly allowed apps: only those exact bundles (never their folders).
        for app in explicitApps where fm.fileExists(atPath: app.path) && matches(app) {
            if let ok = inside(app) { return ok }
        }
        return nil
    }

    /// `directories` / `nestedRoots` / `open` are seams (tests never launch anything).
    static func launchApp(
        named name: String, isHalted: @Sendable () -> Bool,
        directories: [URL] = appDirectories, nestedRoots: [URL] = nestedAppRoots,
        explicitApps: [URL] = explicitSystemApps,
        open: @Sendable (URL) async throws -> Void = { url in
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    ) async -> String? {
        if isHalted() || Task.isCancelled { return stoppedOpenError }
        guard isSafeAppName(name) else { return "That is not a valid app name; nothing was opened." }
        guard let url = resolveApp(named: name, in: directories, nestedIn: nestedRoots,
                                   explicitApps: explicitApps) else {
            return "No app named \"\(name.trimmingCharacters(in: .whitespaces))\" was found in the Applications folders."
        }
        guard isAllowedAppURL(url, ownBundleURL: Bundle.main.bundleURL, ownBundleID: Bundle.main.bundleIdentifier,
                              bundleID: Bundle(url: url)?.bundleIdentifier) else {
            return "The AI Agent app can't open itself; nothing was opened."
        }
        // Q1: the last check before anything is launched.
        if isHalted() || Task.isCancelled { return stoppedOpenError }
        do {
            try await open(url)
            return nil
        } catch {
            return "\"\(name)\" could not be opened: \(error.localizedDescription)"
        }
    }

    /// Topmost on-screen window at `point` that is not ours (window metadata
    /// only, no pixels): its owner pid, or nil when there is none.
    static func topWindowOwner(at point: CGPoint) -> pid_t? {
        let me = ProcessInfo.processInfo.processIdentifier
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for w in info {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point) else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            return pid
        }
        return nil
    }
}

/// This app's own interactive windows (chat, overlay control bar, guard card).
@MainActor
enum OwnWindows {
    /// One entry of the CG window list (front to back).
    struct CGWindowInfo: Sendable, Equatable {
        let number: Int
        let ownerPid: pid_t
        let bounds: CGRect
        let alpha: Double
    }

    /// X8: true when the topmost visible window at `point` is ours. The
    /// overlay panel (its window numbers) is skipped where it is
    /// click-through (`overlayInteractive == false`).
    nonisolated static func topWindowIsOurs(at point: CGPoint, windows: [CGWindowInfo], ownPid: pid_t,
                                            overlayWindowNumbers: Set<Int>, overlayInteractive: Bool) -> Bool {
        for w in windows where w.alpha > 0 && w.bounds.contains(point) {
            guard w.ownerPid == ownPid else { return false }
            if overlayWindowNumbers.contains(w.number) && !overlayInteractive { continue }
            return true
        }
        return false
    }

    /// The on-screen windows, front to back (window metadata only).
    nonisolated static func cgWindows(ownPid: pid_t = ProcessInfo.processInfo.processIdentifier) -> [CGWindowInfo] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return parseWindows(info, ownPid: ownPid)
    }

    /// An entry that can't be read counts as an unknown window of OURS,
    /// covering everything, on top (fail closed).
    nonisolated static func parseWindows(_ info: [[String: Any]], ownPid: pid_t) -> [CGWindowInfo] {
        info.map { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32,
                  let number = w[kCGWindowNumber as String] as? Int,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else {
                return CGWindowInfo(number: -1, ownerPid: ownPid, bounds: .infinite, alpha: 1)
            }
            return CGWindowInfo(number: number, ownerPid: pid, bounds: bounds,
                                alpha: (w[kCGWindowAlpha as String] as? Double) ?? 1)
        }
    }

    /// True when `point` (global, top-left origin) is on a window of this app
    /// that would receive a click there. For titled windows the hit test runs
    /// on the theme frame, so the title bar, toolbar and traffic lights count
    /// as ours (I9). Borderless panels (the overlay) are hit-tested through
    /// their content view only, so they stay click-through outside their
    /// controls. Any of our interactive windows under the point counts,
    /// whatever its z-order (fail safe).
    static func interactive(at point: CGPoint, windows: [NSWindow]? = nil, requireVisible: Bool = true) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        let appKitPoint = NSPoint(x: point.x, y: primary.frame.height - point.y)
        for window in windows ?? (NSApp?.windows ?? []) {
            if requireVisible, !window.isVisible || window.alphaValue <= 0 { continue }
            guard !window.ignoresMouseEvents, window.frame.contains(appKitPoint) else { continue }
            let local = window.convertPoint(fromScreen: appKitPoint)       // window coordinates
            guard let content = window.contentView else { return true }
            let root: NSView = window.styleMask.contains(.titled) ? (content.superview ?? content) : content
            // hitTest takes a point in the view's superview's coordinates.
            let probe = root.superview?.convert(local, from: nil) ?? local
            if root.hitTest(probe) != nil { return true }
        }
        return false
    }
}

// MARK: - Payload

/// A validated `act` ActionPayload (C3 + Rulings 6, 10, 11, 13). The payload is
/// untrusted: anything malformed is rejected before it can run.
struct ActRequest {
    var type = ""
    var elementId: Int?
    var expectRole: String?
    var expectLabel: String?
    var point: CGPoint?
    var text: String?
    var mode = "insert"
    var match: String?
    var range: [Int]?
    var combo: String?
    var direction = "down"
    var amount = 3
    var toElementId: Int?
    var expectToRole: String?
    var expectToLabel: String?
    var toPoint: CGPoint?
    var name: String?
    var title: String?
    var url: String?
    var command: String?
    /// `run_shell`: the rights the backend's classifier gave this run (R75).
    var shellRights: ShellRunRights = .none
    var ms: Int?
    var offset = 0
    var length = 4000
    var revision: String?

    struct Invalid: Error { let text: String }

    /// At most 10 000 UTF-16 units: Python `actions.MAX_TYPE_TEXT_UNITS`
    /// (Ruling 66).
    static let maxTextUTF16 = 10_000

    static let types: Set<String> = [
        "click", "double_click", "right_click", "type_text", "select_text", "key", "scroll", "drag",
        "open_app", "focus_window", "navigate", "run_shell", "wait", "set_value",
        "read_text", "edit_text",
    ]

    static func parse(_ a: [String: Any]) -> Result<ActRequest, Invalid> {
        do { return .success(try parseOrThrow(a)) } catch let e as Invalid { return .failure(e) } catch {
            return .failure(Invalid(text: "The action was malformed; nothing was done."))
        }
    }

    /// Ruling 92: what `type_text` refuses (nothing is typed).
    static let textControlError = "text contains control characters"

    /// Ruling 92: no control (Cc) scalar except Tab, Line Feed and Carriage
    /// Return (\r\n is one Return), and none of NEL, LINE / PARAGRAPH
    /// SEPARATOR, VT, FF (VT, FF and NEL are Cc too; listed for clarity).
    static func isTypeableText(_ text: String) -> Bool {
        let refused: Set<UInt32> = [0x0B, 0x0C, 0x85, 0x2028, 0x2029]
        return text.unicodeScalars.allSatisfy { s in
            if refused.contains(s.value) { return false }
            if s.properties.generalCategory == .control { return s == "\t" || s == "\n" || s == "\r" }
            return true
        }
    }

    private static func fail(_ text: String) -> Invalid { Invalid(text: text + "; nothing was done.") }

    private static func int(_ a: [String: Any], _ key: String) throws -> Int? {
        guard let v = a[key], !(v is NSNull) else { return nil }
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { throw fail("'\(key)' must be a number") }
        let d = n.doubleValue
        guard d.isFinite, d.rounded() == d, abs(d) < 1e9 else { throw fail("'\(key)' must be a whole number") }
        return Int(d)
    }

    private static func double(_ a: [String: Any], _ key: String) throws -> Double? {
        guard let v = a[key], !(v is NSNull) else { return nil }
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
            throw fail("'\(key)' must be a number")
        }
        return n.doubleValue
    }

    private static func string(_ a: [String: Any], _ key: String) throws -> String? {
        guard let v = a[key], !(v is NSNull) else { return nil }
        guard let s = v as? String else { throw fail("'\(key)' must be text") }
        return s
    }

    private static func point(_ a: [String: Any], _ xk: String, _ yk: String) throws -> CGPoint? {
        let x = try double(a, xk), y = try double(a, yk)
        switch (x, y) {
        case (nil, nil): return nil
        case let (x?, y?): return CGPoint(x: x, y: y)
        default: throw fail("'\(xk)' and '\(yk)' go together")
        }
    }

    private static func parseOrThrow(_ a: [String: Any]) throws -> ActRequest {
        var r = ActRequest()
        guard let type = try string(a, "type"), types.contains(type) else {
            throw fail("Unknown action \"\((a["type"] as? String) ?? "")\"")
        }
        r.type = type
        r.elementId = try int(a, "element_id")
        r.expectRole = try string(a, "expect_role")
        r.expectLabel = try string(a, "expect_label")
        r.point = try point(a, "x", "y")
        r.text = try string(a, "text")
        r.match = try string(a, "match")
        r.combo = try string(a, "combo")
        r.toElementId = try int(a, "to_element_id")
        r.expectToRole = try string(a, "expect_to_role")
        r.expectToLabel = try string(a, "expect_to_label")
        r.toPoint = try point(a, "to_x", "to_y")
        r.name = try string(a, "name")
        r.title = try string(a, "title")
        r.url = try string(a, "url")
        r.command = try string(a, "command")
        if type == "run_shell" {
            switch ShellRunRights.validated(a["rights"]) {
            case .success(let rights): r.shellRights = rights
            case .failure(let refusal): throw Invalid(text: "The command was refused: " + refusal.text + ".")
            }
        }
        r.ms = try int(a, "ms")
        r.revision = try string(a, "revision")
        if let raw = a["range"], !(raw is NSNull) {
            guard let list = raw as? [Any], list.count == 2,
                  let loc = try int(["v": list[0]], "v"), let len = try int(["v": list[1]], "v"),
                  loc >= 0, len >= 0 else { throw fail("'range' must be [location, length]") }
            r.range = [loc, len]
        }
        if r.elementId != nil, r.point != nil { throw fail("Give either element_id or x/y, not both") }
        if r.toElementId != nil, r.toPoint != nil { throw fail("Give either to_element_id or to_x/to_y, not both") }

        switch type {
        case "click", "double_click", "right_click":
            guard r.elementId != nil || r.point != nil else { throw fail("A click needs an element or a point") }
        case "type_text":
            guard let text = r.text else { throw fail("type_text needs 'text'") }
            guard text.utf16.count <= maxTextUTF16 else {
                throw fail("'text' must be at most \(maxTextUTF16) UTF-16 units")
            }
            guard isTypeableText(text) else { throw Invalid(text: textControlError) }
            if let mode = try string(a, "mode") {
                guard ["insert", "replace_selection", "replace_all"].contains(mode) else {
                    throw fail("'mode' must be insert, replace_selection or replace_all")
                }
                r.mode = mode
            }
        case "select_text":
            guard r.elementId != nil else { throw fail("select_text needs an element") }
            guard (r.match != nil) != (r.range != nil) else { throw fail("select_text needs either 'match' or 'range'") }
        case "read_text":
            guard r.elementId != nil else { throw fail("read_text needs an element") }
            r.offset = try int(a, "offset") ?? 0
            r.length = try int(a, "length") ?? 4000
            guard (0...2_000_000).contains(r.offset), (1...8000).contains(r.length) else { throw fail("Invalid read bounds") }
        case "edit_text":
            guard r.elementId != nil, let revision = r.revision,
                  revision.count == 64, revision.allSatisfy({ "0123456789abcdef".contains($0) }),
                  let match = r.match, !match.isEmpty, match.utf16.count <= 8000,
                  let text = r.text, text.utf16.count <= 8000, isTypeableText(text) else { throw fail("Invalid exact edit") }
        case "set_value":
            guard r.elementId != nil, r.text != nil else { throw fail("set_value needs an element and 'text'") }
        case "key":
            guard let combo = r.combo, KeyVocabulary.parse(combo) != nil else {
                throw fail("Unknown key combination \"\(r.combo ?? "")\"")
            }
        case "scroll":
            guard r.elementId != nil || r.point != nil else { throw fail("scroll needs an element or a point") }
            guard let direction = try string(a, "direction"), ["up", "down", "left", "right"].contains(direction) else {
                throw fail("'direction' must be up, down, left or right")
            }
            r.direction = direction
            if let amount = try int(a, "amount") {
                guard (1...50).contains(amount) else { throw fail("'amount' must be between 1 and 50") }
                r.amount = amount
            }
        case "drag":
            guard r.elementId != nil || r.point != nil else { throw fail("drag needs a start element or point") }
            guard r.toElementId != nil || r.toPoint != nil else { throw fail("drag needs a destination") }
        case "open_app", "focus_window":
            guard let name = r.name, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw fail("\(type) needs an app 'name'")
            }
            guard LiveActionExecutor.isSafeAppName(name) else {
                throw fail("'name' must be an app name, not a path")
            }
        case "navigate":
            guard r.url != nil else { throw fail("navigate needs a 'url'") }
        case "run_shell":
            guard let c = r.command, !c.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw fail("run_shell needs a 'command'")
            }
            guard ShellApprovalLatch.isAcceptableCommand(c) else {
                throw fail("'command' must not contain NUL or control characters (other than tab and newline)")
            }
        case "wait":
            guard let ms = r.ms, (0...LiveActionExecutor.maxWaitMs).contains(ms) else {
                throw fail("'ms' must be between 0 and 10000")
            }
        default: break
        }
        return r
    }
}
#endif
