#if os(macOS)
import AppKit
import Foundation
import os

extension Notification.Name {
    /// Posted when a computer-use request arrives but Accessibility / Screen
    /// Recording are missing. The app surfaces the permissions onboarding UI so
    /// the refusal becomes actionable (Plan 5 Task 1). `userInfo["missing"]`
    /// is the missing subset of `["accessibility", "screen_recording"]`; AppState
    /// is the one observer that opens the modal (Q4).
    static let computerUsePermissionsMissing =
        Notification.Name("computerUsePermissionsMissing")
}

/// What the live agent sends to the backend (docs/computer-use-live-protocol.md).
/// `IPCClient` in the app; a fake in tests.
@MainActor
protocol LiveComputerIPC: AnyObject, Sendable {
    func sendScreenState(_ params: sending [String: Any]) async throws
    func sendActResult(_ params: sending [String: Any]) async throws
    func sendFeedback(phase: String, id: String, text: String?, askId: String?) async throws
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
/// - `perceive{op_id, max_elements, want_image?}` → `ScreenStateProvider` → `computer.screen_state`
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
/// shell commands are forgotten, and the session's shell (S7) is ended, on
/// every stop. Nothing here starts the
/// microphone: voice is push-to-talk only (T13b-2).
@MainActor
final class ComputerUseAgent {
    private let ipc: any LiveComputerIPC
    private let provider: ScreenStateProvider
    private var executor: LiveActionExecutor
    private let registry: ElementRegistry
    private let latch: ShellApprovalLatch
    /// S7: this computer-use session's sandboxed shell, ended on every stop.
    private let computerShell: ComputerUseShell
    private let permissions: @MainActor () -> (accessibility: Bool, screenRecording: Bool)
    /// Shows the task approval panel; `respond` is called on the main actor.
    private let presentPanel: @MainActor (ComputerUseApprovalRequest, @escaping @MainActor (Bool) -> Void) -> Void
    private static let log = Logger(subsystem: "com.aiagent.ui", category: "ComputerUse")

    private var inFlight: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// op_ids of the perceives in `inFlight` (Ruling 110: answered on an owner hold).
    private var perceiveOps: Set<String> = []
    /// A normal reply already committed to transport must not also receive an
    /// owner-hold reply while the sending task awaits completion/cleanup.
    private var committedReplies: Set<String> = []
    /// The one running act, identified by its track token (Q3), not its op_id.
    private var actInFlight: (token: UUID, opId: String, task: Task<Void, Never>)?
    /// Bumped by every stop / hold; results of an older generation are dropped.
    private var generation = 0
    /// Bumped by every local stop (kill switch, Stop, session end,
    /// disconnect). An approval shown before a stop can't reopen the gates (Q2).
    private var stops = 0
    /// Approvals shown and not yet answered (Ruling 96): a stop denies them
    /// all, and a late click on one of them sends nothing.
    private var pendingApprovals: Set<String> = []
    /// Task approvals seen and not yet resolved by the backend (M1).
    private var taskApprovalIds: Set<String> = []

    private(set) var halted: Bool
    private(set) var ownerHolds = false
    private var feedbackID: String?
    private var feedbackBegunID: String?
    private var feedbackTask: Task<Void, Never>?
    var feedbackHolds: Bool { feedbackID != nil }

    var uiSink: any LiveUISink = NoopLiveUISink()

    /// 13b-2: the live overlay / monitor / push-to-talk glue (session lifecycle,
    /// injections). nil in tests that drive the agent alone.
    weak var live: (any LiveSessionHooks)?

    /// Whether the executor has the overlay hit-tester (tests).
    var executorOverlayIsSet: Bool { executor.overlay != nil }

    /// The overlay's interactive regions, for the executor's own-app refusal
    /// (Ruling 43). nil here; T13b-2 sets `LiveOverlayController.shared`.
    var overlayHitTester: (any OverlayHitTesting)? {
        didSet { executor.overlay = overlayHitTester }
    }

    /// perceive/act operations still running (tests).
    var inFlightCount: Int { inFlight.count }

    static let stoppedAct = "Stopped by the owner — nothing was done"
    /// Ruling 110: every owner-hold reply starts with `owner_hold:` (an
    /// interruption, not a failure, for the backend).
    static let ownerHoldPrefix = "owner_hold: "
    static let pausedAct = "owner_hold: paused by the owner — nothing was done"
    static let pausedPerceive = "owner_hold: paused by the owner"
    static let interruptedAct = "owner_hold: paused by the owner — the action may not have completed"
    static let noViewText = "Live view unavailable — nothing was done"

    init(
        ipc: any LiveComputerIPC,
        provider: ScreenStateProvider = .live,
        executor: LiveActionExecutor = LiveActionExecutor(),
        registry: ElementRegistry = .shared,
        latch: ShellApprovalLatch = .shared,
        computerShell: ComputerUseShell = .shared,
        startHalted: Bool = true,
        permissions: @escaping @MainActor () -> (accessibility: Bool, screenRecording: Bool) = {
            // Screen Recording via the app's ScreenCaptureKit probe (the cached
            // result; the call also refreshes it). Anything but `.authorized` —
            // not yet probed, denied, an error — counts as missing (fail closed).
            (AXIsProcessTrusted(), PermissionsManager.shared.checkPermission(.screenRecording) == .authorized)
        },
        presentApproval: @escaping @MainActor (ComputerUseApprovalRequest, @escaping @MainActor (Bool) -> Void) -> Void = {
            ComputerUseApprovalController.shared.present($0, respond: $1)
        }
    ) {
        self.ipc = ipc
        self.provider = provider
        self.executor = executor
        self.registry = registry
        self.latch = latch
        self.computerShell = computerShell
        self.halted = startHalted
        self.permissions = permissions
        self.presentPanel = presentApproval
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
            requestApproval(request)
        case "approval_resolved":
            if let approvalId = event.payload["approval_id"] as? String {
                pendingApprovals.remove(approvalId)
                ComputerUseApprovalController.shared.dismiss(approvalId: approvalId)
                // M1: the backend did not accept this TASK (timeout / denied),
                // even if the owner's click raced it locally: no session runs.
                let decision = event.payload["decision"] as? String
                if taskApprovalIds.remove(approvalId) != nil, decision != "approved" {
                    sessionEnded()
                }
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

    private func requestApproval(_ request: ComputerUseApprovalRequest) {
        let ipc = self.ipc
        if request.isTask {
            let granted = permissions()
            var missing: [String] = []
            if !granted.accessibility { missing.append("accessibility") }
            if !granted.screenRecording { missing.append("screen_recording") }
            if !missing.isEmpty {
                // Q4: deny the task. tool.confirm has no reason field, so the
                // reason is logged and carried by the notification (AppState
                // opens the permissions modal naming the missing grants).
                Self.log.notice("Computer-use task denied: missing permissions \(missing.joined(separator: ", "), privacy: .public)")
                NotificationCenter.default.post(name: .computerUsePermissionsMissing, object: self,
                                                userInfo: ["missing": missing])
                Task { try? await ipc.confirmToolExecution(requestId: request.approvalId, approved: false, scope: nil) }
                return
            }
        }
        // Q2: the click is applied SYNCHRONOUSLY (no deferred reopen a kill
        // could race), and only if nothing stopped since the panel was shown.
        let stopsWhenShown = stops
        pendingApprovals.insert(request.approvalId)
        if request.isTask { taskApprovalIds.insert(request.approvalId) }
        presentPanel(request) { [weak self] approved in
            // Ruling 96: answered once. A card a stop already denied sends nothing.
            guard let self, self.pendingApprovals.remove(request.approvalId) != nil else { return }
            var effective = approved
            if request.isTask, approved {
                if self.stops == stopsWhenShown {
                    self.taskApprovalAnswered(requestKindIsTask: true, approved: true)
                    self.live?.sessionStarted(task: request.summary)
                } else {
                    effective = false   // stopped meanwhile: the task is not started
                }
            }
            Task { try? await ipc.confirmToolExecution(requestId: request.approvalId, approved: effective, scope: nil) }
        }
    }

    /// Ruling 96: every approval still on screen is dismissed and answered
    /// `false`, so a stale card can never approve anything after a stop.
    private func denyPendingApprovals() {
        let pending = pendingApprovals
        pendingApprovals.removeAll()
        let ipc = self.ipc
        for id in pending.sorted() {
            ComputerUseApprovalController.shared.dismiss(approvalId: id)
            Task { try? await ipc.confirmToolExecution(requestId: id, approved: false, scope: nil) }
        }
    }

    /// The owner answered an approval. Only an APPROVED TASK reopens the gates
    /// (and starts from a clean state: nothing in flight, no approved commands).
    /// Clearing `ownerHolds` here is intended: a new task is owner-initiated
    /// (Ruling 74, accepted in 13b-1 round 2).
    private func taskApprovalAnswered(requestKindIsTask: Bool, approved: Bool) {
        guard requestKindIsTask, approved else { return }
        stopLocally()
        halted = false
        ownerHolds = false
        executor.halt.clear()
    }

    /// Opens the permissions onboarding for the missing grants. Called by
    /// AppState's single `.computerUsePermissionsMissing` observer.
    static func showPermissionsOnboarding(missing: [String]) {
        let pm = PermissionsManager.shared
        if missing.contains("accessibility"), pm.checkPermission(.accessibility) != .authorized {
            pm.requestPermission(.accessibility)
        }
        if missing.contains("screen_recording"), pm.checkPermission(.screenRecording) != .authorized {
            pm.requestPermission(.screenRecording)
        }
        pm.showPermissionsModal = true
    }

    /// Why perceive/act may not run now, or nil.
    private func gate() -> (act: String, perceive: String)? {
        if halted { return (Self.stoppedAct, "Stopped by the owner") }
        if ownerHolds || feedbackHolds { return (Self.pausedAct, Self.pausedPerceive) }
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
        case "stop":
            stopLocally()
            live?.sessionEnded()
        case "take_over", "pause":
            ownerHolds = true
            holdLocally()
        case "hand_back", "resume":
            ownerHolds = false
            if !halted && !feedbackHolds { executor.halt.clear() }
        default: break
        }
        let ipc = self.ipc
        Task { try? await ipc.sendControl(action: action, mode: mode) }
    }

    private func holdLocally() {
        executor.halt.halt()
        // Ruling 110: what the hold interrupts is answered, never left silent.
        let perceives = inFlight.keys.filter { perceiveOps.contains($0) && !committedReplies.contains($0) }.sorted()
        let act = (actInFlight?.opId).flatMap { committedReplies.contains($0) ? nil : $0 }
        cancelInFlight(keepingCommittedReplies: true)
        let ipc = self.ipc
        for op in perceives {
            trackReply {
                try? await ipc.sendScreenState(ScreenStateProvider.errorPayload(op, Self.pausedPerceive))
            }
        }
        if let act {
            trackReply {
                try? await ipc.sendActResult(LiveActionExecutor.result(act, .failed(Self.interruptedAct, .neutral),
                                                                       used: "ax"))
            }
        }
    }

    /// Hold immediately; serialize begin/submit/cancel and keep the gate closed on failure.
    func sendFeedback(phase: String, id: String, text: String? = nil, askId: String? = nil) {
        guard !halted else { return }
        if phase == "begin" {
            guard feedbackID == nil || feedbackID == id else { return }
            feedbackID = id
            holdLocally()
        } else if feedbackID != id { return }
        let previous = feedbackTask
        let stopVersion = stops
        feedbackTask = Task { [weak self] in
            await previous?.value
            guard let self, !self.halted, self.stops == stopVersion, self.feedbackID == id else { return }
            do {
                if self.feedbackBegunID != id {
                    try await self.ipc.sendFeedback(phase: "begin", id: id, text: nil, askId: nil)
                    guard !self.halted, self.stops == stopVersion, self.feedbackID == id else { return }
                    self.feedbackBegunID = id
                }
                if phase != "begin" {
                    try await self.ipc.sendFeedback(phase: phase, id: id, text: text, askId: askId)
                }
                guard !self.halted, self.stops == stopVersion, self.feedbackID == id else { return }
                if phase != "begin" {
                    self.feedbackID = nil
                    self.feedbackBegunID = nil
                    if !self.ownerHolds { self.executor.halt.clear() }
                }
                self.uiSink.apply(kind: "feedback", payload: ["feedback_id": id,
                    "status": phase == "begin" ? "editing" : (phase == "submit" ? "accepted" : "cancelled"),
                    "local_ack": true])
            } catch {
                guard !self.halted, self.stops == stopVersion, self.feedbackID == id else { return }
                let status: String
                // Only this handler's validation error proves it rejected the correction.
                // Transport/backend-internal errors can happen AFTER acceptance.
                if let ipcError = error as? IPCRequestError,
                   case .backend(_, let code) = ipcError, code == -32600 { status = "rejected" }
                else { status = "error" }
                self.uiSink.apply(kind: "feedback", payload: ["feedback_id": id, "status": status])
            }
        }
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
        live?.killSwitchPressed()
        ComputerUseApprovalController.shared.dismissAll()
        let ipc = self.ipc
        Task { try? await ipc.sendComputerStop() }
    }

    /// J2: the backend went away: same as a stop.
    func backendDisconnected() {
        stopLocally()
        live?.sessionEnded()
        ComputerUseApprovalController.shared.dismissAll()
    }

    /// Synchronous: halt first (so nothing injects), then cancel and forget.
    private func stopLocally() {
        stops += 1
        feedbackID = nil
        feedbackBegunID = nil
        feedbackTask?.cancel()
        feedbackTask = nil
        halted = true
        executor.halt.halt()
        cancelInFlight()
        latch.clearAll()
        // S7: the session's shell ends with it (its run and process groups are
        // killed); the next task gets a fresh one.
        computerShell.endSession()
        denyPendingApprovals()
    }

    private func cancelInFlight(keepingCommittedReplies: Bool = false) {
        generation += 1
        let keep = keepingCommittedReplies ? committedReplies : []
        for (key, entry) in inFlight where !keep.contains(key) { entry.task.cancel() }
        inFlight = inFlight.filter { keep.contains($0.key) }
        perceiveOps.removeAll()
        committedReplies.formIntersection(inFlight.keys)
        // Preserve transport for an action that already finished. Stop/disconnect
        // still cancel everything, including these tracked reply tasks.
        if let act = actInFlight, !keep.contains(act.opId) { act.task.cancel() }
        actInFlight = nil
    }

    private func sessionEnded() {
        stopLocally()
        live?.sessionEnded()
    }

    // MARK: perceive / act

    private func startPerceive(_ payload: [String: Any]) {
        let opId = payload["op_id"] as? String ?? ""
        let ipc = self.ipc
        func refuse(_ text: String) {
            trackReply { try? await ipc.sendScreenState(ScreenStateProvider.errorPayload(opId, text)) }
        }
        if let refusal = gate() { refuse(refusal.perceive); return }
        // Q3: an op_id names one operation; never overwrite a running one.
        if opId.isEmpty { refuse("missing op_id"); return }
        if inFlight[opId] != nil || actInFlight?.opId == opId {
            refuse("duplicate op_id — an operation with that op_id is already running")
            return
        }
        let maxElements = min(max((payload["max_elements"] as? Int) ?? 400, 1), 400)
        // Protocol C17: only an explicit `want_image: false` skips the screenshot
        // (the pre-check and observe polls never read it). Missing means true.
        let wantImage = (payload["want_image"] as? Bool) ?? true
        let (provider, registry) = (self.provider, self.registry)
        let generation = self.generation
        perceiveOps.insert(opId)
        track(opId) { [weak self] in
            let scratch = ElementRegistry()
            let state: [String: Any]
            do {
                state = try await provider.capture(opId: opId, maxElements: maxElements, wantImage: wantImage,
                                                   registry: scratch)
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
                    await agent.sendScreenReply(tagged, opId: opId, generation: generation)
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
        func refuse(_ text: String, notDispatched: Bool = false) {
            trackReply {
                var result = LiveActionExecutor.result(opId, .refused(text, .neutral), used: "ax")
                if notDispatched {
                    var check = result["precheck"] as? [String: Any] ?? [:]
                    check["dispatched"] = false
                    result["precheck"] = check
                }
                try? await ipc.sendActResult(result)
            }
        }
        if let refusal = gate() {
            refuse(refusal.act, notDispatched: actInFlight?.opId != opId && inFlight[opId] == nil)
            return
        }
        if opId.isEmpty { refuse("missing op_id"); return }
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
        if inFlight[opId] != nil {
            refuse("duplicate op_id — an operation with that op_id is already running")
            return
        }
        // Hand the payload over as JSON so the off-main task owns its own copy.
        let data = JSONSerialization.isValidJSONObject(payload) ? try? JSONSerialization.data(withJSONObject: payload) : nil
        let (executor, registry) = (self.executor, self.registry)
        let generation = self.generation
        // R34: the overlay is click-through (and the monitor ignores our events)
        // for exactly as long as the executor may inject; restored after
        // `perform` returns, whatever happened (it always returns).
        let live = self.live
        let injection = live?.injectionBegan()
        let (token, task) = trackWithToken(opId) { [weak self, weak live] in
            let fresh = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                ?? ["op_id": opId]
            let result = await executor.perform(fresh, registry: registry)
            if let injection { await MainActor.run { live?.injectionEnded(injection) } }
            await self?.sendActReply(result, opId: opId, generation: generation)
        }
        actInFlight = (token, opId, task)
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

    /// Claim the one reply on the same actor that handles holds. The claim and
    /// generation check are synchronous; the subsequent send may suspend or
    /// re-enter the agent without making the operation eligible for a second reply.
    private func commitReply(_ opId: String, generation: Int) -> Bool {
        guard !Task.isCancelled, isCurrent(generation), inFlight[opId] != nil else { return false }
        return committedReplies.insert(opId).inserted
    }

    private func sendScreenReply(_ payload: sending [String: Any], opId: String, generation: Int) async {
        guard commitReply(opId, generation: generation) else { return }
        try? await ipc.sendScreenState(payload)
    }

    private func sendActReply(_ payload: sending [String: Any], opId: String, generation: Int) async {
        guard commitReply(opId, generation: generation) else { return }
        try? await ipc.sendActResult(payload)
    }

    /// Refusals/interruption replies are already decided. A second hold must not
    /// cancel their transport or forget them before the first reply is delivered.
    private func trackReply(_ body: @escaping @Sendable () async -> Void) {
        let id = "reply-\(UUID().uuidString)"
        committedReplies.insert(id)
        track(id, body)
    }

    /// Runs `body` off the main actor and remembers it until it finishes.
    private func track(_ opId: String, _ body: @escaping @Sendable () async -> Void) {
        _ = trackWithToken(opId, body)
    }

    private func trackWithToken(_ opId: String,
                                _ body: @escaping @Sendable () async -> Void) -> (UUID, Task<Void, Never>) {
        let key = opId.isEmpty ? UUID().uuidString : opId
        let token = UUID()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await body()
            await self?.finished(key, token)
        }
        inFlight[key] = (token, task)
        return (token, task)
    }

    /// Both entries are matched by the token of the task that finished (Q3).
    private func finished(_ key: String, _ token: UUID) {
        if inFlight[key]?.token == token {
            inFlight.removeValue(forKey: key)
            perceiveOps.remove(key)
            committedReplies.remove(key)
        }
        if actInFlight?.token == token { actInFlight = nil }
    }
}
#endif
