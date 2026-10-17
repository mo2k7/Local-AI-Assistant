#if os(macOS)
import Foundation
import AppKit

extension Notification.Name {
    /// Posted when a computer-use request arrives but Accessibility / Screen
    /// Recording are missing. The app surfaces the permissions onboarding UI so
    /// the refusal becomes actionable (Plan 5 Task 1).
    static let computerUsePermissionsMissing =
        Notification.Name("computerUsePermissionsMissing")
}

@MainActor
final class ComputerUseAgent {
    private let ipc: IPCClient
    private let executor = MacActionExecutor()
    private lazy var voice = VoiceIO(ipc: ipc)
    init(ipc: IPCClient) { self.ipc = ipc }

    /// Routes "computer" domain system events. Wire from AppDelegate's onSystemEvent.
    func handle(_ event: IPCSystemEvent) {
        guard event.domain == "computer" else { return }
        // Presence/voice events carry no request_id; handle them before the
        // request-scoped guard below.
        switch event.action {
        case "step", "ask", "listening":
            // A session is live — make sure the mic is streaming so the user can
            // interject or barge in (backend VAD/STT decide what to do with it).
            if !voice.isCapturing { voice.startCapture(continuous: true) }
            PresenceOverlayController.shared.update(PresenceState.from(action: event.action, payload: event.payload))
            return
        case "done", "error":
            voice.stopCapture(endUtterance: false)
            PresenceOverlayController.shared.update(PresenceState.from(action: event.action, payload: event.payload))
            // The backend denies anything still pending when a session ends.
            ComputerUseApprovalController.shared.dismissAll()
            return
        case "approval_request":
            // Task approval (before a session) or per-action approval (shell
            // command, Gemini safety decision, high-stakes typing). Shown in a
            // floating panel above the presence overlay; answered with
            // tool.confirm for this exact approval id. No answer = denied.
            guard let request = ComputerUseApprovalRequest.from(payload: event.payload) else { return }
            let ipc = self.ipc
            ComputerUseApprovalController.shared.present(request) { approved in
                Task { @MainActor in
                    // On failure the backend times the approval out → denied.
                    try? await ipc.confirmToolExecution(requestId: request.approvalId, approved: approved)
                }
            }
            return
        case "approval_resolved":
            if let approvalId = event.payload["approval_id"] as? String {
                ComputerUseApprovalController.shared.dismiss(approvalId: approvalId)
            }
            return
        case "speak":
            if let b64 = event.payload["pcm_b64"] as? String,
               let data = Data(base64Encoded: b64) {
                let rate = (event.payload["sample_rate"] as? Int) ?? 24000
                voice.playPCM(data, sampleRate: rate)
            }
            return
        default:
            break
        }
        guard let requestId = event.payload["request_id"] as? String else { return }
        switch event.action {
        case "capture": Task { await self.doCapture(requestId) }
        case "execute": Task { await self.doExecute(requestId, payload: event.payload) }
        default: break
        }
    }

    private func permissionsOK() -> Bool {
        let pm = PermissionsManager.shared
        return pm.checkPermission(.accessibility) == .authorized
            && pm.checkPermission(.screenRecording) == .authorized
    }

    /// Makes a `permissions_missing` refusal actionable: triggers the OS prompts
    /// for the two permissions computer-use requires and surfaces the onboarding
    /// UI. Idempotent — granting from another flow simply no-ops here.
    private func onPermissionsMissing() {
        let pm = PermissionsManager.shared
        if pm.checkPermission(.accessibility) != .authorized {
            pm.requestPermission(.accessibility)
        }
        if pm.checkPermission(.screenRecording) != .authorized {
            pm.requestPermission(.screenRecording)
        }
        // Open the existing permissions surface focused on what we still need.
        pm.showPermissionsModal = true
        NotificationCenter.default.post(name: .computerUsePermissionsMissing, object: nil)
    }

    private func doCapture(_ requestId: String) async {
        guard permissionsOK() else {
            onPermissionsMissing()
            try? await ipc.sendComputerCaptureResponse(requestId: requestId, imageBase64: "", widthPt: 0, heightPt: 0, error: "permissions_missing")
            return
        }
        do {
            // Computer-use requires PNG (the CU model rejects JPEG in function
            // responses). Point size drives coordinate denormalization.
            let png = try await ScreenCaptureService.shared.capturePNG()
            let sizePt = NSScreen.main?.frame.size ?? .zero
            try await ipc.sendComputerCaptureResponse(
                requestId: requestId,
                imageBase64: png.base64EncodedString(),
                widthPt: Int(sizePt.width), heightPt: Int(sizePt.height))
        } catch {
            try? await ipc.sendComputerCaptureResponse(requestId: requestId, imageBase64: "", widthPt: 0, heightPt: 0, error: "\(error)")
        }
    }

    private func doExecute(_ requestId: String, payload: [String: Any]) async {
        guard permissionsOK() else {
            onPermissionsMissing()
            try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: false, error: "permissions_missing"); return
        }
        guard let actionDict = payload["action"] as? [String: Any],
              let action = ComputerAction.decode(actionDict) else {
            try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: false, error: "bad_action"); return
        }
        let result = await executor.execute(action)
        switch result {
        case .success: try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: true)
        case .failure(let e): try? await ipc.sendComputerExecuteResponse(requestId: requestId, ok: false, error: "\(e)")
        }
    }
}
#endif
