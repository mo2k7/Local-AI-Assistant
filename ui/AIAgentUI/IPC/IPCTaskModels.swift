//
//  IPCTaskModels.swift
//  AIAgentUI
//
//  The wire shapes of tasks and receipts (docs/redesign-protocol.md §15, backend-plan 03 §7):
//  `task.list`, `task.receipt` and the `task` lifecycle events. Field for field with the
//  backend; enum fields decode as `String` and are mapped by `ReceiptWireMapper`, so an unknown
//  value never fails the whole payload. Host facts only: no model text reaches these.
//

import Foundation

struct IPCReceiptCounts: Decodable, Hashable, Sendable {
    let planned, performed, moved, renamed, copied, trashed, created: Int
    let skipped, locked, kept, folders, undone, undoEligible: Int
    let commands, commandsFailed, approvals, approvalsDenied, notesCreated, problems: Int
    let failedCalls: Int

    enum CodingKeys: String, CodingKey {
        case planned, performed, moved, renamed, copied, trashed, created, skipped, locked, kept
        case folders, undone, commands, approvals, problems
        case undoEligible = "undo_eligible", commandsFailed = "commands_failed"
        case approvalsDenied = "approvals_denied", notesCreated = "notes_created"
        case failedCalls = "failed_calls"
    }
}

/// The reply to an owner-requested reversal. Per-operation failures can coexist with successes.
struct IPCFilesUndoResult: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let opID: String
        let status: String
        let reason: String?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case opID = "op_id"
            case status, reason, error
        }
    }

    let taskID: String
    let results: [Entry]
    let outcome: String
    let undoneAtMs: Int64?
    let counts: IPCReceiptCounts

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id", undoneAtMs = "undone_at_ms"
        case results, outcome, counts
    }
}

@MainActor
protocol ReceiptUndoService: TaskListing {
    func filesUndo(taskID: String, opIDs: [String]) async throws -> IPCFilesUndoResult
}

extension IPCClient: ReceiptUndoService {}

struct IPCTaskSummary: Decodable, Sendable {
    let taskID: String
    let origin: String
    let parentTaskID: String?
    let sessionID: String
    let title: String
    let mode: String
    let state: String
    let outcome: String?
    let startedAtMs: Int64
    let endedAtMs: Int64?
    let undoneAtMs: Int64?
    let stoppedAtStep: Int?
    let firstProblem: String?
    let firstProblemTitle: String?
    let counts: IPCReceiptCounts

    enum CodingKeys: String, CodingKey {
        case origin, title, mode, state, outcome, counts
        case taskID = "task_id", parentTaskID = "parent_task_id", sessionID = "session_id"
        case startedAtMs = "started_at_ms", endedAtMs = "ended_at_ms", undoneAtMs = "undone_at_ms"
        case stoppedAtStep = "stopped_at_step", firstProblem = "first_problem"
        case firstProblemTitle = "first_problem_title"
    }
}

struct IPCTaskListResult: Decodable, Sendable {
    let tasks: [IPCTaskSummary]
    let nextBeforeMs: Int64?
    let retention: String
    let store: String

    enum CodingKeys: String, CodingKey {
        case tasks, retention, store
        case nextBeforeMs = "next_before_ms"
    }
}

struct IPCUndoState: Decodable, Sendable {
    let state: String
    let untilMs: Int64?
    let reason: String?
    let checkedAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case state, reason
        case untilMs = "until_ms", checkedAtMs = "checked_at_ms"
    }
}

struct IPCFileOp: Decodable, Sendable {
    let opID: String
    let kind: String
    let source: String
    let destination: String
    let status: String
    let note: String?
    let step: Int
    let planID: String?
    let cause: String
    let atMs: Int64
    let undo: IPCUndoState?

    enum CodingKeys: String, CodingKey {
        case kind, source, destination, status, note, step, cause, undo
        case opID = "op_id", planID = "plan_id", atMs = "at_ms"
    }
}

struct IPCCommandEntry: Decodable, Sendable {
    let runID: String
    let command: String
    let commandTruncated: Bool
    let cwd: String
    let exitCode: Int?
    let durationMs: Int64?
    let status: String
    let note: String?
    let decision: String
    let step: Int
    let background: Bool
    let startedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case command, cwd, status, note, decision, step, background
        case runID = "run_id", commandTruncated = "command_truncated", exitCode = "exit_code"
        case durationMs = "duration_ms", startedAtMs = "started_at_ms"
    }
}

struct IPCApprovalEntry: Decodable, Sendable {
    let approvalID: String
    let tool: String
    let risk: String
    let what: String
    let decision: String
    let autoDenied: Bool
    let viaOwnerAuth: Bool
    let via: String
    let atMs: Int64
    let step: Int

    enum CodingKeys: String, CodingKey {
        case tool, risk, what, decision, via, step
        case approvalID = "approval_id", autoDenied = "auto_denied", viaOwnerAuth = "via_owner_auth"
        case atMs = "at_ms"
    }
}

struct IPCCreatedRef: Decodable, Sendable {
    let noteID: String?
    let sessionID: String?
    let opID: String?
    let path: String?

    enum CodingKeys: String, CodingKey {
        case path
        case noteID = "note_id", sessionID = "session_id", opID = "op_id"
    }
}

struct IPCCreatedEntry: Decodable, Sendable {
    let kind: String
    let name: String
    let location: String
    let detail: String
    let atMs: Int64
    let step: Int
    let ref: IPCCreatedRef?

    enum CodingKeys: String, CodingKey {
        case kind, name, location, detail, step, ref
        case atMs = "at_ms"
    }
}

struct IPCProblem: Decodable, Sendable {
    let id: String
    let code: String
    let kind: String
    let step: Int
    let count: Int
    let title: String
    let text: String
    let path: String?
}

struct IPCTaskReceipt: Decodable, Sendable {
    let schema: Int
    let taskID: String
    let parentTaskID: String?
    let planIDs: [String]
    let sessionID: String
    let requestID: String
    let origin: String
    let title: String
    let mode: String
    let deepThink: Bool
    let state: String
    let outcome: String?
    let ending: String
    let startedAtMs: Int64
    let endedAtMs: Int64?
    let undoneAtMs: Int64?
    let stoppedAtStep: Int?
    let counts: IPCReceiptCounts
    let problems: [IPCProblem]
    let operations: [IPCFileOp]
    let operationsDropped: Int
    let commands: [IPCCommandEntry]
    let commandsDropped: Int
    let approvals: [IPCApprovalEntry]
    let approvalsDropped: Int
    let created: [IPCCreatedEntry]
    let createdDropped: Int
    let usage: IPCUsageRecord?
    let saved: Bool
    let undoCheckedAtMs: Int64?

    enum CodingKeys: String, CodingKey {
        case schema, origin, title, mode, state, outcome, ending, counts, problems, operations
        case commands, approvals, created, usage, saved
        case taskID = "task_id", parentTaskID = "parent_task_id", planIDs = "plan_ids"
        case sessionID = "session_id", requestID = "request_id", deepThink = "deep_think"
        case startedAtMs = "started_at_ms", endedAtMs = "ended_at_ms", undoneAtMs = "undone_at_ms"
        case stoppedAtStep = "stopped_at_step", operationsDropped = "operations_dropped"
        case commandsDropped = "commands_dropped", approvalsDropped = "approvals_dropped"
        case createdDropped = "created_dropped", undoCheckedAtMs = "undo_checked_at_ms"
    }
}

/// The P1 usage a receipt may carry (`usage`, absent when not recorded): only what the app
/// shows; other fields are ignored.
struct IPCUsageRecord: Decodable, Sendable {
    let model: String?
    let inputTokens: Int?
    let outputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case model
        case inputTokens = "input_tokens", outputTokens = "output_tokens"
    }
}

/// A `task` lifecycle event's payload (`started`, `updated`, `finished`).
struct IPCTaskEvent: Decodable, Sendable {
    let taskID: String
    let taskSeq: Int
    let parentTaskID: String?
    let planID: String?
    let requestID: String?
    let sessionID: String?
    let outcome: String?
    let ending: String?
    let counts: IPCReceiptCounts?
    let amended: Bool?
    let problemCodes: [String]?
    let saved: Bool?

    enum CodingKeys: String, CodingKey {
        case outcome, ending, counts, amended, saved
        case taskID = "task_id", taskSeq = "task_seq", parentTaskID = "parent_task_id"
        case planID = "plan_id", requestID = "request_id", sessionID = "session_id"
        case problemCodes = "problem_codes"
    }
}
