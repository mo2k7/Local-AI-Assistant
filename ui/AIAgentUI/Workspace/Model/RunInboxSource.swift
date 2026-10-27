//
//  RunInboxSource.swift
//  AIAgentUI
//
//  Session 4. The Inbox's rows from the runs the app already observes, until Session 2's
//  `inbox.*` (which adds background runs and routines) is on main: a Needs You run's open
//  question, each approval card a run is waiting on, and every ended run's result.
//  Approvals come from Session 1's store: approval-port cards answer on `ApprovalCardHost`
//  (owner auth), legacy confirm notes by `confirmRunApproval` (plain Allow / Deny only for
//  `request_permission`); a computer-use task answers on its own panel. Never `run.answer`.
//  Ids are the backend Inbox's own (`InboxFeed`); cards never offer Always Allow here.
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

            // Session 1's store keeps the run's cards and notes (resolved ones removed).
            let approvalTime = { (id: String) -> Int in
                events.last { $0.kind == .approval && $0.payload["approval_id"]?.string == id }?.atMs ?? snapshot.startedMs
            }
            for card in entry.approvalCards {
                rows.append(InboxRow(id: InboxFeed.approvalRowID(card.approvalId), kind: .approval, runID: snapshot.id,
                                     workspaceID: workspace, title: card.title, from: task,
                                     createdMs: approvalTime(card.approvalId), choices: [], questionID: nil,
                                     approvalCard: InboxFeed.inboxCard(card), approvalNote: nil, outcome: nil, sentence: nil))
            }
            for note in entry.openApprovals where !entry.approvalCards.contains(where: { $0.approvalId == note.approvalID }) {
                rows.append(InboxRow(id: InboxFeed.approvalRowID(note.approvalID), kind: .approval, runID: snapshot.id, workspaceID: workspace,
                                     title: note.title, from: task, createdMs: approvalTime(note.approvalID), choices: [],
                                     questionID: nil, approvalCard: nil, approvalNote: note, outcome: nil, sentence: nil))
            }

            if snapshot.state == .needsYou, entry.approvalCards.isEmpty, entry.openApprovals.isEmpty {
                // The run's own open question (Session 1 keeps it), else why it needs you.
                let question = entry.openQuestion
                let asked = events.last { $0.kind == .question && $0.payload["question_id"]?.string == question?.questionID }
                rows.append(InboxRow(
                    id: InboxFeed.questionRowID(run: snapshot.id, question: question?.questionID), kind: .question, runID: snapshot.id,
                    workspaceID: workspace, title: question?.text ?? RunCardFacts.stepLine(snapshot), from: task,
                    createdMs: asked?.atMs ?? snapshot.startedMs, choices: question?.choices ?? [],
                    questionID: question?.questionID, approvalCard: nil, approvalNote: nil, outcome: nil, sentence: nil))
            }

            if snapshot.state.isTerminal {
                let finished = events.last { $0.kind == .finished }
                rows.append(InboxRow(
                    id: InboxFeed.resultRowID(run: snapshot.id), kind: .result, runID: snapshot.id, workspaceID: workspace, title: task,
                    from: task, createdMs: snapshot.endedMs ?? snapshot.startedMs, choices: [], questionID: nil,
                    approvalCard: nil, approvalNote: nil, outcome: snapshot.state.rawValue,
                    sentence: finished?.payload["sentence"]?.string ?? RunCardFacts.stepLine(snapshot)))
            }
        }
        return rows
    }
}
