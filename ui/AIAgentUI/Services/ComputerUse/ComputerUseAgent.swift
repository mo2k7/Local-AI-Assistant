#if os(macOS)
import AppKit
import Foundation

extension Notification.Name {
    /// Posted when a computer-use request arrives but Accessibility / Screen
    /// Recording are missing. The app surfaces the permissions onboarding UI so
    /// the refusal becomes actionable (Plan 5 Task 1).
    static let computerUsePermissionsMissing =
        Notification.Name("computerUsePermissionsMissing")
}

/// What the live agent sends to the backend (docs/computer-use-live-protocol.md).
/// `IPCClient` in the app; a fake in tests.
@MainActor
protocol LiveComputerIPC: AnyObject, Sendable {
    func sendScreenState(_ params: sending [String: Any]) async throws
    func sendActResult(_ params: sending [String: Any]) async throws
    func sendControl(action: String, mode: String?) async throws
    func sendSteer(kind: String, text: String?, askId: String?, point: CGPoint?, elementId: Int?) async throws
    func confirmToolExecution(requestId: String, approved: Bool, scope: String?) async throws
    func sendComputerStop() async throws
}

/// Where the live session's `ui` events go. T13b-2 binds the live overlay
/// model; until then nothing is shown (no-op).
@MainActor
protocol LiveUISink: AnyObject {
    /// `payload` is the event exactly as the backend sent it (`kind` included):
    /// `ask`, `ask_resolved` (Ruling 59), `guard.what_truncated` (Ruling 64) and
    /// any unknown kind pass through untouched.
    func apply(kind: String, payload: [String: Any])
}

@MainActor
final class NoopLiveUISink: LiveUISink {
    func apply(kind: String, payload: [String: Any]) {}
}

/// Glue between the backend's live computer-use session and the Mac side.
///
/// - `perceive{op_id, max_elements}` → `ScreenStateProvider` → `computer.screen_state`
/// - `act{op_id, action}` → `LiveActionExecutor` → `computer.act_result`
/// - `ui{kind, …}` → `uiSink`, verbatim
/// - task approval (`approval_request` / `approval_resolved`, before a session)
///   stays on the existing approval panel.
///
/// Gates (Rulings 72–74), checked before anything runs; a gated perceive/act
/// is ANSWERED (with its op_id) and never executed:
/// - `halted`: set by the kill switch, Stop, a session end (`done` / `error` /
///   `state: stopped`) and a backend disconnect; cleared ONLY when the owner
///   approves a new task (a backend `state: running` never clears it). The
///   agent starts halted.
/// - `ownerHolds`: set when the app sends `take_over` / `pause`, cleared when it
///   sends `hand_back` / `resume`.
/// - no live view: while `uiSink` is the no-op sink, nothing runs (a session
///   must never run invisibly; 13b-2 binds the overlay).
/// The executor's `LiveHalt` is set alongside, so work already past its
/// pre-check injects nothing either (K2).
///
/// Perception and actions run off the main actor. At most one act runs at a
/// time; a perceive may run beside it but its new ids are adopted into the
/// registry only after the act finished (Ruling 20: one id space). Approved
/// shell commands are forgotten on every stop. Nothing here starts the
/// microphone: voice is push-to-talk only (T13b-2).
@MainActor
final class ComputerUseAgent {
    private let ipc: any LiveComputerIPC
    private let provider: ScreenStateProvider
    private var executor: LiveActionExecutor
    private let registry: ElementRegistry
    private let latch: ShellApprovalLatch
    private let permissions: @MainActor () -> (accessibility: Bool, screenRecording: Bool)
    private let onPermissionsMissing: @MainActor () -> Void

    private var inFlight: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var actInFlight: (opId: String, task: Task<Void, Never>)?
    /// Bumped by every stop; results of an older generation are dropped.
    private var generation = 0

    private(set) var halted: Bool
    private(set) var ownerHolds = false

    var uiSink: any LiveUISink = NoopLiveUISink()

    /// The overlay's interactive regions, for the executor's own-app refusal
    /// (Ruling 43). nil here; T13b-2 sets `LiveOverlayController.shared`.
    var overlayHitTester: (any OverlayHitTesting)? {
        didSet { executor.overlay = overlayHitTester }
    }

    /// perceive/act operations still running (tests).
    var inFlightCount: Int { inFlight.count }

    static let stoppedAct = "Stopped by the owner — nothing was done"
    static let pausedAct = "Paused by the owner — nothing was done"
    static let noViewText = "Live view unavailable — nothing was done"

    init(
        ipc: any LiveComputerIPC,
        provider: ScreenStateProvider = .live,
        executor: LiveActionExecutor = LiveActionExecutor(),
        registry: ElementRegistry = .shared,
        latch: ShellApprovalLatch = .shared,
        startHalted: Bool = true,
        permissions: @escaping @MainActor () -> (accessibility: Bool, screenRecording: Bool) = {
            (AXIsProcessTrusted(), CGPreflightScreenCaptureAccess())
        },
        onPermissionsMissing: @escaping @MainActor () -> Void = { ComputerUseAgent.showPermissionsOnboarding() }
    ) {
        self.ipc = ipc
        self.provider = provider
        self.executor = executor
        self.registry = registry
        self.latch = latch
        self.halted = startHalted
        self.permissions = permissions
        self.onPermissionsMissing = onPermissionsMissing
        self.executor.overlay = nil
        if startHalted { executor.halt.halt() }
    }

    /// Routes "computer" domain system events. Wired from AppState's onSystemEvent.
    func handle(_ event: IPCSystemEvent) {
        guard event.domain == "computer" else { return }
        switch event.action {
        case "perceive":
            startPerceive(event.payload)
        case "act":
            startAct(event.payload)
        case "ui":
            guard let kind = event.payload["kind"] as? String else { return }
            uiSink.apply(kind: kind, payload: event.payload)
            if Self.endsSession(kind: kind, payload: event.payload) {
                sessionEnded()
                if kind == "done" || kind == "error" { ComputerUseApprovalController.shared.dismissAll() }
            }
        case "approval_request":
            guard let request = ComputerUseApprovalRequest.from(payload: event.payload) else { return }
            presentApproval(request)
        case "approval_resolved":
            if let approvalId = event.payload["approval_id"] as? String {
                ComputerUseApprovalController.shared.dismiss(approvalId: approvalId)
            }
        default:
            break   // the old capture/execute/step/speak protocol is retired
        }
    }

    /// `ui` events that end a session (Ruling 56): done, error, state stopped.
    static func endsSession(kind: String, payload: [String: Any]) -> Bool {
        kind == "done" || kind == "error" || (kind == "state" && (payload["state"] as? String) == "stopped")
    }

    // MARK: Task approval (J4) and the gates (K1)

    private func presentApproval(_ request: ComputerUseApprovalRequest) {
        let ipc = self.ipc
        if request.isTask {
            let granted = permissions()
            if !granted.accessibility || !granted.screenRecording {
                // Restore the onboarding: show what's missing and deny the task
                // (tool.confirm has no reason field; the notification + modal
                // carry it).
                onPermissionsMissing()
                NotificationCenter.default.post(name: .computerUsePermissionsMissing, object: nil)
                Task { try? await ipc.confirmToolExecution(requestId: request.approvalId, approved: false, scope: nil) }
                return
            }
        }
        ComputerUseApprovalController.shared.present(request) { [weak self] approved in
            Task { @MainActor in
                self?.taskApprovalAnswered(requestKindIsTask: request.isTask, approved: approved)
                try? await ipc.confirmToolExecution(requestId: request.approvalId, approved: approved, scope: nil)
            }
        }
    }

    /// The owner answered an approval. Only an APPROVED TASK reopens the gates
    /// (and starts from a clean state: nothing in flight, no approved commands).
    func taskApprovalAnswered(requestKindIsTask: Bool, approved: Bool) {
        guard requestKindIsTask, approved else { return }
        stopLocally()
        halted = false
        ownerHolds = false
        executor.halt.clear()
    }

    private static func showPermissionsOnboarding() {
        let pm = PermissionsManager.shared
        if pm.checkPermission(.accessibility) != .authorized { pm.requestPermission(.accessibility) }
        if pm.checkPermission(.screenRecording) != .authorized { pm.requestPermission(.screenRecording) }
        pm.showPermissionsModal = true
    }

    /// Why perceive/act may not run now, or nil.
    private func gate() -> (act: String, perceive: String)? {
        if halted { return (Self.stoppedAct, "Stopped by the owner") }
        if ownerHolds { return (Self.pausedAct, "Paused by the owner") }
        if uiSink is NoopLiveUISink { return (Self.noViewText, Self.noViewText) }
        return nil
    }

    // MARK: Owner input (T13b-2 binds the overlay to these)

    /// A guard card button: `once` / `task` approve with that scope, `deny`
    /// denies; `show_first` is local and sends nothing (C9).
    func resolveGuard(_ guardId: String, decision: String) {
        let approved: Bool, scope: String?
        switch decision {
        case "once", "task": approved = true; scope = decision
        case "deny": approved = false; scope = nil
        default: return
        }
        let ipc = self.ipc
        Task { try? await ipc.confirmToolExecution(requestId: guardId, approved: approved, scope: scope) }
    }

    func sendControl(_ action: String, mode: String? = nil) {
        switch action {
        case "stop": stopLocally()
        case "take_over", "pause":
            ownerHolds = true
            executor.halt.halt()
            cancelInFlight()
        case "hand_back", "resume":
            ownerHolds = false
            if !halted { executor.halt.clear() }
        default: break
        }
        let ipc = self.ipc
        Task { try? await ipc.sendControl(action: action, mode: mode) }
    }

    func sendSteer(kind: String, text: String? = nil, askId: String? = nil, point: CGPoint? = nil,
                   elementId: Int? = nil) {
        let ipc = self.ipc
        Task { try? await ipc.sendSteer(kind: kind, text: text, askId: askId, point: point, elementId: elementId) }
    }

    /// ⌘⌥Esc: stop all local work NOW (halt, cancel in-flight perceive/act,
    /// forget approved commands, drop the task approval prompt), then tell the
    /// backend, without waiting for it.
    func killSwitch() {
        stopLocally()
        ComputerUseApprovalController.shared.dismissAll()
        let ipc = self.ipc
        Task { try? await ipc.sendComputerStop() }
    }

    /// J2: the backend went away: same as a stop.
    func backendDisconnected() {
        stopLocally()
        ComputerUseApprovalController.shared.dismissAll()
    }

    /// Synchronous: halt first (so nothing injects), then cancel and forget.
    private func stopLocally() {
        halted = true
        executor.halt.halt()
        cancelInFlight()
        latch.clearAll()
    }

    private func cancelInFlight() {
        generation += 1
        for entry in inFlight.values { entry.task.cancel() }
        inFlight.removeAll()
        actInFlight = nil
    }

    private func sessionEnded() {
        stopLocally()
    }

    // MARK: perceive / act

    private func startPerceive(_ payload: [String: Any]) {
        let opId = payload["op_id"] as? String ?? ""
        let ipc = self.ipc
        if let refusal = gate() {
            let text = refusal.perceive
            track("reply-\(UUID().uuidString)") { try? await ipc.sendScreenState(ScreenStateProvider.errorPayload(opId, text)) }
            return
        }
        let maxElements = min(max((payload["max_elements"] as? Int) ?? 400, 1), 400)
        let (provider, registry) = (self.provider, self.registry)
        let generation = self.generation
        track(opId) { [weak self] in
            let scratch = ElementRegistry()
            let state: [String: Any]
            do {
                state = try await provider.capture(opId: opId, maxElements: maxElements, registry: scratch)
            } catch {
                return  // cancelled (kill switch / stop): no reply
            }
            // One id space (Ruling 81): adopt the new ids in ONE main-actor
            // step that re-checks no act is running (none can start meanwhile)
            // and the session is current; otherwise wait for the act and retry.
            while true {
                guard !Task.isCancelled, let agent = self else { return }
                switch await agent.adoptIfIdle(scratch, into: registry, generation: generation) {
                case let .adopted(perceiveId):
                    // Ruling 86: the state names the registry epoch it was adopted as.
                    var tagged = state
                    tagged["perceive_id"] = perceiveId
                    try? await ipc.sendScreenState(tagged)
                    return
                case .stale: return
                case let .wait(running): await running.value
                }
            }
        }
    }

    private func startAct(_ payload: [String: Any]) {
        let opId = payload["op_id"] as? String ?? ""
        let ipc = self.ipc
        func refuse(_ text: String) {
            track("reply-\(UUID().uuidString)") {
                try? await ipc.sendActResult(LiveActionExecutor.result(opId, .refused(text, .neutral), used: "ax"))
            }
        }
        if let refusal = gate() { refuse(refusal.act); return }
        // Ruling 84: refuse an expired (or expiry-less) act before dispatch.
        if LiveActionExecutor.isExpired(LiveActionExecutor.expiry(of: payload), now: executor.now()) {
            refuse(LiveActionExecutor.expiredError)
            return
        }
        if let running = actInFlight {
            refuse(running.opId == opId ? "duplicate op_id — that action is already running"
                                         : "busy — one action at a time")
            return
        }
        // Hand the payload over as JSON so the off-main task owns its own copy.
        let data = JSONSerialization.isValidJSONObject(payload) ? try? JSONSerialization.data(withJSONObject: payload) : nil
        let (executor, registry) = (self.executor, self.registry)
        let generation = self.generation
        let task = track(opId) { [weak self] in
            let fresh = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                ?? ["op_id": opId]
            let result = await executor.perform(fresh, registry: registry)
            guard !Task.isCancelled, await self?.isCurrent(generation) == true else { return }   // stopped: dropped
            try? await ipc.sendActResult(result)
        }
        actInFlight = (opId, task)
    }

    private enum Adoption { case adopted(perceiveId: Int), stale, wait(Task<Void, Never>) }

    /// Synchronous on the main actor: `startAct` can't interleave with it.
    private func adoptIfIdle(_ scratch: ElementRegistry, into registry: ElementRegistry, generation: Int) -> Adoption {
        guard isCurrent(generation) else { return .stale }
        if let running = actInFlight { return .wait(running.task) }
        registry.adopt(scratch)
        return .adopted(perceiveId: registry.epoch)
    }

    private func isCurrent(_ g: Int) -> Bool { g == generation && !halted }

    /// Runs `body` off the main actor and remembers it until it finishes.
    @discardableResult
    private func track(_ opId: String, _ body: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let key = opId.isEmpty ? UUID().uuidString : opId
        let token = UUID()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await body()
            await self?.finished(key, token)
        }
        inFlight[key] = (token, task)
        return task
    }

    private func finished(_ key: String, _ token: UUID) {
        if inFlight[key]?.token == token { inFlight.removeValue(forKey: key) }
        if let act = actInFlight, act.opId == key, inFlight[key] == nil { actInFlight = nil }
    }
}
#endif
