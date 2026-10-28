//
//  InboxListModel.swift
//  AIAgentUI
//
//  Session 4 (Inbox pick A: list + detail). One list of everything that needs the owner
//  across all agents: questions, approvals and finished results. Session 2 owns `inbox.*`
//  and its own Swift types; an adapter turns those into these rows.
//

import Foundation
import Observation

enum InboxRowKind: String, CaseIterable, Sendable {
    case question, approval, result

    var groupTitle: String {
        switch self {
        case .question: return "Questions"
        case .approval: return "Approvals"
        case .result: return "Results"
        }
    }
}

struct InboxRow: Identifiable, Equatable, Sendable {
    let id: String
    let kind: InboxRowKind
    let runID: String?
    let workspaceID: String
    let title: String
    /// The run's task, shown under the title.
    let from: String
    let createdMs: Int
    /// A question's answers, each its own equal button.
    let choices: [String]
    let questionID: String?
    /// An approval-port card (answered on the card, owner auth as the chat does).
    var approvalCard: ApprovalCardModel.Request?
    /// A legacy confirm note (plain Allow / Deny only for `request_permission`).
    var approvalNote: RunApprovalNote?
    /// A result's outcome: done | failed | stopped | partial.
    let outcome: String?
    /// The journal-built receipt sentence (never model-written).
    let sentence: String?
    /// The run works in the background (Session 2): its results wait here.
    var background = false
    /// The row comes from Session 2's `inbox.list`: answered, dismissed and run again with `inbox.act`.
    var inboxBacked = false
    /// Why a result failed or stopped, and why it wasn't retried.
    var error: String? = nil
    /// Session 2: Resume works (the same run goes on with its history).
    var resumable = false
    /// Session 2: "Resumed after the agent restarted." or why it didn't resume on its own.
    var note: String? = nil
}

struct InboxGroup: Identifiable, Equatable, Sendable {
    let kind: InboxRowKind
    let rows: [InboxRow]
    var id: InboxRowKind { kind }
}

@MainActor
protocol InboxRowSource: AnyObject {
    var rows: [InboxRow] { get }
}

@MainActor
@Observable
final class InboxListModel {
    private(set) var groups: [InboxGroup] = []
    var selectedID: String?

    var selected: InboxRow? {
        guard let selectedID else { return nil }
        return allRows.first { $0.id == selectedID }
    }

    /// Questions and approvals wait on the owner; results don't badge.
    var badgeCount: Int {
        groups.filter { $0.kind != .result }.reduce(0) { $0 + $1.rows.count }
    }

    private var allRows: [InboxRow] { groups.flatMap(\.rows) }
    /// Rows the owner dismissed, by id and when they appeared: a run that finishes again
    /// (resumed, rewound) brings a new result.
    @ObservationIgnored private var dismissed: Set<String> = []

    func update(_ rows: [InboxRow]) {
        let rows = rows.filter { !dismissed.contains(Self.dismissKey($0)) }
        groups = InboxRowKind.allCases.compactMap { kind in
            let inGroup = rows.filter { $0.kind == kind }.sorted { ($0.createdMs, $0.id) > ($1.createdMs, $1.id) }
            return inGroup.isEmpty ? nil : InboxGroup(kind: kind, rows: inGroup)
        }
        if let selectedID, allRows.contains(where: { $0.id == selectedID }) { return }
        selectedID = allRows.first?.id
    }

    /// The owner dismissed `row`: it stays gone through later updates.
    func dismiss(_ row: InboxRow) {
        dismissed.insert(Self.dismissKey(row))
        resolved(row.id)
    }

    private static func dismissKey(_ row: InboxRow) -> String { "\(row.id)@\(row.createdMs)" }

    /// The owner answered or dismissed `id`: select the next row in its group, else the
    /// first row of the next group, so the owner can keep going without reaching for the list.
    func resolved(_ id: String) {
        let ordered = allRows
        guard let index = ordered.firstIndex(where: { $0.id == id }) else { return }
        let kind = ordered[index].kind
        let remaining = ordered.filter { $0.id != id }
        let next = remaining.dropFirst(index).first { $0.kind == kind }
            ?? remaining.prefix(index).last { $0.kind == kind }
            ?? remaining.first { $0.kind.rank > kind.rank }
            ?? remaining.first
        update(remaining)
        selectedID = next?.id
    }
}

private extension InboxRowKind {
    var rank: Int { InboxRowKind.allCases.firstIndex(of: self) ?? 0 }
}
