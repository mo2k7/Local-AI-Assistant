#if os(macOS)
import AppKit
import Foundation

/// What the glue needs from the live overlay (`LiveOverlayController` in the
/// app; a fake around a real `LiveOverlayModel` in tests, which never builds a
/// panel).
@MainActor
protocol LiveOverlayDriving: AnyObject {
    var model: LiveOverlayModel { get }
    /// The overlay is on screen (false when `show()` found no screen).
    var isVisible: Bool { get }
    func containsInteractivePoint(_ point: CGPoint) -> Bool
    /// True while the executor injects input (R34): the overlay is click-through
    /// and the owner-input monitor ignores our own events.
    var interactionSuspended: Bool { get set }
    /// Called after every `hide()`.
    var onHidden: (@MainActor () -> Void)? { get set }
    func handle(kind: String, payload: [String: Any])
    func beginSession(task: String)
    func hide()
    /// Hide after `seconds` (cancelled by a new `show`).
    func scheduleHide(after seconds: TimeInterval)
}

/// The agent's `ui` events, forwarded to the overlay (lifts Ruling 73's
/// no-view refusal while bound).
@MainActor
final class LiveOverlaySink: LiveUISink {
    private unowned let overlay: any LiveOverlayDriving
    /// Sees every event first (the glue drives the monitor's arming from `state`).
    var onEvent: (@MainActor (String, [String: Any]) -> Void)?
    /// Sees every event after the overlay applied it (A10: the guard notifier
    /// reads the card the overlay actually showed).
    var onHandled: (@MainActor (String, [String: Any]) -> Void)?
    init(overlay: any LiveOverlayDriving) { self.overlay = overlay }
    func apply(kind: String, payload: [String: Any]) {
        onEvent?(kind, payload)
        overlay.handle(kind: kind, payload: payload)
        onHandled?(kind, payload)
    }
}

/// The agent's session lifecycle, as the glue sees it.
@MainActor
protocol LiveSessionHooks: AnyObject, Sendable {
    /// The owner approved a task (gates are open).
    func sessionStarted(task: String)
    /// Stop, `done`, `error`, `state: stopped`, or a backend disconnect.
    func sessionEnded()
    /// ⌘⌥Esc.
    func killSwitchPressed()
    /// The executor starts injecting input; the token ends exactly this injection.
    func injectionBegan() -> UUID
    /// One injection is over (a late or repeated end only removes its own token).
    func injectionEnded(_ token: UUID)
}

/// Callbacks a new owner-input monitor reports to.
struct LiveMonitorCallbacks {
    let onRealInput: @MainActor () -> Void
    let onDegraded: @MainActor (String) -> Void
    let onLimited: @MainActor (String?) -> Void
}

/// Callbacks a new push-to-talk session reports to.
struct LivePTTCallbacks {
    let isSuspended: @MainActor () -> Bool
    let onPartial: @MainActor (String) -> Void
    let onFinal: @MainActor (String) -> Void
    let onUnavailable: @MainActor (String) -> Void
}

/// Task 13b-2: binds the live overlay (T12), the owner-input monitor (T11)
/// and push-to-talk (T13a) to `ComputerUseAgent`.
///
/// - Session start (task approved): the overlay sink is bound (perceive/act
///   may run), the overlay shows the task, a NEW push-to-talk session replaces
///   the old one (stopped first), and the monitor starts.
/// - Session end / disconnect: the sink is unbound (Ruling 73 refusal is
///   back), the monitor stops, push-to-talk is disarmed.
/// - Kill switch: the same, plus the overlay hides.
/// - Every overlay hide re-creates push-to-talk (hide disarms it for good).
/// - Overlay intents go to the agent: controls, steering (with the element id
///   under a pointed spot, and the open question's ask id), guard answers.
@MainActor
final class LiveSessionGlue: LiveSessionHooks {
    private weak var agent: ComputerUseAgent?
    let overlay: any LiveOverlayDriving
    private let registry: ElementRegistry
    private let makeMonitor: @MainActor (LiveMonitorCallbacks) -> UserInputMonitor
    private let makePTT: @MainActor (LiveOverlayModel, LivePTTCallbacks) -> PushToTalkSession
    private let startsKeyMonitors: Bool
    private let cursorLocation: @MainActor () -> CGPoint?
    private let uptime: @MainActor () -> TimeInterval
    private let guardPost: GuardNotifier.Post
    private let guardWithdraw: GuardNotifier.Withdraw
    private let requestGuardNotifications: GuardNotifier.RequestAuthorization
    /// Whether notification permission was already requested (once per app run;
    /// the system itself prompts at most once).
    private var guardNotificationsRequested = false
    /// A10: uptime of the owner's last real input (untagged events the monitor
    /// reports, even while disarmed); set to the task approval when a session starts.
    private var lastOwnerInput: TimeInterval = 0
    /// Posts a notification when a guard card appears while the owner has given
    /// no real input for 30 s (Ruling 9: nothing else counts, in particular not
    /// whether our app is frontmost), and withdraws it when the card resolves.
    private lazy var guardNotifier = GuardNotifier(
        post: guardPost,
        withdraw: guardWithdraw,
        isOwnerAway: { [weak self] in
            guard let self else { return true }
            return self.uptime() - self.lastOwnerInput >= GuardNotifier.awayAfter
        })

    let sink: LiveOverlaySink
    private(set) var monitor: UserInputMonitor?
    private(set) var ptt: PushToTalkSession?
    /// Between a task approval and the session's end.
    private(set) var sessionActive = false

    init(
        agent: ComputerUseAgent,
        overlay: any LiveOverlayDriving,
        registry: ElementRegistry = .shared,
        makeMonitor: @escaping @MainActor (LiveMonitorCallbacks) -> UserInputMonitor = LiveSessionGlue.liveMonitor,
        makePTT: @escaping @MainActor (LiveOverlayModel, LivePTTCallbacks) -> PushToTalkSession = LiveSessionGlue.livePTT,
        startsKeyMonitors: Bool = true,
        cursorLocation: @escaping @MainActor () -> CGPoint? = { CGEvent(source: nil)?.location },
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        guardPost: @escaping GuardNotifier.Post = GuardNotifier.livePost,
        guardWithdraw: @escaping GuardNotifier.Withdraw = GuardNotifier.liveWithdraw,
        requestGuardNotifications: @escaping GuardNotifier.RequestAuthorization =
            GuardNotifier.liveRequestAuthorization
    ) {
        self.agent = agent
        self.overlay = overlay
        self.registry = registry
        self.makeMonitor = makeMonitor
        self.makePTT = makePTT
        self.startsKeyMonitors = startsKeyMonitors
        self.cursorLocation = cursorLocation
        self.uptime = uptime
        self.guardPost = guardPost
        self.guardWithdraw = guardWithdraw
        self.requestGuardNotifications = requestGuardNotifications
        sink = LiveOverlaySink(overlay: overlay)
        agent.live = self
        sink.onEvent = { [weak self] kind, payload in self?.uiEvent(kind: kind, payload: payload) }
        sink.onHandled = { [weak self] kind, payload in self?.uiEventHandled(kind: kind, payload: payload) }
        bindModel()
        overlay.onHidden = { [weak self] in self?.overlayHidden() }
    }

    // MARK: Defaults (the app)

    static func liveMonitor(_ cb: LiveMonitorCallbacks) -> UserInputMonitor {
        UserInputMonitor(onRealInput: cb.onRealInput, onDegraded: cb.onDegraded, onLimited: cb.onLimited)
    }

    static func livePTT(_ model: LiveOverlayModel, _ cb: LivePTTCallbacks) -> PushToTalkSession {
        let ptt = PushToTalk(onPartial: cb.onPartial, onFinal: cb.onFinal, onUnavailable: cb.onUnavailable,
                             isSuspended: cb.isSuspended)
        return PushToTalkSession(model: model, ptt: ptt, isSuspended: cb.isSuspended, onUnavailable: cb.onUnavailable)
    }

    // MARK: LiveSessionHooks

    func sessionStarted(task: String) {
        guard let agent else { return }
        cancelHandoff()
        sessionActive = true
        lastOwnerInput = uptime()      // the owner has just approved the task
        if !guardNotificationsRequested {
            // A10 / final review I2: without this, a fresh install never asks and
            // every guard notification is dropped silently. Fire and forget.
            guardNotificationsRequested = true
            requestGuardNotifications()
        }
        lastState = nil
        openAsk = nil
        overlay.beginSession(task: task)
        // R73: bound only when the overlay is really on screen (no screen ⇒
        // nothing may run invisibly).
        if overlay.isVisible { agent.uiSink = sink }
        replacePTT()
        monitor?.stop()
        let model = overlay.model
        let next = makeMonitor(LiveMonitorCallbacks(
            onRealInput: { [weak self] in
                guard let self, self.sessionActive else { return }
                self.agent?.sendControl("take_over")
            },
            onDegraded: { [weak model] reason in model?.ownerInputNote = reason },
            onLimited: { [weak model] reason in model?.ownerInputLimitation = reason }
        ))
        monitor = next
        next.onOwnerActivity = { [weak self] kind in self?.ownerActivity(kind) }
        next.start()
        next.disarm()          // Ruling 108: armed by the first `running` state, not before
    }

    /// Ruling 108: the owner-input monitor is armed exactly while the session
    /// is `running`; every other state (paused, awaiting_step, awaiting_guard,
    /// taken_over, stopped) disarms it, so the owner reaching for a guard card
    /// or the bar is never a take-over, and a hand-back re-arms it.
    private func uiEvent(kind: String, payload: [String: Any]) {
        guard sessionActive, let monitor else { return }
        if kind == "guard_resolved", let id = payload["guard_id"] as? String,
           id == pendingHandoff?.guardId { cancelHandoff() }
        if kind == "guard", let id = payload["guard_id"] as? String,
           let pending = pendingHandoff, id != pending.guardId { cancelHandoff(denyGuard: true) }
        switch kind {
        case "state":
            guard let state = payload["state"] as? String else { return }
            lastState = state
        case "ask":
            // I4: the owner answers by clicking and typing in the steer field;
            // that must not read as a take-over while the question is open.
            if let id = payload["ask_id"] as? String { openAsk = id }
        case "feedback":
            break
        case "ask_resolved":
            if let id = payload["ask_id"] as? String, id == openAsk { openAsk = nil }
        default:
            return
        }
        if lastState == "running", openAsk == nil, pendingHandoff == nil,
           agent?.ownerHolds == false, agent?.feedbackHolds == false {
            monitor.rearm(at: cursorLocation())
        } else { monitor.disarm() }
    }

    /// A10: after the overlay applied an event, tell the owner a `guard` card is
    /// waiting if they are away, and take down the notification of any card the
    /// overlay no longer shows live (resolved, replaced, cleared). The
    /// notification is a nudge only (never an approval, never card detail); the
    /// card is answered solely by the owner's real click on the overlay.
    private func uiEventHandled(kind: String, payload: [String: Any]) {
        let live = overlay.model.guardCard.flatMap { $0.isLive ? $0 : nil }
        if kind == "guard", sessionActive, let card = live, card.guardId == payload["guard_id"] as? String {
            guardNotifier.cardShown(guardId: card.guardId, category: card.category)
        }
        guardNotifier.withdrawAll(except: live?.guardId)
    }

    /// The latest `ui.state` and the open question (I4 / Ruling 108).
    private var lastState: String?
    private var openAsk: String?

    /// The pause before the overlay hides after a session end (same as `done`).
    static let hideDelay: TimeInterval = 2.5

    func sessionEnded() {
        cancelHandoff()
        guardNotifier.withdrawAll()
        overlay.model.cancelOwnerAuth()
        // I1: whatever ended it (Stop, error, disconnect, done), the glue clears
        // the card and any question and hides the overlay itself — the backend's
        // later events go to the no-op sink.
        if sessionActive {     // once per session (a later stale `stopped` changes nothing)
            overlay.model.endSession()
            overlay.scheduleHide(after: Self.hideDelay)
        }
        sessionActive = false
        agent?.uiSink = NoopLiveUISink()
        monitor?.stop()
        // Tear the session down (fn-key monitor off, mic button unbound), then disarm.
        ptt?.stop()
        ptt?.stopped()
    }

    func killSwitchPressed() {
        cancelHandoff()
        guardNotifier.withdrawAll()
        overlay.model.cancelOwnerAuth()
        overlay.model.endSession()
        sessionActive = false
        agent?.uiSink = NoopLiveUISink()
        monitor?.stop()
        // Hide without the usual re-creation: this session's voice ends with
        // the kill switch (the next task approval creates a fresh one).
        replaceOnHide = false
        overlay.hide()
        replaceOnHide = true
        ptt?.stop()            // fn-key monitor off, mic button unbound
        ptt?.killSwitch()
    }

    private var replaceOnHide = true

    /// One token per injecting act: the overlay stays suspended while ANY is
    /// open, so act A's late restore can't clear act B's suspension.
    private var injections: Set<UUID> = []

    func injectionBegan() -> UUID {
        let token = UUID()
        injections.insert(token)
        overlay.interactionSuspended = true
        return token
    }

    func injectionEnded(_ token: UUID) {
        injections.remove(token)
        if injections.isEmpty { overlay.interactionSuspended = false }
    }

    // MARK: Overlay → agent

    private func bindModel() {
        let model = overlay.model
        model.onControl = { [weak self] action, mode in
            guard let self else { return }
            if action == "hand_back" || action == "resume" {
                self.beginHandoff(control: action)
            } else {
                // These controls interrupt the backend's guard wait themselves.
                // Taking control is not a sticky Deny decision on the action.
                let interruptsGuard = ["pause", "take_over", "stop", "undo"].contains(action)
                self.cancelHandoff(denyGuard: !interruptsGuard)
                self.agent?.sendControl(action, mode: mode)
            }
        }
        model.onSteer = { [weak self] kind, text, point in
            guard let self, let agent = self.agent else { return }
            let elementId = point.flatMap { self.registry.snapshot(containing: $0)?.id }
            let askId = kind == "type" ? self.overlay.model.ask?.id : nil
            agent.sendSteer(kind: kind, text: text, askId: askId, point: point, elementId: elementId)
        }
        model.onFeedback = { [weak self] phase, id, text, askId in
            guard let self, self.sessionActive else { return }
            self.monitor?.disarm()
            if phase == "begin" {
                self.cancelHandoff()
                self.agent?.sendFeedback(phase: phase, id: id)
            } else {
                self.beginHandoff(feedback: Feedback(phase: phase, id: id, text: text, askId: askId))
            }
        }
        model.onGuard = { [weak self] guardId, approved, scope in
            guard let self else { return }
            self.guardNotifier.cardResolved(guardId: guardId)     // the owner answered it
            if approved {
                self.beginHandoff(guardId: guardId, scope: scope)
            } else {
                self.cancelHandoff()
                self.agent?.resolveGuard(guardId, decision: "deny")
            }
        }
    }

    // MARK: Return control after the owner's gesture, before any work resumes

    private struct Feedback {
        let phase: String
        let id: String
        let text: String?
        let askId: String?
    }

    private struct Handoff {
        var control: String?
        var guardId: String?
        var scope: String
        var feedback: Feedback?
    }
    private var pendingHandoff: Handoff?
    private var handoffTask: Task<Void, Never>?
    private var lastHandoffInput: TimeInterval = 0
    private var lastHandoffPoint: CGPoint?
    static let handoffQuietTime: TimeInterval = 0.35

    private func beginHandoff(control: String? = nil, guardId: String? = nil, scope: String = "once",
                              feedback: Feedback? = nil) {
        guard sessionActive, let agent, !agent.halted, overlay.isVisible else { return }
        if let guardId, overlay.model.guardCard?.guardId != guardId { return }
        cancelHandoff(denyGuard: true)
        pendingHandoff = Handoff(control: control, guardId: guardId, scope: scope, feedback: feedback)
        lastHandoffInput = uptime()
        lastHandoffPoint = cursorLocation()
        overlay.model.handoffPending = true
        monitor?.disarm()
        // The backend remains paused / awaiting this approval throughout. This
        // is not a grace period during which the agent ignores owner input.
        handoffTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self else { return }
                self.pollHandoff()
            }
        }
    }

    private func ownerActivity(_ kind: OwnerInputDetector.Kind) {
        lastOwnerInput = uptime()
        guard pendingHandoff != nil else { return }
        lastHandoffInput = uptime()
        // Moving away is part of handing back. Clicking, typing or scrolling
        // means the owner is still using the computer: keep control with them.
        if kind != .move {
            cancelHandoff()
            agent?.sendControl("take_over")
        }
    }

    func pollHandoff() {
        guard let pending = pendingHandoff else { return }
        guard sessionActive, let agent, !agent.halted, overlay.isVisible else {
            cancelHandoff(denyGuard: true)
            return
        }
        let now = uptime()
        // A locally halted act can still be unwinding. Keep the owner's resume
        // queued until its injection token closes, then require a quiet exit.
        if overlay.interactionSuspended {
            lastHandoffInput = now
            lastHandoffPoint = cursorLocation()
            return
        }
        guard let point = cursorLocation(), point.x.isFinite, point.y.isFinite else {
            lastHandoffInput = now
            lastHandoffPoint = nil
            return
        }
        if point != lastHandoffPoint || (pending.feedback == nil && overlay.containsInteractivePoint(point)) {
            lastHandoffInput = now
            lastHandoffPoint = point
            return
        }
        guard now - lastHandoffInput >= Self.handoffQuietTime else { return }
        cancelHandoff(feedbackInterrupted: false)
        if let feedback = pending.feedback {
            agent.sendFeedback(phase: feedback.phase, id: feedback.id, text: feedback.text, askId: feedback.askId)
        } else if let action = pending.control {
            agent.sendControl(action)
        } else if let id = pending.guardId, overlay.model.guardCard?.guardId == id {
            agent.resolveGuard(id, decision: pending.scope)
        }
        // The backend's next running state re-arms takeover detection.
    }

    private func cancelHandoff(denyGuard: Bool = false, feedbackInterrupted: Bool = true) {
        if feedbackInterrupted, let feedback = pendingHandoff?.feedback {
            overlay.model.apply(kind: "feedback", payload: ["feedback_id": feedback.id, "status": "error"])
        }
        let guardId = pendingHandoff?.guardId
        pendingHandoff = nil
        handoffTask?.cancel()
        handoffTask = nil
        overlay.model.handoffPending = false
        if denyGuard, let guardId { agent?.resolveGuard(guardId, decision: "deny") }
    }

    // MARK: Push-to-talk (Ruling 93)

    private func overlayHidden() {
        cancelHandoff(denyGuard: true)
        // `hide()` disarmed the session for good: give the next show a fresh one.
        if replaceOnHide { replacePTT() }
    }

    /// The old session is stopped FIRST (it unbinds `model.onTalk`), then a
    /// new one takes the shared mic button.
    private func replacePTT() {
        ptt?.stop()
        let model = overlay.model
        let session = makePTT(model, LivePTTCallbacks(
            isSuspended: { [weak self] in
                guard let self else { return true }
                return self.overlay.interactionSuspended || !self.sessionActive
                    || self.overlay.model.isFinished || self.overlay.model.state == "stopped"
            },
            onPartial: { [weak model] text in model?.voicePartial(text) },
            onFinal: { [weak self] text in
                // Re-checked here, synchronously, right before sending.
                guard let self, self.sessionActive, let agent = self.agent, !agent.halted,
                      !self.overlay.interactionSuspended else { return }
                agent.sendSteer(kind: "say", text: text)
            },
            onUnavailable: { [weak model] reason in model?.voiceStatus = reason }
        ))
        ptt = session
        if startsKeyMonitors, sessionActive { session.start() }
    }
}
#endif
