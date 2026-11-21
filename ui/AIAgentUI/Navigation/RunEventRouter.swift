//
//  RunEventRouter.swift
//  AIAgentUI
//
//  Redesign T13 (integration). Attaches T01's `RunEventStream` to `AppState` and hands each
//  run event to the surface that shows it:
//    - `approvalResolved` → the shared approval card model (`hostResolved`, T05 / T04);
//    - `planProposed`     → the plan review coordinator (the backend's plan id, T04);
//    - `finished`         → receipts (timeline slot + notification when the panel is hidden, T10).
//  Tool-call updates (`AppState.onToolCallObserved`) go to the plan review coordinator, which
//  attaches the `files apply` card and reports the apply result to the window.
//
//  Display wiring only: nothing here sends `tool.confirm`, a prompt or a file change.
//

import Foundation

@MainActor
final class RunEventRouter {
    static let shared = RunEventRouter()

    private let registry: ApprovalCardRegistry
    private let plans: PlanReviewCoordinator
    private let receipts: ReceiptCenter
    private var consumer: Task<Void, Never>?

    init(registry: ApprovalCardRegistry = .shared,
         plans: PlanReviewCoordinator = .shared,
         receipts: ReceiptCenter = .shared) {
        self.registry = registry
        self.plans = plans
        self.receipts = receipts
    }

    /// Gives `appState` a run event stream and starts reading it (idempotent).
    func attach(to appState: AppState) {
        guard appState.runEventStream == nil else { return }
        let stream = RunEventStream()
        appState.runEventStream = stream
        appState.onToolCallObserved = { [weak plans, weak appState] call in
            // The IPC client delivers and replays only the focused request's tool calls here.
            plans?.observe(call, requestID: appState?.currentPromptRequestID)
        }
        consumer = Task { @MainActor [weak self] in
            for await event in stream.events {
                self?.handle(event)
            }
        }
    }

    /// One run event → the surface that shows it. Internal for tests.
    func handle(_ event: RunEvent) {
        switch event {
        case .approvalAnswered:
            // The shared card model already records the owner's optimistic answer after
            // its RPC settles. It must not be relabelled as a host-confirmed resolution.
            break
        case .approvalResolved(let approvalID, let decision):
            registry.hostResolved(approvalID, decision)
        case .planProposed(let planID):
            plans.planProposed(planID)
        case .finished(let receipt):
            receipts.taskFinished(receipt)
        case .stepStarted, .stepUpdated, .toolOutput, .needsApproval, .needsAccess, .planReady,
             .computerUse, .error, .assistantText, .runCompleted:
            // The live log reads these from the existing state (T02 `TimelineRunRecorder`);
            // `runCompleted` has no receipt to show until BACKEND.md R5.
            break
        }
    }
}
