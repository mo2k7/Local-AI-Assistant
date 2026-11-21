//
//  ReceiptView.swift
//  AIAgentUI
//
//  T10 · Task receipt 1b "One sentence, details in tabs" (Receipt.dc.html variant "b").
//  One view, three places:
//    .timelineEnd   the card at the end of the panel's timeline, with Show Details
//    .notification  the in-app notification card (hides after 8 s when all OK)
//    .window        its own window, with the Task History sidebar (250 pt)
//
//  The sentence is `TaskReceipt.sentence`, built by `ReceiptBuilder` from journal counts
//  (never model text). Undo goes through `Journal` → `UndoBackend` only (CONFLICTS C9).
//  Every other action is a closure in `ReceiptActions` that T13 wires.
//

import SwiftUI

struct ReceiptView: View {
    let receipt: TaskReceipt
    let placement: ReceiptPlacement
    let actions: ReceiptActions
    let includesHistory: Bool
    let history: [TaskHistoryItem]
    @State private var model: ReceiptModel

    /// - Parameters:
    ///   - journal: the app's journal read model (live: `UnavailableUndoBackend`).
    ///   - history: Task History rows for the `.window` placement. The receipt itself is
    ///     always listed, including when the next history page is still loading.
    ///   The "Undone 10:51" time is the receipt's own `undoneAt` (BACKEND.md R5).
    init(receipt: TaskReceipt,
         placement: ReceiptPlacement,
         journal: Journal,
         actions: ReceiptActions = ReceiptActions(),
         capabilities: ReceiptCapabilities = .live,
         clock: ReceiptClock = .live,
         includesHistory: Bool = true,
         history: [TaskHistoryItem] = [],
         state: ReceiptViewState = ReceiptViewState()) {
        self.receipt = receipt
        self.placement = placement
        self.actions = actions
        self.history = history
        self.includesHistory = includesHistory
        let model = ReceiptModel(receipt: receipt, journal: journal, capabilities: capabilities,
                                 clock: clock)
        state.apply(to: model)
        _model = State(initialValue: model)
    }

    var body: some View {
        content
            .task(id: receipt.id) {
                model.onReceiptChanged = actions.undoCompleted
                await model.refreshEligibility()
            }
            .onChange(of: receipt) { _, newer in
                model.replace(newer)
                Task { await model.refreshEligibility() }
            }
    }

    @ViewBuilder private var content: some View {
        switch placement {
        case .timelineEnd:
            ReceiptPanelCard(model: model, actions: actions)
        case .notification:
            ReceiptNotificationCard(model: model, actions: actions)
        case .window where !includesHistory:
            ReceiptWindowDetail(model: model, actions: actions)
        case .window:
            TaskHistoryWindow(items: TaskHistoryItem.listing(history, including: model.receipt),
                              selectedID: model.receipt.id,
                              clock: model.clock,
                              actions: actions) {
                ReceiptWindowDetail(model: model, actions: actions)
            }
        }
    }
}

/// Where a receipt opens: which tab, details shown or not, the Undo All confirm.
struct ReceiptViewState: Hashable, Sendable {
    var tab: ReceiptSection = .changes
    var showsDetails = false
    var confirmingUndoAll = false
    var expandedGroups: Set<String> = []

    @MainActor
    func apply(to model: ReceiptModel) {
        model.tab = tab
        model.showsDetails = showsDetails
        model.isConfirmingUndoAll = confirmingUndoAll
        model.expandedGroups = expandedGroups
    }
}

// MARK: - End of timeline

/// The receipt card at the end of the panel's timeline.
struct ReceiptPanelCard: View {
    @Bindable var model: ReceiptModel
    let actions: ReceiptActions
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ReceiptBand(model: model, metrics: .card, openWindow: actions.openWindow)
            VStack(alignment: .leading, spacing: 12) {
                ReceiptSentence(model: model, size: ReceiptMetrics.card.sentenceSize)
                ForEach(model.problems) { ReceiptProblemRow(problem: $0) }
                Button {
                    withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
                        model.showsDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Icon(model.showsDetails ? .chevD : .chevR, size: 12, weight: .semibold)
                        Text(model.showsDetails ? "Hide Details" : "Show Details")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.showsDetails ? .isSelected : [])
                if model.showsDetails {
                    ReceiptDetailsBody(model: model, actions: actions)
                        .transition(.riseIn())
                }
                ReceiptActionBar(model: model, actions: actions)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.cardBackground))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Receipt: \(model.receipt.title), \(model.style.label)")
    }
}

/// Tabs and their content (Receipt.anatomy.md `isB` block).
struct ReceiptDetailsBody: View {
    @Bindable var model: ReceiptModel
    let actions: ReceiptActions

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ReceiptTabs(model: model)
            ReceiptTabContent(model: model, actions: actions)
        }
    }
}

// MARK: - Window detail

/// The receipt column of the window: band, sentence, problems, tabs, and the action bar.
/// The prototype's bar is `position: sticky; bottom: 0` inside the column (anatomy:711,
/// logic `act`): when the content is short it follows the content; when the content is
/// taller than the window it stays pinned to the bottom while the column scrolls. Its
/// background spans the content width only (inside the 28 pt column padding).
struct ReceiptWindowDetail: View {
    @Bindable var model: ReceiptModel
    let actions: ReceiptActions

    var body: some View {
        ViewThatFits(in: .vertical) {
            // Short content: the bar follows it; the space left over sits below.
            VStack(spacing: 0) {
                column
                bar
                Spacer(minLength: 0)
            }
            // Taller than the window: the column scrolls, the bar stays at the bottom.
            VStack(spacing: 0) {
                ReceiptScroll { column }
                bar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReceiptBand(model: model, metrics: .window)
            VStack(alignment: .leading, spacing: 12) {
                ReceiptSentence(model: model, size: ReceiptMetrics.window.sentenceSize)
                ForEach(model.problems) { ReceiptProblemRow(problem: $0) }
                ReceiptDetailsBody(model: model, actions: actions)
            }
            .padding(.top, 16)
        }
        .padding(EdgeInsets(top: 22, leading: 28, bottom: 12, trailing: 28))
    }

    /// `padding: 12px 0 16px; margin: 4px 0 0; background: var(--panel-bg); blur(20px)`.
    private var bar: some View {
        ReceiptActionBar(model: model, actions: actions)
            .padding(.bottom, 16)
            .background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(Theme.panelBackground)
                }
            }
            .padding(.top, 4)
            .padding(.horizontal, 28)
    }
}
