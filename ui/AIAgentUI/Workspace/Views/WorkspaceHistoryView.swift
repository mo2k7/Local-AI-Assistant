//
//  WorkspaceHistoryView.swift
//  AIAgentUI
//
//  Session 4. A workspace's finished runs, newest first; General also lists the chats from
//  before runs existed ("Earlier Chats"). Continue starts a run that carries that chat's
//  conversation (`RunSpec.continues_session`).
//

import SwiftUI

struct WorkspaceHistoryView: View {
    let workspaceID: String
    let index: BoardIndex
    let store: RunStore
    let legacySessions: [SessionListItem]
    let onOpenRun: (RunID) -> Void
    let onContinueSession: (String) -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        let finished = index.columns(for: workspaceID)[.done] ?? []
        let chats = workspaceID == Workspace.generalID ? legacySessions : []
        Group {
            if finished.isEmpty && chats.isEmpty {
                Text("Finished runs appear here.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if staticRendering {
                content(finished, chats)
            } else {
                ScrollView { content(finished, chats) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History")
    }

    private func content(_ finished: [RunID], _ chats: [SessionListItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            if !finished.isEmpty {
                section("Runs")
                ForEach(finished, id: \.self) { id in
                    if let entry = store.entry(id) { HistoryRunRow(entry: entry, onOpen: { onOpenRun(id) }) }
                }
            }
            if !chats.isEmpty {
                section("Earlier Chats")
                ForEach(chats.prefix(200)) { chat in
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(Theme.fg2)
                        Text(verbatim: ApprovalDisplayText.visible(chat.title))
                            .font(Theme.Fonts.rowTitle)
                            .foregroundStyle(Theme.fg1)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button { onContinueSession(chat.sessionId) } label: { Label("Continue", systemImage: "arrow.uturn.right") }
                            .buttonStyle(WorkspaceButtonStyle(fill: false))
                            .help("Start a run that picks up this conversation")
                    }
                    .padding(10)
                    .modifier(WorkspaceCardSurface())
                }
            }
        }
        .padding(Theme.Spacing.m)
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased())
            .font(Theme.Fonts.capsLabel)
            .tracking(Theme.Fonts.capsTracking)
            .foregroundStyle(Theme.fg3)
            .padding(.top, 8)
            .padding(.horizontal, 4)
    }
}

private struct HistoryRunRow: View {
    let entry: RunEntry
    let onOpen: () -> Void

    var body: some View {
        let snapshot = entry.snapshot
        let facts = RunCardFacts.make(snapshot, nowMs: snapshot.endedMs ?? snapshot.startedMs)
        HStack(spacing: 10) {
            LiveDot(color: RunStateStyle.color(snapshot.state))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: facts.title).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1).lineLimit(1)
                Text(verbatim: facts.stepLine).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: "\(facts.elapsed) · \(facts.cost)").font(Theme.Fonts.monoTimer).foregroundStyle(Theme.fg3)
            Button(action: onOpen) { Label("Open Run", systemImage: "arrow.right") }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
        }
        .padding(10)
        .modifier(WorkspaceCardSurface())
    }
}
