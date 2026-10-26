//
//  RunEvent.swift
//  AIAgentUI
//
//  Redesign contract (contracts/models.md § Events from agent_host). Renamed from the
//  package's `AgentEvent` (AIAgentCore already exports one).
//
//  Three cases are additions for what `agent_host` sends today (see handoff/status/T01.md):
//  `assistantText` (stream deltas), `planProposed` (the `plan_ready` status carries a string
//  plan id and no change count) and `runCompleted` (a final result with no journal-backed
//  receipt, BACKEND.md R5). `planReady(planID:changeCount:)` and `finished` stay for when the
//  backend sends structured plans (R4) and receipts (R5).
//

import Foundation

enum RunEvent: Sendable, Equatable {
    case stepStarted(StepNode)
    case stepUpdated(StepNode)
    case toolOutput(stepID: String, chunk: String)
    case needsApproval(ApprovalRequest)
    /// Effective resolution confirmed by the host.
    case approvalResolved(String, ApprovalDecision)
    /// An optimistic owner answer sent to a legacy backend, not host confirmation.
    case approvalAnswered(String, ApprovalDecision)
    case needsAccess(NeedsAccess, reason: String)
    case planReady(planID: UUID, changeCount: Int)
    case computerUse(ComputerUseEvent)
    case finished(TaskReceipt)
    case error(String)

    // MARK: Additions (T01) for today's wire format

    /// A model text delta (`stream` message). `isDone` marks the last chunk.
    case assistantText(delta: String, isDone: Bool)
    /// `plan_ready` status as the backend sends it today: the backend's own plan id
    /// ("plan-<hex>"), no change count. Answering it still goes through the T0 card (C18).
    case planProposed(planID: String)
    /// The run ended (`result` message) but no receipt can be built honestly yet (R5).
    case runCompleted
}

enum ComputerUseEvent: Sendable, Equatable {
    case cursor(x: Double, y: Double, label: String)
    case step(Int, of: Int, String)
    case paused
    case resumed
    case handedBack
}
