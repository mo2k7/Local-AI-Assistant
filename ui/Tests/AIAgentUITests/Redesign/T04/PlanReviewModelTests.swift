import Foundation
import Testing
@testable import AIAgentApp

// T04: Approve / Cancel answer the existing T0 card once, through its own model (C18).

@MainActor
@Suite("Plan review model (T04)")
struct PlanReviewModelTests {
    private let ops = PlanReviewFixtures.schoolPlan().ops
    private let mediumOps = PlanReviewFixtures.schoolPlan(includeTrash: false).ops

    private func model(_ ops: [PlanReviewOp]) -> PlanReviewModel {
        let proposal = PlanReviewParser.proposal(
            from: PlanReviewFixtures.proposalToolCall(ops), planID: PlanReviewFixtures.planID)!
        return PlanReviewModel(proposal: proposal, fileInspector: PlanReviewFixtureInspector(),
                               home: PlanReviewFixtures.home, now: { PlanReviewFixtures.now })
    }

    private func attach(_ model: PlanReviewModel, _ ops: [PlanReviewOp], auth: Bool? = true)
        -> (PlanReviewFixtureResponder, PlanReviewFixtureAuthenticator) {
        let responder = PlanReviewFixtureResponder()
        let authenticator = PlanReviewFixtureAuthenticator(result: auth)
        let attached = model.attachApplyCard(toolCall: PlanReviewFixtures.applyCardToolCall(ops),
                                             responder: responder, authenticator: authenticator)
        #expect(attached)
        return (responder, authenticator)
    }

    // MARK: No card yet

    @Test func approveIsOffUntilTheAgentAsks() {
        let model = model(ops)
        #expect(!model.canApprove)
        #expect(model.banner == .waitingForAgent)
        #expect(model.approveHelp == PlanReviewCopy.approveWaitingHelp)
        model.approve()
        #expect(model.sheet == nil)
        #expect(model.applyCard == nil)
    }

    @Test func cancelWithoutACardOnlyCloses() {
        let model = model(ops)
        var closed = 0
        model.onClose = { closed += 1 }
        model.cancel()
        #expect(closed == 1)
    }

    @Test func notAnApplyCardIsRefused() {
        let model = model(ops)
        let shellCard = ToolCall(name: "shell", arguments: [
            "approval_id": "approval-x", "title": "Run a command", "detail": "ls",
        ], status: .pending)
        #expect(!model.attachApplyCard(toolCall: shellCard, responder: PlanReviewFixtureResponder(),
                                       authenticator: PlanReviewFixtureAuthenticator(result: true)))
        #expect(model.applyCard == nil)
        #expect(!model.canApprove)
    }

    // MARK: Approve

    @Test func approveHighRiskAsksForTouchIDThenAllowsOnceExactlyOnce() async {
        let model = model(ops)
        let (responder, authenticator) = attach(model, ops)
        #expect(model.isHighRisk)
        #expect(model.approveNeedsOwnerAuth)
        #expect(model.banner == nil)
        #expect(model.source == .applyCard)
        #expect(model.canApprove)
        model.approve()
        model.approve()
        await model.applyCard?.settled()
        #expect(authenticator.prompts == 1)
        #expect(responder.calls == [.init(approvalId: PlanReviewFixtures.approvalID, decision: "once",
                                          ownerAuthenticated: true)])
        #expect(model.sheet == .applying)
        #expect(!model.canApprove)
    }

    @Test func approveMediumRiskSkipsTouchID() async {
        let model = model(mediumOps)
        let (responder, authenticator) = attach(model, mediumOps)
        #expect(!model.isHighRisk)
        #expect(!model.approveNeedsOwnerAuth)
        model.approve()
        await model.applyCard?.settled()
        #expect(authenticator.prompts == 0)
        #expect(responder.calls == [.init(approvalId: PlanReviewFixtures.approvalID, decision: "once",
                                          ownerAuthenticated: false)])
    }

    @Test func failedTouchIDDenies() async {
        let model = model(ops)
        let (responder, _) = attach(model, ops, auth: false)
        model.approve()
        await model.applyCard?.settled()
        #expect(responder.calls.map(\.decision) == ["deny"])
        #expect(responder.calls.first?.ownerAuthenticated == false)
        #expect(model.sheet == .declined)
    }

    @Test func touchIDSheetCancelReturnsWithoutAnswering() async {
        let model = model(ops)
        let (responder, authenticator) = attach(model, ops, auth: nil)
        model.approve()
        #expect(model.sheet == .auth)
        model.cancelOwnerAuth()
        #expect(model.sheet == nil)
        #expect(authenticator.cancels >= 1)
        #expect(responder.calls.isEmpty)
        #expect(model.canApprove)
    }

    // MARK: Cancel

    @Test func cancelDeniesThePendingCardOnce() async {
        let model = model(ops)
        let (responder, _) = attach(model, ops)
        var closed = 0
        model.onClose = { closed += 1 }
        model.cancel()
        model.cancel()
        await model.applyCard?.settled()
        #expect(responder.calls == [.init(approvalId: PlanReviewFixtures.approvalID, decision: "deny",
                                          ownerAuthenticated: false)])
        #expect(model.sheet == .declined)
        #expect(closed == 1)   // the second Cancel (card answered) just closes
        model.reopen()
        #expect(model.sheet == nil)
        #expect(!model.canApprove)   // the card is answered; nothing can re-approve it here
    }

    @Test func cancelWhileTouchIDIsUpDenies() async {
        let model = model(ops)
        let (responder, _) = attach(model, ops, auth: nil)
        model.approve()
        model.cancel()
        await model.applyCard?.settled()
        #expect(responder.calls.map(\.decision) == ["deny"])
    }

    // MARK: Shared card model

    @Test func aSharedCardAnsweredInTheChatClosesApproveHere() async {
        let model = model(ops)
        let responder = PlanReviewFixtureResponder()
        let request = ApprovalCardModel.Request(toolCall: PlanReviewFixtures.applyCardToolCall(ops))!
        let card = ApprovalCardModel(request: request, authenticator: PlanReviewFixtureAuthenticator(result: true),
                                     responder: responder)
        model.attachApplyCard(card)
        #expect(model.applyCard === card)
        card.choose(.deny)   // the chat card's own button
        await card.settled()
        #expect(model.sheet == .declined)
        #expect(!model.canApprove)
        model.approve()
        #expect(responder.calls.count == 1)
    }

    @Test func hostTimeoutReadsAsCancelled() {
        let model = model(ops)
        _ = attach(model, ops)
        model.applyCard?.hostResolved(.timedOut)
        #expect(model.sheet == .declined)
        #expect(!model.canApprove)
    }

    // MARK: What is shown is what is approved

    @Test func aDifferentCardIsShownAsIsWithABanner() {
        let model = model(ops)
        _ = attach(model, Array(ops.dropLast(3)))
        #expect(model.banner == .cardDiffers)
        #expect(model.plan.count == 45)
        #expect(model.approveLabel == "Approve 45 Changes")
        #expect(model.canApprove)
    }

    @Test func anUnreadableCardCannotBeApprovedHere() {
        let model = model(ops)
        let card = ToolCall(name: "files", arguments: [
            "approval_id": "approval-1", "title": "Apply file changes", "detail": "something else",
            "risk": "high", "offers_always": false, "requires_owner_auth": false,
        ], status: .pending)
        #expect(model.attachApplyCard(toolCall: card, responder: PlanReviewFixtureResponder(),
                                      authenticator: PlanReviewFixtureAuthenticator(result: true)))
        #expect(model.banner == .cardUnreadable)
        #expect(!model.canApprove)
        #expect(model.plan.count == 48)   // the proposal stays on screen
    }

    @Test func dismissedBannerStaysDismissedUntilItChanges() {
        let model = model(ops)
        model.dismissBanner()
        #expect(model.banner == nil)
        _ = attach(model, Array(ops.dropLast()))
        #expect(model.banner == .cardDiffers)
    }

    // MARK: Apply result

    @Test func applyResultIsReadFromTheApplyCall() async {
        let model = model(ops)
        _ = attach(model, ops)
        model.applyFinished(PlanReviewFixtures.applyToolCall(applied: 48))
        #expect(model.outcome == nil)       // ignored: not allowed yet
        model.approve()
        await model.applyCard?.settled()
        var other = PlanReviewFixtures.applyToolCall(applied: 1)
        other = ToolCall(name: other.name, arguments: ["action": "apply", "plan_id": "plan-ffffffffffff"],
                         status: .success, result: other.result)
        model.applyFinished(other)
        #expect(model.outcome == nil)       // another plan
        model.applyFinished(PlanReviewFixtures.applyToolCall(applied: 47, failed: 1))
        #expect(model.outcome?.kind == .applied(counts: .init(applied: 47, failed: 1, skipped: 0)))
        #expect(model.currentStep == 5)
    }

    @Test func failedApplyShowsTheBackendError() async {
        let model = model(ops)
        _ = attach(model, ops)
        model.approve()
        await model.applyCard?.settled()
        model.applyFinished(PlanReviewFixtures.failedApplyToolCall())
        guard case .finished(let outcome)? = model.sheet, case .failed(let message) = outcome.kind else {
            Issue.record("expected a failed result")
            return
        }
        #expect(message.contains("Files changed after proposal"))
    }

    // MARK: Risk, labels, list

    @Test func riskIsLabelPlusText() {
        let high = model(ops)
        #expect(high.riskLabel == "High risk")
        #expect(high.riskText.hasPrefix("Includes 6 items to Trash, so approving needs Touch ID."))
        #expect(high.riskText.hasSuffix("Everything else stays inside ~/Documents/School."))
        let medium = model(mediumOps)
        #expect(medium.riskLabel == "Medium risk")
        #expect(medium.riskText == "Moves, renames and copies inside ~/Documents/School. Nothing is deleted.")
        #expect(!medium.riskText.contains("undone"))
    }

    @Test func labelsAndSummary() async {
        let model = model(ops)
        #expect(model.approveLabel == "Approve 48 Changes")
        #expect(model.selectionSummary == "48 of 48 selected")
        await model.loadDiskInfo().value
        #expect(model.selectionSummary.hasPrefix("48 of 48 selected · "))
        #expect(model.existingFolders?.contains(PlanReviewFixtures.school) == true)
    }

    @Test func filtersQueryAndFolder() {
        let model = model(ops)
        #expect(model.chips == [.all, .move, .rename, .copy, .trash])
        model.filter = .trash
        #expect(model.visibleChanges.count == 6)
        model.filter = .all
        model.query = "recording"
        #expect(model.visibleChanges.count == 2)
        model.query = ""
        let phys = model.plan.groups.first { $0.label.hasPrefix("PHYS") }!
        model.selectedGroup = phys.id
        #expect(model.visibleChanges.count == phys.count)
        #expect(model.visibleChanges.allSatisfy { $0.groupKey == phys.id })
    }

    @Test func arrowsWrap() {
        let model = model(ops)
        let ids = model.visibleChanges.map(\.id)
        model.select(ids[0])
        model.moveSelection(by: -1)
        #expect(model.selection == ids.last)
        model.moveSelection(by: 1)
        #expect(model.selection == ids.first)
    }

    @Test func steps() async {
        let model = model(ops)
        #expect(model.currentStep == 3)
        _ = attach(model, ops)
        model.approve()
        #expect(model.currentStep == 4)
    }
}
