import Foundation
import Testing
@testable import AIAgentApp

@Suite("Desktop workspace", .serialized)
@MainActor
struct DesktopWorkspaceTests {
    @Test func settingsFromNotesUsesTimelineInlineOverlay() {
        let chat = ChatState.shared
        let prior = chat.currentToolCall
        defer { chat.currentToolCall = prior }
        chat.currentToolCall = nil
        let model = AgentWindowModel()
        let navigation = AppNavigation()
        model.section = .notes
        #expect(DesktopWorkspacePolicy.openSettings(model: model, navigation: navigation))
        #expect(model.section == .timeline)
        #expect(navigation.isInlineSettingsPresented)
    }

    @Test func settingsCannotCoverPendingApprovalOrChangeRequestedDestination() {
        let chat = ChatState.shared
        let prior = chat.currentToolCall
        let cancelling = chat.isCancellationInFlight
        defer { chat.currentToolCall = prior; chat.isCancellationInFlight = cancelling }
        chat.currentToolCall = nil
        chat.isCancellationInFlight = false
        let model = AgentWindowModel()
        let navigation = AppNavigation()
        model.section = .notes
        chat.currentToolCall = PlanReviewFixtures.applyCardToolCall(
            PlanReviewFixtures.schoolPlan(includeTrash: false).ops)
        #expect(!DesktopWorkspacePolicy.openSettings(model: model, navigation: navigation))
        #expect(!navigation.isInlineSettingsPresented)
        #expect(model.section == .timeline)
        chat.currentToolCall = nil
        #expect(model.section == .notes)
    }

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

    @Test func allWorkspaceDestinationsRevealPendingApproval() {
        let chat = ChatState.shared
        let prior = chat.currentToolCall
        let cancelling = chat.isCancellationInFlight
        defer { chat.currentToolCall = prior; chat.isCancellationInFlight = cancelling }
        chat.isCancellationInFlight = false
        let model = AgentWindowModel()
        for section in AgentWorkspaceSection.allCases {
            chat.currentToolCall = nil
            model.section = section
            #expect(model.section == section)
            chat.currentToolCall = PlanReviewFixtures.applyCardToolCall(
                PlanReviewFixtures.schoolPlan(includeTrash: false).ops)
            #expect(model.section == .timeline)
        }
    }

    /// Session 6: a chat that is answering no longer blocks switching (it keeps answering off
    /// screen); sending, loading history and a visible decision still do.
    @Test func sessionNavigationWaitsForSendingHistoryAndDecisionsOnly() {
        #expect(DesktopWorkspacePolicy.canChangeSession(sending: false, loadingHistory: false,
                                                        pendingDecision: false))
        #expect(!DesktopWorkspacePolicy.canChangeSession(sending: true, loadingHistory: false,
                                                         pendingDecision: false))
        #expect(!DesktopWorkspacePolicy.canChangeSession(sending: false, loadingHistory: true,
                                                         pendingDecision: false))
        #expect(!DesktopWorkspacePolicy.canChangeSession(sending: false, loadingHistory: false,
                                                         pendingDecision: true))
    }

    @Test func sessionSidebarIsBoundedAndSearchesRealTitles() {
        let sessions = (0..<200).map { index in
            SessionListItem(sessionId: "session-\(index)", title: "Project \(index)",
                memoryMode: .on, updatedAt: Double(index), status: "active")
        }
        #expect(DesktopWorkspacePolicy.sessions(sessions, query: "").count == 50)
        #expect(DesktopWorkspacePolicy.sessions(sessions, query: " Project 199 ").map(\.id)
            == ["session-199"])
        #expect(DesktopWorkspacePolicy.sessions(sessions, query: "missing").isEmpty)
        #expect(!PlanReviewWindow.allowsDecisions)
    }

    @Test func inspectorCannotCoverPendingDecisionAtNarrowWindowWidths() {
        #expect(DesktopWorkspacePolicy.inspectorPresented(requested: true, pendingDecision: false))
        #expect(!DesktopWorkspacePolicy.inspectorPresented(requested: true, pendingDecision: true))
        #expect(!DesktopWorkspacePolicy.inspectorPresented(requested: false, pendingDecision: false))
    }

}
