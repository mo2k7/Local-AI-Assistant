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
    let inode: UInt64
    let mtime: Date
    var status: Status
    var note: String?         // "Skipped: open in Preview"

    enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case move, rename, copy, trash, create
    }

    enum Status: String, Codable, Hashable, Sendable, CaseIterable {
        case done, skipped, locked, kept, undone, cantUndo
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
}

struct CreatedItem: Hashable, Codable, Sendable {
    let name: String
    let location: String
    let detail: String
    /// What was created (BACKEND.md R5 `created[].kind`).
    let kind: Kind

    enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case note, folder, file
    }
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
