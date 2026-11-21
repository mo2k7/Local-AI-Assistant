import Foundation
import Testing
@testable import AIAgentApp

/// Each receipt surface turns on only with its backend feature (backend-plan 03 §10.7); an
/// older or disconnected backend keeps today's honest states.
@MainActor
@Suite(.serialized) struct TaskFeatureGatingTests {
    private func with(receipt: Bool, list: Bool, _ body: () throws -> Void) rethrows {
        let (oldReceipt, oldList) = (ReceiptFeatures.taskReceipt, ReceiptFeatures.taskList)
        ReceiptFeatures.taskReceipt = { receipt }
        ReceiptFeatures.taskList = { list }
        defer { ReceiptFeatures.taskReceipt = oldReceipt; ReceiptFeatures.taskList = oldList }
        try body()
    }

    @Test func withoutTaskReceiptNothingClaimsAReceipt() {
        with(receipt: false, list: false) {
            #expect(!OnboardingCapabilities.live.receipts)  // the "stop any time" row stays
            let outcome = PlanReviewApplyOutcome(kind: .applied(counts: nil), elapsed: nil, requestID: "request-0")
            #expect(PlanReviewSheetOverlay.receiptTask(outcome, isFinished: { _ in true }) == nil)
        }
    }

    @Test func withTaskReceiptTheRowsTurnOnOnlyForAFinishedTask() {
        with(receipt: true, list: true) {
            #expect(OnboardingCapabilities.live.receipts)
            let id = UUID()
            let outcome = PlanReviewApplyOutcome(kind: .applied(counts: nil), elapsed: nil, requestID: "apply")
            let other = UUID()
            var byRequest = ["other": other]
            #expect(PlanReviewSheetOverlay.receiptTask(outcome, isFinished: { _ in true },
                                                       taskForRequest: { byRequest[$0] }) == nil)
            byRequest["apply"] = id  // the start event arrived after the apply call returned
            #expect(PlanReviewSheetOverlay.receiptTask(outcome, isFinished: { $0 == other },
                                                       taskForRequest: { byRequest[$0] }) == nil)
            #expect(PlanReviewSheetOverlay.receiptTask(outcome, isFinished: { $0 == id },
                                                       taskForRequest: { byRequest[$0] }) == id)
            let unknown = PlanReviewApplyOutcome(kind: .applied(counts: nil), elapsed: nil)
            #expect(PlanReviewSheetOverlay.receiptTask(unknown, isFinished: { _ in true }) == nil)  // no task id
        }
    }

    @Test func undoAllNeedsAFinishedReceiptAndAChange() {
        let id = UUID()
        #expect(PlanReviewSheetOverlay.undoTask(receiptTask: nil, appliedCount: 2, supportsUndo: true) == nil)
        #expect(PlanReviewSheetOverlay.undoTask(receiptTask: id, appliedCount: 2, supportsUndo: false) == nil)
        #expect(PlanReviewSheetOverlay.undoTask(receiptTask: id, appliedCount: 0, supportsUndo: true) == nil)
        #expect(PlanReviewSheetOverlay.undoTask(receiptTask: id, appliedCount: 2, supportsUndo: true) == id)
        // Legacy apply replies may omit counts. The receipt still checks each operation.
        #expect(PlanReviewSheetOverlay.undoTask(receiptTask: id, appliedCount: nil, supportsUndo: true) == id)
    }

    @Test func openingTheUndoConfirmationIsScopedToOneReceiptPresentation() {
        let navigation = AppNavigation()
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        var ids: [UUID?] = []
        var confirms: [Bool] = []
        navigation.openReceiptWindowHandler = { receipt, state in
            ids.append(receipt?.id)
            confirms.append(state.confirmingUndoAll)
        }

        navigation.openReceiptWindow(receipt, state: .init(confirmingUndoAll: true))
        navigation.openReceiptWindow(receipt)
        navigation.openReceiptWindow(nil, state: .init(confirmingUndoAll: true))
        #expect(ids == [receipt.id, receipt.id, nil])
        #expect(confirms == [true, false, false])
    }

    @Test func theAppWiresTheFeaturesFromTheBackend() throws {
        let source = try IntegrationSource.read("State/AppState.swift")
        #expect(source.contains(#"ReceiptFeatures.taskReceipt = { [weak self] in self?.supportsBackendFeature("task.receipt") ?? false }"#))
        #expect(source.contains(#"ReceiptFeatures.taskList = { [weak self] in self?.supportsBackendFeature("task.list") ?? false }"#))
        #expect(source.contains("if TaskEventRouter.shared.route(event) { return }"))
    }
}
