//
//  InboxFeed.swift
//  AIAgentUI
//
//  Session 4. The Inbox's rows once Session 2's `inbox.*` answers: its `inbox.list` is the
//  authority for every run (questions, approvals, results, including background runs and
//  results kept 30 days), answered with `inbox.act`. Rows the runs already show but the list
//  hasn't caught up with yet (a coalesced reload is 250 ms behind) fill the gap; results come
//  only from the list, so a dismissal holds. Without the engine the runs are the Inbox.
//  Row ids are the backend's own (`inbox-approval-…`, `inbox-question-…`, `inbox-result-…`),
//  so a row keeps its selection when it moves from one source to the other.
//

import Foundation

@MainActor
enum InboxFeed {
    static func approvalRowID(_ approvalID: String) -> String { "inbox-approval-\(approvalID)" }
    static func questionRowID(run: String, question: String?) -> String { "inbox-question-\(run)-\(question ?? "open")" }
    static func resultRowID(run: String) -> String { "inbox-result-\(run)" }

    static func rows(backend: [InboxItemWire]?, local: [InboxRow]) -> [InboxRow] {
        guard let backend else { return local }
        let mine = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows: [InboxRow] = backend.compactMap(row).map { row in
            // The run's own card carries its reasons and table; the list's is a summary.
            guard row.kind == .approval, let local = mine[row.id] else { return row }
            var merged = row
            merged.approvalCard = local.approvalCard ?? row.approvalCard
            merged.approvalNote = local.approvalNote ?? row.approvalNote
            return merged
        }
        let listed = Set(rows.map(\.id))
        rows += local.filter { $0.kind != .result && !listed.contains($0.id) }
        return rows
    }

    static func row(_ item: InboxItemWire) -> InboxRow? {
        switch item.kind {
        case "question":
            return InboxRow(id: item.id, kind: .question, runID: item.runID, workspaceID: item.workspaceID,
                            title: item.question?.text ?? item.title, from: item.title, createdMs: item.createdMs,
                            choices: item.question?.choices ?? [], questionID: item.question?.questionID,
                            approvalCard: nil, approvalNote: nil, outcome: nil, sentence: nil,
                            background: item.background, inboxBacked: true)
        case "approval":
            guard let approval = item.approval else { return nil }
            let card = InboxModel.approvalRequest(for: item)
            let note = card == nil
                ? RunApprovalNote(approvalID: approval.approvalID, tool: approval.tool, title: approval.title,
                                  detail: approval.detail, risk: approval.risk, requiresOwnerAuth: approval.requiresOwnerAuth)
                : nil
            return InboxRow(id: item.id, kind: .approval, runID: item.runID, workspaceID: item.workspaceID,
                            title: approval.title.isEmpty ? "Approval needed" : approval.title, from: item.title,
                            createdMs: item.createdMs, choices: [], questionID: nil, approvalCard: card, approvalNote: note,
                            outcome: nil, sentence: nil, background: item.background, inboxBacked: true)
        case "result":
            return InboxRow(id: item.id, kind: .result, runID: item.runID, workspaceID: item.workspaceID, title: item.title,
                            from: item.title, createdMs: item.createdMs, choices: [], questionID: nil, approvalCard: nil,
                            approvalNote: nil, outcome: item.result?.outcome, sentence: item.result?.sentence,
                            background: item.background, inboxBacked: true, error: item.result?.error,
                            resumable: item.result?.resumable ?? false, note: item.result?.note)
        default:
            return nil
        }
    }

    /// The Inbox never offers Always Allow (Session 2's decision): only this action, once.
    static func inboxCard(_ request: ApprovalCardModel.Request) -> ApprovalCardModel.Request {
        ApprovalCardModel.Request(approvalId: request.approvalId, title: request.title, detail: request.detail,
                                  reasons: request.reasons, risk: request.risk, offersAlways: false,
                                  requiresOwnerAuth: request.requiresOwnerAuth, presentation: request.presentation)
    }
}

/// Every approval card in the workspace window goes through the shared registry: one model
/// per `approval_id` across the Inbox, the run's inspector and the chat, so one countdown runs
/// and the owner's answer is sent once.
@MainActor
enum WorkspaceApprovalCards {
    static func model(for request: ApprovalCardModel.Request, responder: any ApprovalResponding,
                      registry: ApprovalCardRegistry = .shared) -> ApprovalCardModel {
        registry.model(for: request, responder: responder)
    }
}
