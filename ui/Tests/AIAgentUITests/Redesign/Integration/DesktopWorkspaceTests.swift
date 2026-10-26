import Foundation
import Testing
@testable import AIAgentApp

@Suite("Desktop workspace", .serialized)
@MainActor
struct DesktopWorkspaceTests {
    @Test func pendingApprovalCannotBeHiddenByTerminalNavigation() {
        let chat = ChatState.shared
        let prior = chat.currentToolCall
        let cancelling = chat.isCancellationInFlight
        defer {
            chat.currentToolCall = prior
            chat.isCancellationInFlight = cancelling
        }
        chat.isCancellationInFlight = false
        chat.currentToolCall = PlanReviewFixtures.applyCardToolCall(
            PlanReviewFixtures.schoolPlan(includeTrash: false).ops)
        let model = AgentWindowModel()
        model.tab = .terminal
        #expect(model.tab == .timeline)
        // Cancellation removes the decision; navigation itself never approves it.
        chat.isCancellationInFlight = true
        #expect(model.tab == .terminal)
        chat.isCancellationInFlight = false
        #expect(model.tab == .timeline)
        chat.currentToolCall = nil
        #expect(model.tab == .terminal)
        // A card arriving while Terminal is already selected must also be revealed.
        chat.currentToolCall = PlanReviewFixtures.applyCardToolCall(
            PlanReviewFixtures.schoolPlan(includeTrash: false).ops)
        #expect(model.tab == .timeline)
    }

    @Test func shortcutCannotCoverPendingDecisionWithPalette() {
        let chat = ChatState.shared
        let prior = chat.currentToolCall
        let cancelling = chat.isCancellationInFlight
        defer {
            chat.currentToolCall = prior
            chat.isCancellationInFlight = cancelling
        }
        chat.isCancellationInFlight = false
        chat.currentToolCall = PlanReviewFixtures.applyCardToolCall(
            PlanReviewFixtures.schoolPlan(includeTrash: false).ops)
        var paletteToggles = 0
        var panelToggles = 0
        let router = PanelHotkeyRouter(
            isPanelKey: { true }, isSetupOpen: { false },
            togglePanel: { panelToggles += 1 }, togglePalette: { paletteToggles += 1 },
            notificationCenter: NotificationCenter())
        #expect(router.handle(.primary) == .none)
        #expect(router.handle(.fallback) == .togglePanel)
        #expect(paletteToggles == 0)
        #expect(panelToggles == 1)
    }

}
