//
//  WorkspaceBoardView.swift
//  AIAgentUI
//
//  Session 4 (Canvas pick A). The workspace's Run board: Queued · Working · Needs You · Done.
//  Columns come from `BoardIndex` (it changes only when a run changes column); each card
//  observes only its own run. Done keeps every finished run (owner decision).
//

import SwiftUI

struct WorkspaceBoardView: View {
    let index: BoardIndex
    let store: RunStore
    let workspaceID: String
    let navigation: WorkspaceNavigation
    let onStop: (RunID) -> Void

    @Namespace private var cards

    var body: some View {
        let columns = index.columns(for: workspaceID)
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            ForEach(BoardColumn.allCases, id: \.self) { column in
                BoardColumnView(column: column, ids: columns[column] ?? [], store: store, workspaceID: workspaceID,
                               navigation: navigation, namespace: cards, onStop: onStop)
            }
        }
        .padding(Theme.Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Run Board")
    }
}

private struct BoardColumnView: View {
    let column: BoardColumn
    let ids: [RunID]
    let store: RunStore
    let workspaceID: String
    let navigation: WorkspaceNavigation
    let namespace: Namespace.ID
    let onStop: (RunID) -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(column.title.uppercased())
                    .font(Theme.Fonts.capsLabel)
                    .tracking(Theme.Fonts.capsTracking)
                    .foregroundStyle(Theme.fg2)
                Text(verbatim: "\(ids.count)")
                    .font(Theme.Fonts.capsLabel)
                    .foregroundStyle(Theme.fg3)
                    .monospacedDigit()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 7)
            .accessibilityElement(children: .combine)
            if staticRendering {
                VStack(spacing: 6) { cards }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) { cards }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 8)
                }
                .scrollIndicators(.automatic)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.group))
        .animation(WorkspaceMotion.layout(reduceMotion: reduceMotion), value: ids)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(column.title), \(ids.count)"))
    }

    @ViewBuilder private var cards: some View {
        ForEach(Array(ids.enumerated()), id: \.element) { offset, id in
            if let entry = store.entry(id) {
                AgentRunCard(
                    entry: entry,
                    number: navigation.numbering.number(for: id),
                    isTarget: navigation.steering.target?.id == id,
                    isSelected: navigation.selectedRunID == id,
                    onSelect: { select(entry) },
                    onSteer: { select(entry) },
                    onStop: { onStop(id) })
                .matchedGeometryEffect(id: id, in: namespace)
                .transition(WorkspaceMotion.insert(index: offset, reduceMotion: reduceMotion))
            }
        }
    }

    private func select(_ entry: RunEntry) {
        navigation.selectRun(entry.id, workspaceID: workspaceID, info: RunPresentation.targetInfo(entry.snapshot))
    }
}
