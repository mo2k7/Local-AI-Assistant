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
    var onResume: (RunID) -> Void = { _ in }

    @Namespace private var cards

    /// Wide enough for a whole Detailed card (labelled Steer and Stop; the meta figures wrap).
    /// Narrower windows scroll the board sideways instead of squeezing cards.
    static let minColumnWidth: CGFloat = 200

    var body: some View {
        let columns = index.columns(for: workspaceID)
        // Decided from the space the board really has (ideal sizes would measure every title
        // on one line): stretch when four columns fit, else scroll at the minimum width.
        GeometryReader { proxy in
            let needed = Self.minColumnWidth * 4 + Theme.Spacing.s * 3 + Theme.Spacing.m * 2
            if proxy.size.width >= needed {
                board(columns).frame(width: proxy.size.width, height: proxy.size.height)
            } else {
                ScrollView(.horizontal) {
                    board(columns).frame(width: needed, height: proxy.size.height)
                }
                .scrollIndicators(.visible)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Run Board")
    }

    private func board(_ columns: [BoardColumn: [RunID]]) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            ForEach(BoardColumn.allCases, id: \.self) { column in
                BoardColumnView(column: column, ids: columns[column] ?? [], store: store, workspaceID: workspaceID,
                               navigation: navigation, namespace: cards, onStop: onStop, onResume: onResume)
                    .frame(minWidth: Self.minColumnWidth)
            }
        }
        .padding(Theme.Spacing.m)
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
    let onResume: (RunID) -> Void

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
                    onStop: { onStop(id) },
                    onResume: { onResume(id) })
                .matchedGeometryEffect(id: id, in: namespace)
                .transition(WorkspaceMotion.insert(index: offset, reduceMotion: reduceMotion))
            }
        }
    }

    private func select(_ entry: RunEntry) {
        navigation.selectRun(entry.id, workspaceID: workspaceID, info: RunPresentation.targetInfo(entry.snapshot))
    }
}
