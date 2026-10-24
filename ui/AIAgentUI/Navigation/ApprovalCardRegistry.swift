//
//  ApprovalCardRegistry.swift
//  AIAgentUI
//
//  Redesign T13 (integration). One `ApprovalCardModel` per `approval_id`, shared by every
//  surface that shows the same backend approval: the timeline card in the panel, the
//  full window's timeline and Terminal tabs, and the plan review window (T04). Whoever
//  answers first answers for all of them, through the same model, so the owner's answer
//  reaches `tool.confirm` exactly once (C18 one decision path).
//
//  It also decides which card binds Esc = Deny (C19): only the newest pending approval.
//  A card for an older approval that is still on screen passes `escapeTriggersDeny: false`.
//
//  Nothing here decides an approval. The registry never sends, never times out (C3) and
//  never touches owner auth: `ApprovalCardModel` keeps every one of those rules.
//

import Foundation

@MainActor
final class ApprovalCardRegistry {
    static let shared = ApprovalCardRegistry()

    /// How many approvals' models are kept after they leave the screen (answered cards stay
    /// readable in the plan window and the closed one-line result).
    static let capacity = 32

    private var models: [String: ApprovalCardModel] = [:]
    /// Approval ids, oldest first.
    private var order: [String] = []
    /// Visible hosts per model; the prompt in flight is dropped only when the last one goes.
    private var presence: [ObjectIdentifier: Int] = [:]
    private let makeAuthenticator: @MainActor () -> ApprovalOwnerAuthenticating

    init(makeAuthenticator: @escaping @MainActor () -> ApprovalOwnerAuthenticating = { ApprovalOwnerAuthenticators.live() }) {
        self.makeAuthenticator = makeAuthenticator
    }

    // MARK: Models

    /// The one model for `request.approvalId`; built on first use with `responder`.
    func model(for request: ApprovalCardModel.Request, responder: ApprovalResponding) -> ApprovalCardModel {
        if let existing = models[request.approvalId] { return existing }
        let model = ApprovalCardModel(request: request, authenticator: makeAuthenticator(), responder: responder)
        models[request.approvalId] = model
        order.append(request.approvalId)
        prune()
        return model
    }

    /// The model already shown for `approvalID`, if any.
    func existingModel(for approvalID: String) -> ApprovalCardModel? {
        models[approvalID]
    }

    /// The host reports how an approval ended (`RunEvent.approvalResolved`). A card the owner
    /// already answered ignores it (`ApprovalCardModel.hostResolved`).
    func hostResolved(_ approvalID: String, _ decision: ApprovalDecision) {
        guard let model = models[approvalID] else { return }
        // The owner's own answer is reported as soon as `tool.confirm` went out; the card is
        // then still finishing its send and records the answer itself.
        if model.phase == .sending, decision != .timedOut { return }
        model.hostResolved(decision)
    }

    // MARK: Esc (C19)

    /// The approval whose card binds Esc: the newest one still waiting for the owner.
    var activeApprovalID: String? {
        order.last { id in
            guard let model = models[id] else { return false }
            switch model.phase {
            case .awaitingDecision, .authenticating, .sending: return true
            case .answered, .resolvedByHost: return false
            }
        }
    }

    /// True only for the active card. Every other card on screen passes
    /// `escapeTriggersDeny: false`, so one Esc never denies two approvals.
    func escapeTriggersDeny(for approvalID: String) -> Bool {
        activeApprovalID == approvalID
    }

    // MARK: Presence

    /// A host started showing `model`.
    func hostAppeared(_ model: ApprovalCardModel) {
        presence[ObjectIdentifier(model), default: 0] += 1
    }

    /// A host stopped showing `model`. True when no other host shows it, so the caller
    /// drops a Touch ID prompt in flight (`cardClosed`); while another surface still shows
    /// the card its prompt stays up.
    @discardableResult
    func hostDisappeared(_ model: ApprovalCardModel) -> Bool {
        let key = ObjectIdentifier(model)
        let remaining = max(0, (presence[key] ?? 0) - 1)
        presence[key] = remaining == 0 ? nil : remaining
        return remaining == 0
    }

    // MARK: Private

    private func prune() {
        while order.count > Self.capacity {
            let id = order.removeFirst()
            if let model = models.removeValue(forKey: id) {
                presence[ObjectIdentifier(model)] = nil
            }
        }
    }
}

/// Answers through `base` (the app's `IPCClient`, `tool.confirm`) and, once the answer was
/// sent, reports it (T01 Q1: the host sends nothing when a card is answered). A failed send
/// reports nothing. Never reports `.timedOut`: only the host may.
@MainActor
final class ReportingApprovalResponder: ApprovalResponding {
    private let base: any ApprovalResponding
    private let report: @MainActor (String, ApprovalDecision) -> Void

    init(base: any ApprovalResponding, report: @escaping @MainActor (String, ApprovalDecision) -> Void) {
        self.base = base
        self.report = report
    }

    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        try await base.confirmApproval(approvalId: approvalId, decision: decision, ownerAuthenticated: ownerAuthenticated)
        report(approvalId, Self.decision(forWire: decision))
    }

    /// `tool.confirm`'s `decision` → the answer. Anything unknown is a denial.
    nonisolated static func decision(forWire wire: String) -> ApprovalDecision {
        switch wire {
        case "once": return .allowOnce
        case "always": return .alwaysAllow
        default: return .deny
        }
    }
}
