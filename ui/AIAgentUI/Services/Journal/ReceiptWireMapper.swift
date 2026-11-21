//
//  ReceiptWireMapper.swift
//  AIAgentUI
//
//  The backend's receipt (`task.receipt`, `task.list`; BACKEND.md R5) → the app's read model.
//  Host facts only: the outcome is the host's; the sentence is `ReceiptBuilder`'s, from counts
//  and operations; problem titles and texts are host templates. An entry the app doesn't know
//  (a new kind) is dropped alone, never the whole receipt. Swift never derives undo state from
//  the disk (C9).
//

import Foundation

@MainActor
enum ReceiptWireMapper {
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1000) }

    /// The receipt of a finished task; nil while it runs (no receipt is built for it).
    static func receipt(_ wire: IPCTaskReceipt, builder: ReceiptBuilder) -> TaskReceipt? {
        guard let id = WireID.uuid(wire.taskID, prefix: "task-"),
              let raw = wire.outcome, let outcome = TaskOutcome(rawValue: raw) else { return nil }
        let operations = wire.operations.compactMap(operation)
        let counts = counts(wire.counts)
        let truncated = wire.operationsDropped > 0 || operations.count < wire.operations.count
        let problems = wire.problems.compactMap(problem)
        let created = wire.created.compactMap(created)
        let started = date(wire.startedAtMs)
        let ended = wire.endedAtMs.map(date)
        let facts = ReceiptFacts(operations: operations, plannedChangeCount: counts.planned,
                                 failure: failure(wire, outcome: outcome),
                                 stoppedAtStep: wire.stoppedAtStep,
                                 undoneAt: wire.undoneAtMs.map(date),
                                 createdNoteCount: counts.notesCreated,
                                 countsOverride: truncated ? counts : nil)
        let mode = AgentMode(rawValue: wire.mode) ?? .direct
        let usage = Usage(model: wire.usage?.model ?? "", tokensIn: wire.usage?.inputTokens ?? 0,
                          tokensOut: wire.usage?.outputTokens ?? 0,
                          duration: max(0, (ended ?? started).timeIntervalSince(started)),
                          stepsRun: 0, stepsTotal: 0, mode: mode, deepThink: wire.deepThink)
        var receipt = builder.receipt(id: id, title: wire.title, facts: facts, problems: problems,
                                      commands: wire.commands.compactMap(command),
                                      approvals: wire.approvals.compactMap(approval),
                                      created: created, usage: usage, startedAt: started,
                                      endedAt: ended, outcome: outcome)
        receipt.wireID = wire.taskID
        receipt.counts = counts
        receipt.operationsTruncated = truncated
        let sectionSizes: [(ReceiptSection, Int, Int, Int)] = [
            (.changes, operations.count, wire.operations.count, wire.operationsDropped),
            (.commands, receipt.commands.count, wire.commands.count, wire.commandsDropped),
            (.approvals, receipt.approvals.count, wire.approvals.count, wire.approvalsDropped),
            (.created, created.count, wire.created.count, wire.createdDropped),
        ]
        var totals: [ReceiptSection: Int] = [:]
        for (section, visible, received, omitted) in sectionSizes {
            let (total, overflow) = received.addingReportingOverflow(max(0, omitted))
            if !overflow && visible < total { totals[section] = total }
        }
        receipt.incompleteSectionTotals = totals.isEmpty ? nil : totals
        receipt.usageRecorded = wire.usage != nil
        return receipt
    }

    /// `lost_access` names the folder; otherwise a failed task's first failing problem.
    private static func failure(_ wire: IPCTaskReceipt, outcome: TaskOutcome) -> ReceiptFacts.Failure? {
        if let lost = wire.problems.first(where: { $0.code == "lost_access" }) {
            let folder = lost.path.map { ($0 as NSString).deletingLastPathComponent } ?? ""
            return .lostAccess(path: folder.isEmpty ? "a folder" : folder, step: lost.step)
        }
        guard outcome == .failed, let first = wire.problems.first(where: { $0.kind == "fail" }) else { return nil }
        return .stepFailed(step: first.step)
    }

    static func operation(_ wire: IPCFileOp) -> FileOperation? {
        guard let kind = FileOperation.Kind(rawValue: wire.kind),
              let id = WireID.uuid(wire.opID, prefix: "op-") else { return nil }
        let status = FileOperation.Status(rawValue: wire.status) ?? .skipped
        let undo = wire.undo.flatMap { state -> OperationUndoState? in
            guard let value = OperationUndoState.State(rawValue: state.state) else { return nil }
            return OperationUndoState(state: value, until: state.untilMs.map(date),
                                      reason: state.reason.flatMap(UndoReason.init(rawValue:)),
                                      checkedAt: state.checkedAtMs.map(date))
        }
        var note = wire.note
        if status == .cantUndo { note = undo?.reason?.cantUndoText ?? Journal.movedReason }
        return FileOperation(id: id, kind: kind, source: wire.source, destination: wire.destination,
                             status: status, note: note, wireID: wire.opID, undo: undo)
    }

    static func command(_ wire: IPCCommandEntry) -> CommandRecord? {
        guard let id = WireID.uuid(wire.runID, prefix: "shell-") else { return nil }
        let status: StepStatus
        switch wire.status {
        case "ok": status = .ok
        case "fail": status = .fail
        case "stopped": status = .stopped
        case "denied": status = .denied
        case "notRun": status = .notRun
        case "running": status = .running
        default: return nil
        }
        return CommandRecord(id: id, command: wire.command, cwd: wire.cwd,
                             exitCode: wire.exitCode.map { Int32(clamping: $0) },
                             duration: TimeInterval(wire.durationMs ?? 0) / 1000, status: status,
                             note: wire.note ?? "", runID: wire.runID)
    }

    static func approval(_ wire: IPCApprovalEntry) -> ApprovalRecord? {
        guard let id = WireID.uuid(wire.approvalID, prefix: "approval-"),
              let risk = Risk(rawValue: wire.risk) else { return nil }
        let decision: ApprovalDecision
        switch wire.decision {
        case "once": decision = .allowOnce
        case "always": decision = .alwaysAllow
        case "deny": decision = .deny
        case "timeout": decision = .timedOut
        default: return nil
        }
        return ApprovalRecord(id: id, risk: risk, what: wire.what, decision: decision,
                              viaTouchID: wire.viaOwnerAuth, at: date(wire.atMs))
    }

    static func created(_ wire: IPCCreatedEntry) -> CreatedItem? {
        guard let kind = CreatedItem.Kind(rawValue: wire.kind) else { return nil }
        let ref: CreatedRef?
        if kind == .note, let note = wire.ref?.noteID {
            ref = .note(id: note, sessionID: wire.ref?.sessionID)
        } else if kind != .note, let path = wire.ref?.path {
            ref = .path(path, opID: wire.ref?.opID)
        } else {
            ref = nil
        }
        return CreatedItem(name: wire.name, location: wire.location, detail: wire.detail, kind: kind, ref: ref)
    }

    static func problem(_ wire: IPCProblem) -> Problem? {
        guard let id = WireID.uuid(wire.id, prefix: "problem-") else { return nil }
        return Problem(id: id, kind: StepStatus(rawValue: wire.kind) ?? .warn, step: wire.step,
                       title: wire.title, text: wire.text)
    }

    static func counts(_ wire: IPCReceiptCounts) -> ReceiptCounts {
        ReceiptCounts(planned: wire.planned, performed: wire.performed, moved: wire.moved,
                      renamed: wire.renamed, copied: wire.copied, trashed: wire.trashed,
                      created: wire.created, skipped: wire.skipped, locked: wire.locked,
                      kept: wire.kept, folders: wire.folders, undone: wire.undone,
                      undoEligible: wire.undoEligible, commands: wire.commands,
                      commandsFailed: wire.commandsFailed, approvals: wire.approvals,
                      approvalsDenied: wire.approvalsDenied, notesCreated: wire.notesCreated,
                      problems: wire.problems, failedCalls: wire.failedCalls)
    }

    /// A Task History row; nil for a task still running (it shows live in the timeline).
    static func historyItem(_ wire: IPCTaskSummary) -> TaskHistoryItem? {
        guard let id = WireID.uuid(wire.taskID, prefix: "task-"),
              let raw = wire.outcome, let outcome = TaskOutcome(rawValue: raw) else { return nil }
        return TaskHistoryItem(id: id, title: wire.title, outcome: outcome,
                               startedAt: date(wire.startedAtMs), detail: detail(wire, outcome: outcome))
    }

    /// "24 changes", "3 changes, 1 skipped", the host's first problem title, "Stopped at step 2".
    static func detail(_ wire: IPCTaskSummary, outcome: TaskOutcome) -> String {
        let c = wire.counts
        func changes(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }
        switch outcome {
        case .succeeded:
            if c.performed > 0 { return changes(c.performed) }
            if c.notesCreated > 0 { return c.notesCreated == 1 ? "1 note" : "\(c.notesCreated) notes" }
            return "Succeeded"
        case .partlySucceeded:
            return "\(changes(c.performed)), \(c.skipped + c.locked + c.kept) skipped"
        case .failed:
            return wire.firstProblemTitle ?? "Failed"
        case .stoppedByYou:
            return wire.stoppedAtStep.map { "Stopped at step \($0)" } ?? "Stopped"
        case .undone:
            return "\(changes(c.undone)) undone"
        }
    }
}
