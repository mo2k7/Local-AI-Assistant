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
    init(ipc: IPCClient) { self.ipc = ipc }

    /// Routes "computer" domain system events. Wire from AppDelegate's onSystemEvent.
    func handle(_ event: IPCSystemEvent) {
        guard event.domain == "computer" else { return }
        // Presence overlay events carry no request_id; drive the overlay before the
        // request-scoped guard below.
        switch event.action {
        case "step", "done", "error":
            PresenceOverlayController.shared.update(PresenceState.from(action: event.action, payload: event.payload))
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
            let shot = try await ScreenCaptureService.shared.captureScreen()
            let sizePt = NSScreen.main?.frame.size ?? .zero
            try await ipc.sendComputerCaptureResponse(
                requestId: requestId,
                imageBase64: shot.imageData.base64EncodedString(),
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
