//
//  WorkspaceChatsSection.swift
//  AIAgentUI
//
//  Session 6 · Several chats at once: the sidebar lists the current workspace's runs (its
//  chats), live first, each with its own live dot, so switching between parallel chats is one
//  click. Ids come from the board index (republished only when a run changes column); each
//  row observes only its own run entry. A click opens the run's board and inspector.
//

import SwiftUI

struct WorkspaceChatsSection: View {
    let workspaceID: String
    let index: BoardIndex
    let store: RunStore
    let selectedRunID: RunID?
    var onOpen: (RunID) -> Void

    static let limit = 8

    /// Needs-you first, then working, queued, then the newest finished ones.
    static func ids(_ columns: [BoardColumn: [RunID]], limit: Int = limit) -> [RunID] {
        let live = (columns[.needsYou] ?? []) + (columns[.working] ?? []) + (columns[.queued] ?? [])
        return Array((live + (columns[.done] ?? []).reversed()).prefix(limit))
    }

    var body: some View {
        let ids = Self.ids(index.columns(for: workspaceID))
        if !ids.isEmpty {
            Section {
                ForEach(ids, id: \.self) { id in
                    if let entry = store.entry(id) {
                        WorkspaceChatRow(entry: entry, selected: id == selectedRunID, onOpen: onOpen)
                    }
                }
            } header: {
                Text("Chats")
            }
        }
    }
}

struct WorkspaceChatRow: View {
    let entry: RunEntry
    let selected: Bool
    var onOpen: (RunID) -> Void

    var body: some View {
        let snapshot = entry.snapshot
        let title = ApprovalDisplayText.visible(snapshot.spec.task)
        Button { onOpen(entry.id) } label: {
            HStack(spacing: 8) {
                LiveDot(color: RunStateStyle.color(snapshot.state), live: snapshot.state == .working, size: 7)
                Text(verbatim: title)
                    .font(selected ? Theme.Fonts.rowTitle : Theme.Fonts.secondaryBody)
                    .foregroundStyle(selected ? Theme.fg1 : Theme.fg2)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if snapshot.state == .needsYou {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Theme.warning)
                        .imageScale(.small)
                }
            }
            .padding(.leading, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(Text(verbatim: "\(title), \(RunCardFacts.stateTitle(snapshot.state))"))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
