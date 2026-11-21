import Foundation
import Testing
@testable import AIAgentApp

/// T13: one model per approval, one Esc binding, host resolution and the reported answer.
@Suite("T13 · Approval wiring")
@MainActor
struct ApprovalWiringTests {

    // MARK: Shared model answers once

    @Test func everySurfaceGetsTheSameModelForAnApproval() {
        let registry = IntegrationFixtures.registry()
        let responder = RecordingResponder()
        let chat = registry.model(for: IntegrationFixtures.request("approval-1"), responder: responder)
        let window = registry.model(for: IntegrationFixtures.request("approval-1"), responder: RecordingResponder())
        #expect(chat === window)
        #expect(registry.existingModel(for: "approval-1") === chat)
        #expect(registry.model(for: IntegrationFixtures.request("approval-2"), responder: responder) !== chat)
    }

    @Test func theSharedModelAnswersOnceWhicheverSurfaceIsClicked() async {
        let registry = IntegrationFixtures.registry()
        let responder = RecordingResponder()
        let model = registry.model(for: IntegrationFixtures.request("approval-1"), responder: responder)
        // The plan window and the chat card both hold `model`; both press Allow Once.
        model.choose(.once)
        model.choose(.once)
        model.choose(.deny)
        await model.settled()
        #expect(responder.calls == [.init(approvalId: "approval-1", decision: "once", ownerAuthenticated: false)])
        #expect(model.phase == .answered(.once))
    }

    @Test func thePlanWindowAndTheChatCardShareTheApplyCardModel() async throws {
        let registry = IntegrationFixtures.registry()
        let responder = RecordingResponder()
        let coordinator = PlanReviewCoordinator(registry: registry)
        coordinator.responder = { responder }
        var presented: PlanReviewModel?
        coordinator.present = { presented = $0 }

        let ops = PlanReviewFixtures.schoolPlan(includeTrash: false).ops
        let proposal = PlanReviewFixtures.proposalToolCall(ops)
        coordinator.observe(proposal)
        coordinator.planProposed(PlanReviewFixtures.planID)
        #expect(PlanReviewCoordinator.offersReview(proposal))
        #expect(coordinator.reviewPlan(proposal, taskTitle: "Tidy School"))
        let window = try #require(presented)

        // The `files apply` card arrives: the window and the chat card get one model.
        let cardCall = PlanReviewFixtures.applyCardToolCall(ops)
        coordinator.observe(cardCall)
        let cardRequest = try #require(ApprovalCardModel.Request(toolCall: cardCall))
        let chatModel = registry.model(for: cardRequest, responder: responder)
        #expect(window.applyCard === chatModel)

        // Approve in the window, then the chat card's Allow: one tool.confirm.
        window.approve()
        chatModel.choose(.once)
        await chatModel.settled()
        #expect(responder.calls.count == 1)
        #expect(responder.calls.first?.approvalId == PlanReviewFixtures.approvalID)

        // The apply finishes: the window shows the result.
        coordinator.observe(PlanReviewFixtures.applyToolCall(applied: ops.count), requestID: "apply-request")
        #expect(window.outcome?.requestID == "apply-request")
    }

    @Test func hostResolutionReachesEverySurfaceThroughTheModel() {
        let registry = IntegrationFixtures.registry()
        let model = registry.model(for: IntegrationFixtures.request("approval-1"), responder: RecordingResponder())
        let router = RunEventRouter(registry: registry, plans: PlanReviewCoordinator(registry: registry),
                                    receipts: ReceiptCenter())
        router.handle(.approvalResolved("approval-1", .timedOut))
        #expect(model.phase == .resolvedByHost(.timedOut))
        // A resolution for an approval no surface shows changes nothing.
        router.handle(.approvalResolved("approval-unknown", .deny))
    }

    @Test func theOwnersOwnAnswerIsReportedOnlyAfterItWasSent() async throws {
        let base = RecordingResponder()
        var reported: [(String, ApprovalDecision)] = []
        let responder = ReportingApprovalResponder(base: base) { reported.append(($0, $1)) }
        try await responder.confirmApproval(approvalId: "approval-1", decision: "always", ownerAuthenticated: true)
        #expect(reported.count == 1)
        #expect(reported.first?.0 == "approval-1")
        #expect(reported.first?.1 == .alwaysAllow)

        base.failure = URLError(.notConnectedToInternet)
        await #expect(throws: URLError.self) {
            try await responder.confirmApproval(approvalId: "approval-2", decision: "once", ownerAuthenticated: false)
        }
        #expect(reported.count == 1)       // a failed send reports nothing
        // The UI never reports a timeout: only the host may.
        for wire in ["once", "always", "deny", "", "timedOut"] {
            #expect(ReportingApprovalResponder.decision(forWire: wire) != .timedOut)
        }
    }

    @Test func appStateAttachesTheRunEventStreamAndReportsAnswers() throws {
        let state = try IntegrationSource.read("State/AppState.swift")
        for ingest in ["self.runEventStream?.ingest(.status(status))",
                       "self.runEventStream?.ingest(.stream(delta: delta, done: isDone))",
                       "self?.runEventStream?.ingest(.toolCall(toolCall))",
                       "self?.runEventStream?.ingest(.result(content: content))",
                       "self?.runEventStream?.ingest(.failure(message: error))",
                       "self?.runEventStream?.approvalAnswered(id: approvalId, decision: decision)"] {
            #expect(state.contains(ingest), "\(ingest)")
        }
        // Capture the active row and report the event synchronously, before a
        // queued UI task can run after a different request has become active.
        let streamStart = try #require(state.range(of: "ipcClient.onStreamUpdate ="))
        let streamEnd = try #require(state.range(of: "ipcClient.onThoughtSummary ="))
        let streamCallback = String(state[streamStart.lowerBound..<streamEnd.lowerBound])
        let capture = try #require(streamCallback.range(of:
            "guard let self, let rowID = self.resolveStreamingRow()?.id else { return }"))
        let ingest = try #require(streamCallback.range(of:
            "self.runEventStream?.ingest(.stream(delta: delta, done: isDone))"))
        let queuedTask = try #require(streamCallback.range(of: "Task { @MainActor [weak self] in"))
        #expect(capture.lowerBound < ingest.lowerBound)
        #expect(ingest.lowerBound < queuedTask.lowerBound)
        // Nothing in the app reports a timeout as the owner's answer.
        for path in IntegrationSource.allSwiftFiles() {
            let text = try IntegrationSource.read(path)
            #expect(!text.contains("approvalAnswered(id: approvalId, decision: .timedOut)"), "\(path)")
        }
    }

    // MARK: One Esc binding (C19)

    @Test func onlyTheNewestPendingCardBindsEscape() async {
        let registry = IntegrationFixtures.registry()
        let responder = RecordingResponder()
        let ids = ["approval-a", "approval-b", "approval-c"]
        let models = ids.map { registry.model(for: IntegrationFixtures.request($0), responder: responder) }
        #expect(ids.filter { registry.escapeTriggersDeny(for: $0) } == ["approval-c"])

        // The active card is answered: the next newest still waiting takes Esc.
        models[2].choose(.deny)
        await models[2].settled()
        #expect(ids.filter { registry.escapeTriggersDeny(for: $0) } == ["approval-b"])

        // All answered: no card binds Esc.
        models[1].choose(.deny)
        models[0].choose(.deny)
        await models[1].settled()
        await models[0].settled()
        #expect(ids.filter { registry.escapeTriggersDeny(for: $0) }.isEmpty)
    }

    @Test func everyLiveCardHostTakesItsEscapeFromTheRegistry() throws {
        let timeline = try IntegrationSource.read("Views/Timeline/TimelineNodeViews.swift")
        #expect(timeline.contains("escapeTriggersDeny: registry.escapeTriggersDeny(for: request.approvalId)"))
        let terminal = try IntegrationSource.read("Views/Shell/TerminalCommandBlock.swift")
        #expect(terminal.contains("escapeTriggersDeny: ApprovalCardRegistry.shared.escapeTriggersDeny(for: approval.approvalId)"))
        // The host passes it to the card; the card's row is the only key binding.
        let host = try IntegrationSource.read("Views/Approval/ApprovalCardView.swift")
        #expect(host.contains("ApprovalCardView(model: model, style: style, escapeTriggersDeny: escapeTriggersDeny,"))
        // The full window hosts one shared workspace. Its destination switch never
        // instantiates Timeline and Terminal together.
        let window = try IntegrationSource.read("Window/RedesignWindowControllers.swift")
        #expect(window.contains("DesktopWorkspaceView(model: model, appState: appState)"))
        let workspace = try IntegrationSource.read("Window/DesktopWorkspaceView.swift")
        #expect(workspace.contains("switch model.section {"))
        #expect(workspace.contains("DesktopTaskSurface(surface: .workspace, appState: appState)"))
        #expect(workspace.contains("case .terminal:"))
    }

    @Test func aPromptStaysUpWhileAnotherSurfaceStillShowsTheCard() {
        let registry = IntegrationFixtures.registry()
        let model = registry.model(for: IntegrationFixtures.request("approval-1"), responder: RecordingResponder())
        registry.hostAppeared(model)       // timeline
        registry.hostAppeared(model)       // full window
        #expect(registry.hostDisappeared(model) == false)
        #expect(registry.hostDisappeared(model) == true)
    }
}
