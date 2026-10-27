//
//  RunInboxSource.swift
//  AIAgentUI
//
//  Session 4. The Inbox's rows from the runs the app already observes, until Session 2's
//  `inbox.*` (which adds background runs and routines) is on main: a Needs You run's open
//  question, each approval card a run is waiting on, and every ended run's result.
//  Approvals still answer through `tool.confirm` (the approval card), never `run.answer`.
//

import Foundation

enum RunInboxSource {
    @MainActor
    static func rows(store: RunStore) -> [InboxRow] {
        var rows: [InboxRow] = []
        for entry in store.entriesInOrder {
            let snapshot = entry.snapshot
            let task = snapshot.spec.task
            let workspace = snapshot.spec.workspaceID
            let events = entry.events

            let resolved = Set(events.filter { $0.kind == .approvalResolved }
                .compactMap { $0.payload["approval_id"]?.string })
            for event in events where event.kind == .approval {
                guard let approvalID = event.payload["approval_id"]?.string, !resolved.contains(approvalID) else { continue }
                let request = approval(event.payload, id: approvalID, task: task)
                rows.append(InboxRow(id: approvalID, kind: .approval, runID: snapshot.id, workspaceID: workspace,
                                     title: request.title, from: task, createdMs: event.atMs, choices: [],
                                     questionID: nil, approval: request, outcome: nil, sentence: nil))
            }

            if snapshot.state == .needsYou, snapshot.approvalsWaiting == 0 {
                let question = events.last { $0.kind == .question }
                let questionID = question?.payload["question_id"]?.string
                rows.append(InboxRow(
                    id: "question-\(snapshot.id)-\(questionID ?? "open")", kind: .question, runID: snapshot.id,
                    workspaceID: workspace,
                    title: question?.payload["text"]?.string ?? RunCardFacts.stepLine(snapshot), from: task,
                    createdMs: question?.atMs ?? snapshot.startedMs, choices: question?.payload["choices"]?.strings ?? [],
                    questionID: questionID, approval: nil, outcome: nil, sentence: nil))
            }

            if snapshot.state.isTerminal {
                let finished = events.last { $0.kind == .finished }
                rows.append(InboxRow(
                    id: "result-\(snapshot.id)", kind: .result, runID: snapshot.id, workspaceID: workspace, title: task,
                    from: task, createdMs: snapshot.endedMs ?? snapshot.startedMs, choices: [], questionID: nil,
                    approval: nil, outcome: snapshot.state.rawValue,
                    sentence: finished?.payload["sentence"]?.string ?? RunCardFacts.stepLine(snapshot)))
            }
        }
        return rows
    }

    /// An approval event's card (`docs/runs-protocol.md` §4.6 `approval`).
    static func approval(_ payload: [String: RunPayloadValue], id: String, task: String) -> ApprovalRequest {
        let risk = Risk(rawValue: payload["risk"]?.string ?? "") ?? .high
        let title = payload["title"]?.string ?? ""
        let detail = payload["detail"]?.string ?? ""
        let expires = payload["expires_at_ms"]?.number
        return ApprovalRequest(
            id: id, risk: risk, tool: payload["tool"]?.string ?? "", icon: risk == .high ? "fp" : (risk == .medium ? "alert" : "shield"),
            title: title, sentence: title, verbatim: detail, target: "", whatHappens: detail,
            undo: .cantUndo("The run's receipt says what can be undone."), permission: "", why: "", askedBy: task,
            deadline: expires.map { Date(timeIntervalSince1970: $0 / 1_000) }, offersAlways: false,
            requiresOwnerAuth: payload["requires_owner_auth"]?.bool ?? (risk == .high))
    }
}
