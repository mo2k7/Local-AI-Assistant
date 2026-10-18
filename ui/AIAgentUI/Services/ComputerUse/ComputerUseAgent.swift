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
/// Perception and actions run off the main actor, in tasks the kill switch
/// cancels locally (it never waits for the backend). Ids resolve through one
/// registry (`ElementRegistry.shared` in the app, Ruling 20). Approved shell
/// commands are forgotten whenever a session ends, is stopped, or the kill
/// switch fires (Ruling 55b). Nothing here starts the microphone: voice is
/// push-to-talk only (T13b-2).
@MainActor
final class ComputerUseAgent {
    private let ipc: any LiveComputerIPC
    private let provider: ScreenStateProvider
    private var executor: LiveActionExecutor
    private let registry: ElementRegistry
    private let latch: ShellApprovalLatch
    private var inFlight: [String: (token: UUID, task: Task<Void, Never>)] = [:]

    var uiSink: any LiveUISink = NoopLiveUISink()

    /// The overlay's interactive regions, for the executor's own-app refusal
    /// (Ruling 43). nil here; T13b-2 sets `LiveOverlayController.shared`.
    var overlayHitTester: (any OverlayHitTesting)? {
        didSet { executor.overlay = overlayHitTester }
    }

    /// perceive/act operations still running (tests).
    var inFlightCount: Int { inFlight.count }

    init(
        ipc: any LiveComputerIPC,
        provider: ScreenStateProvider = .live,
        executor: LiveActionExecutor = LiveActionExecutor(),
        registry: ElementRegistry = .shared,
        latch: ShellApprovalLatch = .shared
    ) {
        self.ipc = ipc
        self.provider = provider
        self.executor = executor
        self.registry = registry
        self.latch = latch
        self.executor.overlay = nil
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
            if Self.endsSession(kind: kind, payload: event.payload) { sessionEnded() }
        case "approval_request":
            // Task approval before a session (orchestrator). Answered with
            // tool.confirm for this exact approval id; no answer = denied.
            guard let request = ComputerUseApprovalRequest.from(payload: event.payload) else { return }
            let ipc = self.ipc
            ComputerUseApprovalController.shared.present(request) { approved in
                Task { @MainActor in
                    try? await ipc.confirmToolExecution(requestId: request.approvalId, approved: approved, scope: nil)
                }
            }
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
        if action == "stop" { stopLocally() }
        let ipc = self.ipc
        Task { try? await ipc.sendControl(action: action, mode: mode) }
    }

    func sendSteer(kind: String, text: String? = nil, askId: String? = nil, point: CGPoint? = nil,
                   elementId: Int? = nil) {
        let ipc = self.ipc
        Task { try? await ipc.sendSteer(kind: kind, text: text, askId: askId, point: point, elementId: elementId) }
    }

    /// ⌘⌥Esc: stop all local work NOW (cancel in-flight perceive/act, forget
    /// approved commands, drop the task approval prompt), then tell the
    /// backend, without waiting for it.
    func killSwitch() {
        stopLocally()
        ComputerUseApprovalController.shared.dismissAll()
        let ipc = self.ipc
        Task { try? await ipc.sendComputerStop() }
    }

    private func stopLocally() {
        for entry in inFlight.values { entry.task.cancel() }
        inFlight.removeAll()
        latch.clearAll()
    }

    private func sessionEnded() {
        latch.clearAll()
    }

    // MARK: perceive / act

    private func startPerceive(_ payload: [String: Any]) {
        let opId = payload["op_id"] as? String ?? ""
        let maxElements = min(max((payload["max_elements"] as? Int) ?? 400, 1), 400)
        let (provider, ipc) = (self.provider, self.ipc)
        track(opId) {
            let state: [String: Any]
            do {
                state = try await provider.capture(opId: opId, maxElements: maxElements)
            } catch {
                return  // cancelled (kill switch / stop): no reply
            }
            guard !Task.isCancelled else { return }
            try? await ipc.sendScreenState(state)
        }
    }

    private func startAct(_ payload: [String: Any]) {
        let opId = payload["op_id"] as? String ?? ""
        // Hand the payload over as JSON so the off-main task owns its own copy.
        let data = JSONSerialization.isValidJSONObject(payload) ? try? JSONSerialization.data(withJSONObject: payload) : nil
        let (executor, registry, ipc) = (self.executor, self.registry, self.ipc)
        track(opId) {
            let fresh = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                ?? ["op_id": opId]
            let result = await executor.perform(fresh, registry: registry)
            guard !Task.isCancelled else { return }   // stopped: no reply
            try? await ipc.sendActResult(result)
        }
    }

    /// Runs `body` off the main actor and remembers it until it finishes.
    private func track(_ opId: String, _ body: @escaping @Sendable () async -> Void) {
        let key = opId.isEmpty ? UUID().uuidString : opId
        let token = UUID()
        inFlight[key]?.task.cancel()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await body()
            await self?.finished(key, token)
        }
        inFlight[key] = (token, task)
    }

    private func finished(_ key: String, _ token: UUID) {
        if inFlight[key]?.token == token { inFlight.removeValue(forKey: key) }
    }
}
#endif
