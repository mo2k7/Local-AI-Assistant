import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// Visual self-check (AGENT-BRIEF): renders the main states to PNG with `ImageRenderer`.
/// Writes only when `T10_RENDER_DIR` is set, e.g.
/// `T10_RENDER_DIR=$PWD/handoff/diff/10 swift test --package-path ui --filter T10Render`.
@Suite("T10Render")
@MainActor
struct ReceiptRenderTests {
    private func write<V: View>(_ view: V, _ name: String, scheme: ColorScheme = .light) throws {
        guard let dir = ProcessInfo.processInfo.environment["T10_RENDER_DIR"] else { return }
        let renderer = ImageRenderer(content: view
            .environment(\.colorScheme, scheme)
            .environment(\.receiptRendersStatically, true))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("app-\(name).png"))
    }

    private func model(_ outcome: TaskOutcome, _ state: ReceiptViewState = ReceiptViewState()) async -> ReceiptModel {
        let m = ReceiptPreviewFactory.model(outcome, state: state)
        await m.refreshEligibility()
        return m
    }

    private func panel(_ m: ReceiptModel) -> some View {
        ReceiptPreviewStage(placement: .timelineEnd) {
            ReceiptPanelCard(model: m, actions: ReceiptPreviewFactory.actions())
        }
    }

    @Test func renderStates() async throws {
        guard ProcessInfo.processInfo.environment["T10_RENDER_DIR"] != nil else { return }
        for outcome in TaskOutcome.allCases {
            try write(panel(await model(outcome)), "panel-\(outcome.rawValue)")
            let card = await model(outcome)
            try write(ReceiptPreviewStage(placement: .notification) {
                ReceiptNotificationCard(model: card, actions: ReceiptPreviewFactory.actions())
            }, "notification-\(outcome.rawValue)")
        }
        try write(panel(await model(.succeeded)), "panel-succeeded-dark", scheme: .dark)
        try write(panel(await model(.partlySucceeded, ReceiptViewState(showsDetails: true))), "panel-details-changes")
        try write(panel(await model(.partlySucceeded, ReceiptViewState(tab: .commands, showsDetails: true))), "panel-details-commands")
        try write(panel(await model(.partlySucceeded, ReceiptViewState(tab: .approvals, showsDetails: true))), "panel-details-approvals")
        try write(panel(await model(.succeeded, ReceiptViewState(tab: .created, showsDetails: true))), "panel-details-created")
        try write(panel(await model(.succeeded, ReceiptViewState(tab: .usage, showsDetails: true))), "panel-details-usage")
        try write(panel(await model(.succeeded, ReceiptViewState(confirmingUndoAll: true))), "panel-undo-confirm")

        // Live backend: rows read "Can't undo" with the reason.
        let live = ReceiptModel(receipt: RedesignFixtures.tidyDownloadsReceipt(.succeeded),
                                journal: Journal(undoBackend: UnavailableUndoBackend()),
                                capabilities: .live, clock: .fixture)
        live.showsDetails = true
        await live.refreshEligibility()
        try write(panel(live), "panel-live-cant-undo")

        for (outcome, scheme) in [(TaskOutcome.partlySucceeded, ColorScheme.light), (.undone, .light), (.failed, .dark)] {
            let m = await model(outcome)
            let window = ReceiptPreviewStage(placement: .window) {
                TaskHistoryWindow(items: TaskHistoryItem.listing(RedesignFixtures.taskHistory, including: m.receipt),
                                  selectedID: m.receipt.id, clock: .fixture,
                                  actions: ReceiptPreviewFactory.actions(), drawsWindowControls: true) {
                    ReceiptWindowDetail(model: m, actions: ReceiptPreviewFactory.actions())
                }
            }
            try write(window, "window-\(outcome.rawValue)\(scheme == .dark ? "-dark" : "")", scheme: scheme)
        }
        try write(TaskHistoryView(clock: .fixture, drawsWindowControls: true)
            .frame(width: 1060, height: 680)
            .glassShell(radius: Theme.Radius.window)
            .padding(20)
            .redesignPreviewCanvas(), "window-empty-production")
    }
}
