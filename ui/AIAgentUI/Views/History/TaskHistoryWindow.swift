//
//  TaskHistoryWindow.swift
//  AIAgentUI
//
//  T10 · The receipt window (Receipt.anatomy.md `isWin`): a 52 pt title bar, the Task
//  History sidebar (250 pt) and the detail column. `ReceiptView(placement: .window)` puts
//  a receipt in the detail; `LiveTaskHistoryView` is the production window: the backend's
//  tasks (`task.list`, BACKEND.md R5), or the honest empty state when it has none to list.
//

import SwiftUI

struct TaskHistoryWindow<Detail: View>: View {
    static var sidebarWidth: CGFloat { 250 }

    let items: [TaskHistoryItem]
    let selectedID: UUID?
    let clock: ReceiptClock
    let actions: ReceiptActions
    /// Draws stand-in window controls (Previews and renders only; a real window has its own).
    var drawsWindowControls = false
    @ViewBuilder let detail: () -> Detail

    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            HStack(spacing: 0) {
                TaskHistorySidebar(items: items, selectedID: selectedID, clock: clock,
                                   query: $query, select: actions.selectHistoryItem)
                    .frame(width: Self.sidebarWidth)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Theme.glassStroke).frame(width: Theme.Size.hairline)
                    }
                detail()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    private var titleBar: some View {
        HStack(spacing: 14) {
            windowControls
            Text("Task History")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.fg1)
                .padding(.leading, 8)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let select = actions.selectWindowTab {
                SegmentedPill(selection: Binding(get: { ReceiptWindowTab.receipt },
                                                 set: { if $0 != .receipt { select($0) } }),
                              segments: ReceiptWindowTab.allCases.map { .init($0, title: $0.title) })
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Theme.Size.windowTitleBar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
        }
    }

    /// The space the system's close / minimise / zoom buttons sit in (3 × 12 pt, gap 8).
    @ViewBuilder private var windowControls: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(drawsWindowControls ? controlColor(index) : Theme.clear)
                    .frame(width: 12, height: 12)
            }
        }
        .accessibilityHidden(true)
    }

    private func controlColor(_ index: Int) -> Color {
        [Theme.danger, Theme.warning, Theme.success][index]
    }
}

// MARK: - Sidebar

struct TaskHistorySidebar: View {
    let items: [TaskHistoryItem]
    let selectedID: UUID?
    let clock: ReceiptClock
    @Binding var query: String
    var select: (@MainActor (UUID) -> Void)?
    @Environment(\.receiptRendersStatically) private var renderStatically

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Icon(.search, size: 13)
                    .foregroundStyle(Theme.fg2)
                if renderStatically {
                    Text("Search Tasks")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.fg3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("Search Tasks", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.fg1)
                        .disabled(items.isEmpty)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFillSmall))
            .padding(EdgeInsets(top: 12, leading: 12, bottom: 6, trailing: 12))

            ReceiptScroll {
                let groups = TaskHistoryGrouping.groups(TaskHistoryGrouping.filter(items, query: query), clock: clock)
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        sidebarNote("Finished tasks show up here.")
                    } else if groups.isEmpty {
                        sidebarNote("No matching tasks.")
                    }
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.fg2)
                                .padding(EdgeInsets(top: 8, leading: 8, bottom: 6, trailing: 8))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { item in
                                TaskHistoryRow(item: item,
                                               meta: TaskHistoryGrouping.meta(item, group: group.title, clock: clock),
                                               isSelected: item.id == selectedID) {
                                    select?(item.id)
                                }
                            }
                        }
                    }
                }
                .padding(EdgeInsets(top: 4, leading: 8, bottom: 12, trailing: 8))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func sidebarNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.fg2)
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 0, trailing: 8))
    }
}

struct TaskHistoryRow: View {
    let item: TaskHistoryItem
    let meta: String
    let isSelected: Bool
    let action: @MainActor () -> Void

    var body: some View {
        let style = ReceiptOutcomeStyle(outcome: item.outcome)
        Button(action: action) {
            HStack(spacing: 9) {
                Icon(style.icon, size: 14)
                    .foregroundStyle(style.tone)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(1)
                    Text(meta)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(EdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Theme.hoverBackground : Theme.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(style.label), \(meta)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Production window

/// The Task History window without a receipt open: its rows, or the honest empty state.
struct TaskHistoryView: View {
    var items: [TaskHistoryItem] = []
    var clock: ReceiptClock = .live
    var actions = ReceiptActions()
    var drawsWindowControls = false

    var body: some View {
        TaskHistoryWindow(items: items, selectedID: nil, clock: clock, actions: actions,
                          drawsWindowControls: drawsWindowControls) {
            if items.isEmpty { TaskHistoryEmptyState() } else { TaskHistorySelectPrompt() }
        }
    }
}

/// The production window: the backend's tasks (`task.list`); picking one opens its receipt.
struct LiveTaskHistoryView: View {
    @ObservedObject var store: TaskHistoryStore
    var actions: ReceiptActions

    var body: some View {
        TaskHistoryView(items: store.items, actions: actions)
            .task { await store.refresh() }
    }
}

struct TaskHistorySelectPrompt: View {
    static let text = "Select a task to see its receipt."

    var body: some View {
        Text(Self.text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Theme.fg2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TaskHistoryEmptyState: View {
    static let title = "No Receipts Yet"
    static let message = "When a task finishes, its receipt shows up here: what changed, the commands that ran and the approvals you gave."

    var body: some View {
        VStack(spacing: 8) {
            Icon(.receipt, size: 20)
                .foregroundStyle(Theme.fg3)
            Text(Self.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.fg1)
            Text(Self.message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.fg2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
