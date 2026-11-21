//
//  PlanReviewCoordinator.swift
//  AIAgentUI
//
//  Redesign T13 (integration) for T04's plan review window.
//
//  - "Review Plan" on a `files propose` step builds one `PlanReviewModel` per proposal and
//    asks the window controller to show it. Nothing opens on its own.
//  - The backend's plan id comes from `plan_ready` (`RunEvent.planProposed`); the proposal's
//    result text is cut at 1,200 characters, so long plans lose it there.
//  - One decision path (C18 / C27): the pending `files apply` card's model comes from
//    `ApprovalCardRegistry`, the same instance the chat card answers through.
//  - When `files apply` ends, `applyFinished` shows the result sheet. Host resolutions
//    (⌘⌥Esc, timeouts) reach the window through the shared card model.
//
//  This never answers a card, never sends a prompt and never applies anything.
//

import Foundation

@MainActor
final class PlanReviewCoordinator {
    static let shared = PlanReviewCoordinator()

    /// Plans with at least this many changes get "Review Plan" (`13-integration-qa.md`:
    /// "Plan (≥ N changes)"). N = 1: every proposed plan can be reviewed in the window.
    nonisolated static let minimumChanges = 1

    /// Shows the window for a model (`PlanReviewWindowController`). Set by `AppDelegate`.
    var present: (@MainActor (PlanReviewModel) -> Void)?
    /// Closes the window. Set by `AppDelegate`.
    var dismiss: (@MainActor () -> Void)?
    /// The card's answer path (`AppState.approvalResponder`, `tool.confirm`).
    var responder: @MainActor () -> ApprovalResponding = { AppState.shared.approvalResponder }
    /// The app's existing Stop for the running request; nil while nothing runs.
    var stop: (@MainActor () -> Void)? = {
        guard AppState.shared.status.isBusy else { return }
        Task { @MainActor in await AppState.shared.cancel() }
    }

    private let registry: ApprovalCardRegistry
    /// The backend's id for the newest plan (`plan_ready`), and the proposal it belongs to.
    private(set) var latestPlanID: String?
    private(set) var latestProposalCallID: UUID?
    /// The model on screen (or last shown), keyed by its proposal call id.
    private(set) var current: (callID: UUID, model: PlanReviewModel)?
    /// The newest pending `files apply` card, kept so a window opened later attaches it.
    private var pendingApplyCall: ToolCall?

    init(registry: ApprovalCardRegistry = .shared) {
        self.registry = registry
    }

    // MARK: Review Plan

    /// Whether `call` gets a "Review Plan" button: a finished `files propose` with enough ops.
    static func offersReview(_ call: ToolCall) -> Bool {
        guard PlanReviewParser.isPlanProposal(call),
              let proposal = PlanReviewParser.proposal(from: call) else { return false }
        return proposal.ops.count >= minimumChanges
    }

    /// Opens (or brings back) the window for a proposal. Returns false when the call
    /// can't be read as a plan.
    @discardableResult
    func reviewPlan(_ call: ToolCall, taskTitle: String? = nil) -> Bool {
        if let current, current.callID == call.id {
            present?(current.model)
            return true
        }
        // The id in the call's own result wins; `plan_ready`'s id names the newest proposal.
        let planID = call.result.flatMap(PlanReviewParser.planID(in:))
            ?? (call.id == latestProposalCallID ? latestPlanID : nil)
        guard let model = PlanReviewModel(proposalToolCall: call, planID: planID, taskTitle: taskTitle) else {
            return false
        }
        model.onClose = { [weak self] in self?.dismiss?() }
        model.onStop = stop
        current = (call.id, model)
        if let pending = pendingApplyCall { attachApplyCard(pending, to: model) }
        present?(model)
        return true
    }

    // MARK: Live updates

    /// `plan_ready` named the newest plan.
    func planProposed(_ planID: String) {
        latestPlanID = planID
    }

    /// Every tool-call update the host sends (`AppState.onToolCallObserved`).
    func observe(_ call: ToolCall, requestID: String? = nil) {
        if PlanReviewParser.isPlanProposal(call) {
            latestProposalCallID = call.id
        } else if PlanReviewParser.isFilesApplyCard(call) {
            pendingApplyCall = call
            if let model = current?.model { attachApplyCard(call, to: model) }
        } else if PlanReviewParser.isFilesApply(call), call.status.isComplete {
            pendingApplyCall = nil
            current?.model.applyFinished(call, requestID: requestID)
        }
    }

    private func attachApplyCard(_ call: ToolCall, to model: PlanReviewModel) {
        guard let request = ApprovalCardModel.Request(toolCall: call) else { return }
        model.attachApplyCard(registry.model(for: request, responder: responder()))
    }
}
