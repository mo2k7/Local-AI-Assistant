import Foundation

/// One pending computer-use approval, decoded from a backend
/// `computer`/`approval_request` lifecycle event.
///
/// Two flavours share the shape:
/// - `kind == "task"`: approve the whole computer-use task before any session
///   starts (`approvalId` is the prompt request id).
/// - per-action (`run_shell` / `safety_decision` / `high_stakes_text`): approve
///   one action inside a running session (`approvalId` is a unique
///   `cu-approval-<uuid>`).
///
/// Either way the answer goes back as IPC `tool.confirm {request_id: approvalId,
/// approved}`; anything else (no answer, timeout, kill switch) is a denial.
struct ComputerUseApprovalRequest: Sendable, Equatable, Identifiable {
    struct SafetyNote: Sendable, Equatable {
        let decision: String
        let explanation: String
    }

    let approvalId: String
    let kind: String
    let reasons: [String]
    let actionType: String
    /// The EXACT command / URL / text / task — shown verbatim, never paraphrased.
    let summary: String
    let safety: [SafetyNote]
    let timeoutSeconds: Double?

    var id: String { approvalId }

    static func from(payload: [String: Any]) -> ComputerUseApprovalRequest? {
        guard let approvalId = payload["approval_id"] as? String, !approvalId.isEmpty else {
            return nil
        }
        let kind = (payload["kind"] as? String) ?? "action"
        let reasons = (payload["reasons"] as? [String]) ?? []
        let actionType = (payload["action_type"] as? String) ?? ""
        let summary = (payload["summary"] as? String) ?? ""
        let safety: [SafetyNote] = ((payload["safety"] as? [[String: Any]]) ?? []).map {
            SafetyNote(
                decision: ($0["decision"] as? String) ?? "",
                explanation: ($0["explanation"] as? String) ?? ""
            )
        }
        let timeout = (payload["timeout_seconds"] as? Double)
            ?? (payload["timeout_seconds"] as? Int).map(Double.init)
        return ComputerUseApprovalRequest(
            approvalId: approvalId, kind: kind, reasons: reasons, actionType: actionType,
            summary: summary, safety: safety, timeoutSeconds: timeout
        )
    }

    var isTask: Bool { kind == "task" }

    /// Ruling 99: shell commands run with the TCC responsibility disclaimed.
    static let shellPermissionNote = "Runs without this app's Accessibility or Screen Recording permission. "
        + "If macOS asks you to grant a permission for it, choose Don't Allow unless you expect it."

    /// Extra line for the card (shell commands only).
    var permissionNote: String? { isShellCommand ? Self.shellPermissionNote : nil }
    var isShellCommand: Bool { actionType == "run_shell" || reasons.contains("run_shell") }
    var hasSafetyDecision: Bool { !safety.isEmpty || reasons.contains("safety_decision") }

    var headline: String {
        if isTask { return "Allow the agent to operate your computer?" }
        if isShellCommand { return "Run this shell command?" }
        if hasSafetyDecision { return "Gemini flagged this action — allow it?" }
        if reasons.contains("high_stakes_text") || actionType == "type_text" {
            return "Type this text?"
        }
        if actionType == "navigate" { return "Open this web page?" }
        return "Allow this action?"
    }

    /// Label above the verbatim `summary` block.
    var summaryLabel: String {
        if isTask { return "Task" }
        switch actionType {
        case "run_shell": return "Command (runs in the sandboxed shell exactly as shown)"
        case "type_text": return "Text to type"
        case "navigate": return "URL"
        default: return "Action (\(actionType.isEmpty ? "unknown" : actionType))"
        }
    }
}
