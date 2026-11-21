import Testing
@testable import AIAgentApp

@Suite("Workspace navigation")
@MainActor
struct WorkspaceNavigationTests {
    private func info(_ id: String, live: Bool = true) -> SteerTargetInfo {
        SteerTargetInfo(id: id, task: "Task \(id)", isLive: live, stepLabel: "Step 1 of 3")
    }

    private func nav() -> WorkspaceNavigation {
        WorkspaceNavigation(steering: SteeringController(sender: RecordingSteerSender()))
    }

    @Test func selectRunTargetsAndOpensInspector() {
        let n = nav()
        n.selectRun("a", workspaceID: "general", info: info("a"))
        #expect(n.selectedRunID == "a")
        #expect(n.inspectorVisible)
        #expect(n.steering.target?.id == "a")
    }

    @Test func enteringAnotherProjectsBoardReleasesTheOldRunButKeepsTheDraft() {
        let n = nav()
        n.destination = .board("first")
        n.selectRun("a", workspaceID: "first", info: info("a"))
        n.steering.draft = "Keep this draft"
        n.focusMode = true
        n.destination = .board("second")
        #expect(n.selectedRunID == nil)
        #expect(n.steering.target == nil)
        #expect(!n.inspectorVisible && !n.focusMode)
        #expect(n.steering.draft == "Keep this draft")
    }

    @Test func visitingInboxExitsFocusAndKeepsQuickCapturesTarget() {
        let n = nav()
        n.selectRun("a", workspaceID: "general", info: info("a"))
        n.focusMode = true
        n.destination = .inbox
        #expect(!n.focusMode)
        #expect(n.steering.target?.id == "a")
        n.destination = .board("general")
        #expect(n.selectedRunID == "a" && n.inspectorVisible)
    }

    @Test func commandNumberJumpsToItsWorkspaceBoard() {
        let n = nav()
        n.destination = .inbox
        n.reconcile(liveIDs: ["a", "b"], existing: ["a", "b"])
        n.commandNumber(2) { id in id == "b" ? (workspaceID: "ledger", info: self.info("b")) : nil }
        #expect(n.destination == .board("ledger"))
        #expect(n.selectedRunID == "b")
        #expect(n.steering.target?.id == "b")
    }

    @Test func unknownNumberIsNoop() {
        let n = nav()
        n.reconcile(liveIDs: ["a"], existing: ["a"])
        n.commandNumber(5) { _ in nil }
        #expect(n.selectedRunID == nil)
        #expect(n.destination == .board(Workspace.generalID))
    }

    @Test func escapeLetsGoFirstThenLeavesFocusMode() {
        let n = nav()
        n.selectRun("a", workspaceID: "general", info: info("a"))
        n.focusMode = true
        #expect(n.escape())
        #expect(n.steering.target == nil)
        #expect(n.focusMode)
        #expect(n.escape())
        #expect(!n.focusMode)
        #expect(!n.escape())
    }

    @Test func removedRunClearsSelectionAndTarget() {
        let n = nav()
        n.reconcile(liveIDs: ["a"], existing: ["a"])
        n.selectRun("a", workspaceID: "general", info: info("a"))
        n.reconcile(liveIDs: [], existing: [])
        #expect(n.selectedRunID == nil)
        #expect(n.steering.target == nil)
        #expect(!n.inspectorVisible)
    }

    @Test func endedRunKeepsSelectionButLosesNumber() {
        let n = nav()
        n.reconcile(liveIDs: ["a"], existing: ["a"])
        n.selectRun("a", workspaceID: "general", info: info("a"))
        n.reconcile(liveIDs: [], existing: ["a"])
        #expect(n.selectedRunID == "a")
        #expect(n.numbering.number(for: "a") == nil)
    }
}
