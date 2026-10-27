//
//  RunApprovalsSection.swift
//  AIAgentUI
//
//  Session 4. A run's pending approvals, answerable in its inspector (shared rule 3: a
//  pending card is never hidden). Same paths as the Inbox and the chat: approval-port cards
//  on ApprovalCardHost, `request_permission` notes with plain equal Deny / Allow, anything
//  else (a computer-use task) on its own panel.
//

import SwiftUI

struct RunApprovalsSection: View {
    enum Item: Identifiable {
        case card(ApprovalCardModel.Request)
        case note(RunApprovalNote)

        var id: String {
            switch self {
            case .card(let request): return request.approvalId
            case .note(let note): return note.approvalID
            }
        }

        var isCard: Bool { if case .card = self { return true } else { return false } }
    }

    /// The run's cards, then its notes that have no card.
    @MainActor
    static func items(_ entry: RunEntry) -> [Item] {
        entry.approvalCards.map(Item.card)
            + entry.openApprovals.filter { note in !entry.approvalCards.contains { $0.approvalId == note.approvalID } }
                .map(Item.note)
    }

    let entry: RunEntry
    let responder: (any ApprovalResponding)?
    let onConfirm: @MainActor (_ approvalID: String, _ approved: Bool) -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        let items = Self.items(entry)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    switch item {
                    case .card(let request):
                        if let responder, !staticRendering {
                            ApprovalCardHost(model: WorkspaceApprovalCards.model(for: request, responder: responder),
                                             style: .inline, escapeTriggersDeny: false)
                        } else {
                            WorkspaceChip("Approval waiting: \(request.title)", color: Theme.warning, symbol: "exclamationmark.triangle")
                        }
                    case .note(let note):
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: ApprovalDisplayText.visible(note.title)).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                            if !note.detail.isEmpty {
                                Text(verbatim: ApprovalDisplayText.visible(note.detail)).font(Theme.Fonts.mono)
                                    .foregroundStyle(Theme.fg2).lineLimit(4)
                            }
                            if note.boardCanAnswer {
                                HStack(spacing: 8) {
                                    Button("Deny") { onConfirm(note.approvalID, false) }
                                        .buttonStyle(WorkspaceButtonStyle(small: false))
                                    Button("Allow") { onConfirm(note.approvalID, true) }
                                        .buttonStyle(WorkspaceButtonStyle(small: false))
                                }
                            } else {
                                Text("Answer it on its approval card.").font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                            }
                        }
                        .padding(10)
                        .modifier(WorkspaceCardSurface())
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.top, Theme.Spacing.s)
        }
    }
}
