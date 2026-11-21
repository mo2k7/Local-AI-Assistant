//
//  ReceiptModels.swift
//  AIAgentUI
//
//  Redesign contract (contracts/models.md § Journal, receipt). These are a read model of
//  backend data (CONFLICTS C9): Swift never moves, renames or trashes a file.
//

import Foundation

struct FileOperation: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let kind: Kind
    let source: String
    let destination: String
    var status: Status
    var note: String?         // "Skipped: open in Preview"
    /// The backend's op id (`op-<32 hex>`), sent back in `files.undo`. Nil in fixtures.
    var wireID: String? = nil
    /// The backend's undo state (BACKEND.md R5). Swift never derives it from the disk (C9).
    var undo: OperationUndoState? = nil

    enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case move, rename, copy, trash, create
    }

    enum Status: String, Codable, Hashable, Sendable, CaseIterable {
        case done, skipped, locked, kept, undone, cantUndo
    }
}

/// The backend's undo answer for one operation (`operations[].undo`).
struct OperationUndoState: Hashable, Codable, Sendable {
    enum State: String, Codable, Hashable, Sendable {
        case available, unavailable, undone, unknown
    }
    let state: State
    let until: Date?
    let reason: UndoReason?
    let checkedAt: Date?
}

/// Why the backend can't undo a change. The copy is the app's; the reason is the host's.
enum UndoReason: String, Codable, Hashable, Sendable, CaseIterable {
    case changed, occupied, expired, outsideRoots = "outside_roots", blocked,
         tooLarge = "too_large", cap, interrupted

    var cantUndoText: String {
        switch self {
        case .changed: return "Can't undo: it changed after this task"
        case .occupied: return "Can't undo: something else is in its old place"
        case .expired: return "Can't undo: the 24-hour undo window has closed"
        case .outsideRoots: return "Can't undo: its folder isn't one the agent may change now"
        case .blocked: return "Can't undo: that place is protected"
        case .tooLarge: return "Can't undo: it was too large to check"
        case .cap: return "Can't undo: this task changed more than 2,000 items"
        case .interrupted: return "Can't undo: the agent stopped before this change was saved"
        }
    }
}

/// Host counts (BACKEND.md R5 `counts`). The receipt sentence uses these when the backend
/// listed fewer operations than it counted.
struct ReceiptCounts: Hashable, Codable, Sendable {
    let planned, performed, moved, renamed, copied, trashed, created: Int
    let skipped, locked, kept, folders, undone, undoEligible: Int
    let commands, commandsFailed, approvals, approvalsDenied, notesCreated, problems: Int
    let failedCalls: Int
}

enum ReceiptRetention: String, Codable, Hashable, Sendable, CaseIterable {
    case days7, days30, days90, forever

    var label: String {
        switch self {
        case .days7: return "7 days"
        case .days30: return "30 days"
        case .days90: return "90 days"
        case .forever: return "Until you delete them"
        }
    }
}

enum TaskOutcome: String, Codable, Hashable, Sendable, CaseIterable {
    case succeeded, partlySucceeded, failed, stoppedByYou, undone
}

enum ReceiptSection: String, CaseIterable, Codable, Hashable, Sendable {
    case changes, commands, approvals, created, usage
}

struct CommandRecord: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let command: String
    let cwd: String
    let exitCode: Int32?
    let duration: TimeInterval
    let status: StepStatus
    let note: String
    /// The backend's run id (`shell-<uuid>`), for "Open in Terminal Tab".
    var runID: String? = nil
}

struct ApprovalRecord: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let risk: Risk
    let what: String
    let decision: ApprovalDecision
    let viaTouchID: Bool
    let at: Date
}

struct Problem: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let kind: StepStatus
    let step: Int
    let title: String
    let text: String
}

struct TaskReceipt: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let title: String                        // "Tidy Downloads"
    var outcome: TaskOutcome
    var sentence: String                     // built by ReceiptBuilder from counts ONLY
    var problems: [Problem]                  // shown first
    var operations: [FileOperation]          // grouped by destination folder in UI
    var commands: [CommandRecord]
    var approvals: [ApprovalRecord]
    var created: [CreatedItem]               // notes, documents
    var usage: Usage                         // model, tokens in/out, time, steps x of y, mode
    let startedAt: Date
    var endedAt: Date?
    /// When the owner undid the task (BACKEND.md R5); nil unless the outcome is `.undone`.
    var undoneAt: Date? = nil
    /// The backend's task id (`task-<32 hex>`); nil in fixtures.
    var wireID: String? = nil
    /// Host counts; the only numbers the sentence may use when operations were truncated.
    var counts: ReceiptCounts? = nil
    /// True when the backend operations list is shorter than its counts.
    var operationsTruncated: Bool = false
    /// The host's full row counts when a detail list was capped or contained newer entry kinds.
    /// Optional so older saved receipts still decode.
    var incompleteSectionTotals: [ReceiptSection: Int]? = nil
    /// True when the backend recorded token usage for this task (P1 / R6 decide the display).
    var usageRecorded: Bool = false
}

struct CreatedItem: Hashable, Codable, Sendable {
    let name: String
    let location: String
    let detail: String
    /// What was created (BACKEND.md R5 `created[].kind`).
    let kind: Kind
    /// Where it is: the note, or the path the change made (Created › Open reveals it).
    var ref: CreatedRef? = nil

    enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case note, folder, file
    }
}

enum CreatedRef: Hashable, Codable, Sendable {
    case note(id: String, sessionID: String?)
    case path(String, opID: String?)
}

struct Usage: Hashable, Codable, Sendable {
    let model: String
    let tokensIn: Int
    let tokensOut: Int
    let duration: TimeInterval
    let stepsRun: Int
    let stepsTotal: Int
    let mode: AgentMode
    let deepThink: Bool
}
