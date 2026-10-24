//
//  RunModels.swift
//  AIAgentUI
//
//  Redesign contract (contracts/models.md § Agent run, Approvals, Access requests).
//

import Foundation

// MARK: - Agent run

enum AgentMode: String, Codable, Hashable, Sendable, CaseIterable {
    case direct, plan, teacher
}

enum StepStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case pending, running, waiting, ok, warn, fail, stopped, denied, notRun, undone
}

struct StepNode: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var index: Int            // 1-based, shown as "Step 3 of 6"
    var title: String
    var meta: String          // "48 files · 0.3s"
    var status: StepStatus
    var startedAt: Date?
    var duration: TimeInterval?
    var toolCall: StepToolCall?
    var isUserCorrection: Bool   // blue "You" node
}

struct StepToolCall: Hashable, Codable, Sendable {
    let tool: Tool
    let name: String
    let arguments: [String: String]
}

// MARK: - Approvals

struct ApprovalRequest: Identifiable, Hashable, Codable, Sendable {
    let id: String            // backend approval_id ("approval-<uuid>"), echoed in tool.confirm
    let risk: Risk
    let tool: String          // "Shell · sudo"
    let icon: String          // prototype key → foundations/icons.md
    let title: String         // "Delete build/ in ~/Code/ledger"
    let sentence: String
    let verbatim: String      // exact command / action, shown with line count
    let target: String
    let whatHappens: String
    let undo: UndoInfo        // .canUndo(String) / .cantUndo(String)
    let permission: String
    let why: String           // agent's reason, own words
    let askedBy: String       // "Step 4 · Move and rename files"
    /// Host-sent expiry; nil until the backend sends one (BACKEND.md R1). The host owns
    /// auto-deny (CONFLICTS C3, C16): the UI only displays this, it never times out itself.
    let deadline: Date?
    let offersAlways: Bool    // backend offers_always; Always Allow is shown only when true (C17)
    let requiresOwnerAuth: Bool // backend requires_owner_auth; Allow runs owner auth first whatever the risk (C1)
}

enum UndoInfo: Hashable, Codable, Sendable {
    case canUndo(String)
    case cantUndo(String)
}

/// Wire: `tool.confirm` decision "deny" | "once" | "always". `timedOut` is only ever
/// reported by the host; the UI never sends it.
enum ApprovalDecision: String, Codable, Hashable, Sendable, CaseIterable {
    case deny, allowOnce, alwaysAllow, timedOut

    /// The `decision` value sent in `tool.confirm`; nil for `timedOut` (never sent).
    var wireDecision: String? {
        switch self {
        case .deny: return "deny"
        case .allowOnce: return "once"
        case .alwaysAllow: return "always"
        case .timedOut: return nil
        }
    }
}

// MARK: - Access requests (first run / just-in-time)

enum NeedsAccess: Hashable, Codable, Sendable {
    case folder(String)
    case accessibility
    case screenRecording
    case notifications
}
