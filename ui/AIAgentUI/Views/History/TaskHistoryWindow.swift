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
    var store: TaskHistoryStore? = nil
    @ViewBuilder let detail: () -> Detail

    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            HStack(spacing: 0) {
                TaskHistorySidebar(items: items, selectedID: selectedID, clock: clock,
                                   query: $query, select: actions.selectHistoryItem, store: store)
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
            if let store {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Icon(.refresh, size: 14)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh task history (⌘R)")
                .accessibilityLabel("Refresh task history")
            }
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
    var store: TaskHistoryStore? = nil
    @State private var outcome: TaskOutcome?
    @FocusState private var searchFocused: Bool
    @Environment(\.receiptRendersStatically) private var renderStatically

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Button { searchFocused = true } label: {
                    Icon(.search, size: 13).foregroundStyle(Theme.fg2)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .help("Search loaded tasks (⌘F)")
                .accessibilityLabel("Focus task search")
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
                        .focused($searchFocused)
                        .accessibilityLabel("Search loaded tasks")
                    if !query.isEmpty {
                        Button {
                            query = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear task search")
                    }
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFillSmall))
            .padding(EdgeInsets(top: 12, leading: 12, bottom: 6, trailing: 12))

            if store != nil, !items.isEmpty || outcome != nil {
                Picker("Outcome", selection: $outcome) {
                    Text("All Outcomes").tag(nil as TaskOutcome?)
                    ForEach(TaskOutcome.allCases, id: \.self) { choice in
                        Text(ReceiptOutcomeStyle(outcome: choice).label).tag(Optional(choice))
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }

            ReceiptScroll {
                let matches = TaskHistoryGrouping.filter(items, query: query).filter { outcome == nil || outcome == $0.outcome }
                let groups = TaskHistoryGrouping.groups(matches, clock: clock)
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty, store == nil {
                        sidebarNote("Finished tasks show up here.")
                    } else if !items.isEmpty, groups.isEmpty {
                        sidebarNote("No matches in loaded tasks.")
                        Button("Clear Filters") {
                            query = ""
                            outcome = nil
                            searchFocused = true
                        }
                        .controlSize(.small)
                        .padding(.horizontal, 8)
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
            if let store {
                TaskHistoryPaging(store: store, hasVisibleReceipt: selectedID != nil)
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

private struct TaskHistoryPaging: View {
    @ObservedObject var store: TaskHistoryStore
    let hasVisibleReceipt: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !store.items.isEmpty || hasVisibleReceipt {
                switch store.state {
                case .failed(let message):
                    Text(message)
                    Button("Retry History") { Task { await store.refresh() } }
                case .unavailable:
                    Text("Task history is unavailable on this connection.")
                    Button("Check Again") { Task { await store.refresh() } }
                case .loading:
                    ProgressView("Refreshing task history…")
                case .loaded:
                    if store.storage == .damaged {
                        Text("Some receipts couldn’t be read.")
                    } else if store.storage == .unavailable {
                        Text("Saved receipts are unavailable.")
                    }
                }
            }
            if store.pageFailed { Text("Couldn’t load older tasks.") }
            if store.nextBeforeMs != nil, store.state == .loaded {
                Button(store.loadingMore ? "Loading…" : store.pageFailed ? "Retry Older Tasks" : "Load Older Tasks") {
                    Task { await store.loadMore() }
                }
                .disabled(store.loadingMore)
            }
        }
        .controlSize(.small)
        .font(.caption)
        .foregroundStyle(Theme.fg2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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
        .help("\(item.title) — \(meta)")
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
    @ObservedObject var center: ReceiptCenter

    var body: some View {
        let receipt = store.selectedReceipt.map { center.receipt(id: $0.id) ?? $0 }
        let actions = actions(for: receipt)
        TaskHistoryWindow(items: receipt.map { TaskHistoryItem.listing(store.items, including: $0) } ?? store.items,
                          selectedID: receipt?.id, clock: .live, actions: actions, store: store) {
            if let receipt {
                ReceiptView(receipt: receipt, placement: .window, journal: center.journal,
                            actions: actions, includesHistory: false, state: store.presentationState)
                    .id(store.presentationID)
            } else if !store.items.isEmpty {
                TaskHistorySelectPrompt()
            } else {
                switch store.state {
                case .loading:
                    ProgressView("Loading task history…")
                case .failed(let message):
                    VStack(spacing: 8) {
                        Text(message)
                        Button("Try Again") { Task { await store.refresh() } }
                    }
                case .unavailable:
                    VStack(spacing: 8) {
                        Text("Task history is unavailable on this connection.").foregroundStyle(Theme.fg2)
                        Button("Check Again") { Task { await store.refresh() } }
                    }
                case .loaded:
                    if store.nextBeforeMs != nil {
                        Text("Load older tasks to see more receipts.").foregroundStyle(Theme.fg2)
                    } else if store.storage == .ok {
                        TaskHistoryEmptyState()
                    } else {
                        VStack(spacing: 8) {
                            Text(store.storage == .damaged ? "Saved receipts couldn’t be read." : "Saved receipts are unavailable.")
                            Button("Try Again") { Task { await store.refresh() } }
                        }
                    }
                }
            }
        }
        .onReceive(center.historyUpdates) { store.recordReceipt($0) }
        .alert("Couldn’t open this receipt", isPresented: Binding(
            get: { store.failedOpen != nil }, set: { if !$0 { store.failedOpen = nil } }
        ), presenting: store.failedOpen) { request in
            Button("Try Again") { Task { await center.openReceipt(taskID: request.taskID, state: request.state) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The receipt may have expired or the agent may be disconnected.")
        }
    }

    private func actions(for receipt: TaskReceipt?) -> ReceiptActions {
        var actions = receipt.map { center.actions(for: $0, placement: .window) } ?? ReceiptActions()
        actions.selectHistoryItem = { id in Task { await center.openReceipt(taskID: id) } }
        return actions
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
