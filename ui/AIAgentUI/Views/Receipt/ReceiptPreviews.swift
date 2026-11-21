//
//  ReceiptPreviews.swift
//  AIAgentUI
//
//  T10 · Previews for every prototype state of the receipt (Receipt.dc.html variant b):
//  5 outcomes × 3 places, in light, dark and Reduce Motion, plus the open tabs, the Undo
//  All confirm and the production Task History empty state. DEBUG only; fixture data
//  (`RedesignFixtures`, `InMemoryUndoBackend`) never reaches a production path.
//

#if DEBUG
import SwiftUI

/// Builds a receipt on the fixture clock with an in-memory undo backend, so Undo works.
@MainActor
enum ReceiptPreviewFactory {
    static func journal() -> Journal {
        Journal(undoBackend: InMemoryUndoBackend())
    }

    static func shareMessage(_ kind: ReceiptShareKind, _ text: ReceiptExportText) -> String? {
        switch kind {
        case .exportMarkdown: return "Saved “\(text.suggestedName).md” to ~/Documents."
        case .exportPDF: return "Saved “\(text.suggestedName).pdf” to ~/Documents."
        case .share: return "Opened the macOS share sheet."
        case .copySummary: return nil
        }
    }

    static func actions(openWindow: Bool = true) -> ReceiptActions {
        var actions = ReceiptActions()
        actions.wayForward = { (_: ReceiptWayForward) -> Bool in true }
        actions.openInTerminal = { _ in }
        actions.openCreated = { (_: CreatedItem) in }
        actions.shareExport = { (kind: ReceiptShareKind, text: ReceiptExportText) async -> String? in
            shareMessage(kind, text)
        }
        if openWindow { actions.openWindow = {} }
        actions.dismiss = {}
        actions.selectHistoryItem = { (_: UUID) in }
        actions.selectWindowTab = { (_: ReceiptWindowTab) in }
        return actions
    }

    static func model(_ outcome: TaskOutcome, state: ReceiptViewState = ReceiptViewState()) -> ReceiptModel {
        let model = ReceiptModel(receipt: RedesignFixtures.tidyDownloadsReceipt(outcome),
                                 journal: journal(),
                                 capabilities: .preview,
                                 clock: .fixture)
        state.apply(to: model)
        return model
    }

    static func view(_ outcome: TaskOutcome, _ placement: ReceiptPlacement,
                     state: ReceiptViewState = ReceiptViewState()) -> ReceiptView {
        ReceiptView(receipt: RedesignFixtures.tidyDownloadsReceipt(outcome),
                    placement: placement,
                    journal: journal(),
                    actions: actions(),
                    capabilities: .preview,
                    clock: .fixture,
                    history: RedesignFixtures.taskHistory,
                    state: state)
    }
}

/// The prototype stage for each place: the card inside a 400 pt panel column, the
/// notification top-right, the window at 1060 × 680.
struct ReceiptPreviewStage<Content: View>: View {
    let placement: ReceiptPlacement
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            switch placement {
            case .timelineEnd:
                content()
                    .padding(12)
                    .frame(width: 400, height: 660, alignment: .top)
                .glassShell(radius: Theme.Radius.panel)
            case .notification:
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(24)
                    .frame(width: 520, height: 420)
            case .window:
                content()
                    .frame(width: 1060, height: 680)
                    .glassShell(radius: Theme.Radius.window)
            }
        }
        .padding(20)
        .redesignPreviewCanvas()
    }
}

private struct ReceiptPreview: View {
    let outcome: TaskOutcome
    let placement: ReceiptPlacement
    var state = ReceiptViewState()

    var body: some View {
        ReceiptPreviewStage(placement: placement) {
            ReceiptPreviewFactory.view(outcome, placement, state: state)
        }
    }
}

private let detailsOpen = ReceiptViewState(showsDetails: true)

// MARK: End of timeline (panel)

#Preview("Panel · Succeeded · Light") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd).preferredColorScheme(.light) }
#Preview("Panel · Succeeded · Dark") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd).preferredColorScheme(.dark) }
#Preview("Panel · Succeeded · Reduce Motion") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd).forceReducedMotion() }
#Preview("Panel · Partly Succeeded · Light") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd).preferredColorScheme(.light) }
#Preview("Panel · Partly Succeeded · Dark") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd).preferredColorScheme(.dark) }
#Preview("Panel · Partly Succeeded · Reduce Motion") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd).forceReducedMotion() }
#Preview("Panel · Failed · Light") { ReceiptPreview(outcome: .failed, placement: .timelineEnd).preferredColorScheme(.light) }
#Preview("Panel · Failed · Dark") { ReceiptPreview(outcome: .failed, placement: .timelineEnd).preferredColorScheme(.dark) }
#Preview("Panel · Failed · Reduce Motion") { ReceiptPreview(outcome: .failed, placement: .timelineEnd).forceReducedMotion() }
#Preview("Panel · Stopped by You · Light") { ReceiptPreview(outcome: .stoppedByYou, placement: .timelineEnd).preferredColorScheme(.light) }
#Preview("Panel · Stopped by You · Dark") { ReceiptPreview(outcome: .stoppedByYou, placement: .timelineEnd).preferredColorScheme(.dark) }
#Preview("Panel · Stopped by You · Reduce Motion") { ReceiptPreview(outcome: .stoppedByYou, placement: .timelineEnd).forceReducedMotion() }
#Preview("Panel · Undone · Light") { ReceiptPreview(outcome: .undone, placement: .timelineEnd).preferredColorScheme(.light) }
#Preview("Panel · Undone · Dark") { ReceiptPreview(outcome: .undone, placement: .timelineEnd).preferredColorScheme(.dark) }
#Preview("Panel · Undone · Reduce Motion") { ReceiptPreview(outcome: .undone, placement: .timelineEnd).forceReducedMotion() }

// MARK: Panel with details (each tab)

#Preview("Panel · Details · Changes · Light") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd, state: detailsOpen).preferredColorScheme(.light) }
#Preview("Panel · Details · Changes · Dark") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd, state: detailsOpen).preferredColorScheme(.dark) }
#Preview("Panel · Details · Changes · Reduce Motion") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd, state: detailsOpen).forceReducedMotion() }
#Preview("Panel · Details · Commands") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd, state: ReceiptViewState(tab: .commands, showsDetails: true)) }
#Preview("Panel · Details · Approvals") { ReceiptPreview(outcome: .partlySucceeded, placement: .timelineEnd, state: ReceiptViewState(tab: .approvals, showsDetails: true)) }
#Preview("Panel · Details · Created") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd, state: ReceiptViewState(tab: .created, showsDetails: true)) }
#Preview("Panel · Details · Usage") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd, state: ReceiptViewState(tab: .usage, showsDetails: true)) }
#Preview("Panel · Undo All confirm · Light") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd, state: ReceiptViewState(confirmingUndoAll: true)).preferredColorScheme(.light) }
#Preview("Panel · Undo All confirm · Dark") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd, state: ReceiptViewState(confirmingUndoAll: true)).preferredColorScheme(.dark) }
#Preview("Panel · Undo All confirm · Reduce Motion") { ReceiptPreview(outcome: .succeeded, placement: .timelineEnd, state: ReceiptViewState(confirmingUndoAll: true)).forceReducedMotion() }

// MARK: Notification

#Preview("Notification · Succeeded · Light") { ReceiptPreview(outcome: .succeeded, placement: .notification).preferredColorScheme(.light) }
#Preview("Notification · Succeeded · Dark") { ReceiptPreview(outcome: .succeeded, placement: .notification).preferredColorScheme(.dark) }
#Preview("Notification · Succeeded · Reduce Motion") { ReceiptPreview(outcome: .succeeded, placement: .notification).forceReducedMotion() }
#Preview("Notification · Partly Succeeded · Light") { ReceiptPreview(outcome: .partlySucceeded, placement: .notification).preferredColorScheme(.light) }
#Preview("Notification · Partly Succeeded · Dark") { ReceiptPreview(outcome: .partlySucceeded, placement: .notification).preferredColorScheme(.dark) }
#Preview("Notification · Partly Succeeded · Reduce Motion") { ReceiptPreview(outcome: .partlySucceeded, placement: .notification).forceReducedMotion() }
#Preview("Notification · Failed · Light") { ReceiptPreview(outcome: .failed, placement: .notification).preferredColorScheme(.light) }
#Preview("Notification · Failed · Dark") { ReceiptPreview(outcome: .failed, placement: .notification).preferredColorScheme(.dark) }
#Preview("Notification · Failed · Reduce Motion") { ReceiptPreview(outcome: .failed, placement: .notification).forceReducedMotion() }
#Preview("Notification · Stopped by You · Light") { ReceiptPreview(outcome: .stoppedByYou, placement: .notification).preferredColorScheme(.light) }
#Preview("Notification · Stopped by You · Dark") { ReceiptPreview(outcome: .stoppedByYou, placement: .notification).preferredColorScheme(.dark) }
#Preview("Notification · Stopped by You · Reduce Motion") { ReceiptPreview(outcome: .stoppedByYou, placement: .notification).forceReducedMotion() }
#Preview("Notification · Undone · Light") { ReceiptPreview(outcome: .undone, placement: .notification).preferredColorScheme(.light) }
#Preview("Notification · Undone · Dark") { ReceiptPreview(outcome: .undone, placement: .notification).preferredColorScheme(.dark) }
#Preview("Notification · Undone · Reduce Motion") { ReceiptPreview(outcome: .undone, placement: .notification).forceReducedMotion() }

// MARK: Window and Task History

#Preview("Window · Succeeded · Light") { ReceiptPreview(outcome: .succeeded, placement: .window).preferredColorScheme(.light) }
#Preview("Window · Succeeded · Dark") { ReceiptPreview(outcome: .succeeded, placement: .window).preferredColorScheme(.dark) }
#Preview("Window · Succeeded · Reduce Motion") { ReceiptPreview(outcome: .succeeded, placement: .window).forceReducedMotion() }
#Preview("Window · Partly Succeeded · Light") { ReceiptPreview(outcome: .partlySucceeded, placement: .window).preferredColorScheme(.light) }
#Preview("Window · Partly Succeeded · Dark") { ReceiptPreview(outcome: .partlySucceeded, placement: .window).preferredColorScheme(.dark) }
#Preview("Window · Partly Succeeded · Reduce Motion") { ReceiptPreview(outcome: .partlySucceeded, placement: .window).forceReducedMotion() }
#Preview("Window · Failed · Light") { ReceiptPreview(outcome: .failed, placement: .window).preferredColorScheme(.light) }
#Preview("Window · Failed · Dark") { ReceiptPreview(outcome: .failed, placement: .window).preferredColorScheme(.dark) }
#Preview("Window · Failed · Reduce Motion") { ReceiptPreview(outcome: .failed, placement: .window).forceReducedMotion() }
#Preview("Window · Stopped by You · Light") { ReceiptPreview(outcome: .stoppedByYou, placement: .window).preferredColorScheme(.light) }
#Preview("Window · Stopped by You · Dark") { ReceiptPreview(outcome: .stoppedByYou, placement: .window).preferredColorScheme(.dark) }
#Preview("Window · Stopped by You · Reduce Motion") { ReceiptPreview(outcome: .stoppedByYou, placement: .window).forceReducedMotion() }
#Preview("Window · Undone · Light") { ReceiptPreview(outcome: .undone, placement: .window).preferredColorScheme(.light) }
#Preview("Window · Undone · Dark") { ReceiptPreview(outcome: .undone, placement: .window).preferredColorScheme(.dark) }
#Preview("Window · Undone · Reduce Motion") { ReceiptPreview(outcome: .undone, placement: .window).forceReducedMotion() }

private struct TaskHistoryEmptyPreview: View {
    var body: some View {
        TaskHistoryView(drawsWindowControls: true)
            .frame(width: 1060, height: 680)
            .glassShell(radius: Theme.Radius.window)
            .padding(20)
            .redesignPreviewCanvas()
    }
}

#Preview("Task History · Empty (production) · Light") { TaskHistoryEmptyPreview().preferredColorScheme(.light) }
#Preview("Task History · Empty (production) · Dark") { TaskHistoryEmptyPreview().preferredColorScheme(.dark) }
#Preview("Task History · Empty (production) · Reduce Motion") { TaskHistoryEmptyPreview().forceReducedMotion() }
#endif
