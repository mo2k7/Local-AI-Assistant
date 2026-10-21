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
    init(overlay: any LiveOverlayDriving) { self.overlay = overlay }
    func apply(kind: String, payload: [String: Any]) {
        onEvent?(kind, payload)
        overlay.handle(kind: kind, payload: payload)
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
        startsKeyMonitors: Bool = true
    ) {
        self.agent = agent
        self.overlay = overlay
        self.registry = registry
        self.makeMonitor = makeMonitor
        self.makePTT = makePTT
        self.startsKeyMonitors = startsKeyMonitors
        sink = LiveOverlaySink(overlay: overlay)
        agent.live = self
        sink.onEvent = { [weak self] kind, payload in self?.uiEvent(kind: kind, payload: payload) }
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
        sessionActive = true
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
        next.start()
        next.disarm()          // Ruling 108: armed by the first `running` state, not before
    }

    /// Ruling 108: the owner-input monitor is armed exactly while the session
    /// is `running`; every other state (paused, awaiting_step, awaiting_guard,
    /// taken_over, stopped) disarms it, so the owner reaching for a guard card
    /// or the bar is never a take-over, and a hand-back re-arms it.
    private func uiEvent(kind: String, payload: [String: Any]) {
        guard sessionActive, let monitor else { return }
        switch kind {
        case "state":
            guard let state = payload["state"] as? String else { return }
            lastState = state
        case "ask":
            // I4: the owner answers by clicking and typing in the steer field;
            // that must not read as a take-over while the question is open.
            if let id = payload["ask_id"] as? String { openAsk = id }
        case "ask_resolved":
            if let id = payload["ask_id"] as? String, id == openAsk { openAsk = nil }
        default:
            return
        }
        if lastState == "running", openAsk == nil { monitor.rearm() } else { monitor.disarm() }
    }

    /// The latest `ui.state` and the open question (I4 / Ruling 108).
    private var lastState: String?
    private var openAsk: String?

    /// The pause before the overlay hides after a session end (same as `done`).
    static let hideDelay: TimeInterval = 2.5

    func sessionEnded() {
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
            self?.agent?.sendControl(action, mode: mode)
        }
        model.onSteer = { [weak self] kind, text, point in
            guard let self, let agent = self.agent else { return }
            let elementId = point.flatMap { self.registry.snapshot(containing: $0)?.id }
            let askId = kind == "type" ? self.overlay.model.ask?.id : nil
            agent.sendSteer(kind: kind, text: text, askId: askId, point: point, elementId: elementId)
        }
        model.onGuard = { [weak self] guardId, approved, scope in
            self?.agent?.resolveGuard(guardId, decision: approved ? scope : "deny")
        }
    }

    // MARK: Push-to-talk (Ruling 93)

    private func overlayHidden() {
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
