import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
private func store(with id: RunID = "run-a", state: RunState = .working) -> RunStore {
    let store = RunStore()
    store.upsert(RunSnapshot(id: id, spec: RunSpec(task: "Compare laptop prices"), state: state,
                             step: "Calling browse_web", startedMs: 1, tokens: 1_200, costUSD: 0.0042,
                             filesTouched: 0, approvalsWaiting: 0))
    return store
}

private func approvalEvent(_ id: RunID, _ seq: Int, approvalID: String) -> AgentRunEvent {
    AgentRunEvent(id: id, seq: seq, kind: .approval, payload: [
        "approval_id": .string(approvalID), "tool": .string("shell"), "title": .string("Run a command"),
        "detail": .string("rm -rf build"), "risk": .string("medium"),
        "requires_owner_auth": .bool(false), "expires_at_ms": .null,
    ], atMs: 1)
}

@MainActor
@Suite struct RunApprovalRoutingTests {
    @Test func runPendingToolCallBecomesABoardCard() throws {
        let runID = "run-" + String(repeating: "a", count: 32)
        let store = store(with: runID)
        let call = ToolCall(name: "shell", arguments: [
            "approval_id": .string("approval-1"), "title": .string("Run a command"),
            "detail": .string("rm -rf build"), "risk": .string("medium"),
            "reasons": .array([]), "offers_always": .bool(false), "requires_owner_auth": .bool(false),
        ], status: .pending)
        #expect(store.receiveApproval(call, requestID: runID))
        let entry = try #require(store.entry(runID))
        #expect(entry.approvalCards.map(\.approvalId) == ["approval-1"])
        store.apply(event: AgentRunEvent(id: runID, seq: 3, kind: .approvalResolved, payload: [
            "approval_id": .string("approval-1"), "decision": .string("approved")], atMs: 2))
        #expect(entry.approvalCards.isEmpty)
    }

    @Test func chatRequestsAreNotRunRequests() {
        #expect(RunStore.isRunRequest("run-0123456789abcdef0123456789abcdef"))
        #expect(RunStore.isRunRequest("req-42") == false)
        #expect(RunStore.isRunRequest("run-ABC") == false)
        let store = store()
        #expect(store.receiveApproval(ToolCall(name: "shell", arguments: [:]), requestID: "req-42") == false)
    }

    @Test func legacyApprovalsAreTrackedFromEvents() throws {
        let store = store()
        store.apply(event: approvalEvent("run-a", 2, approvalID: "run-a"))
        let entry = try #require(store.entry("run-a"))
        #expect(entry.openApprovals.map(\.approvalID) == ["run-a"])
        #expect(entry.openApprovals.first?.title == "Run a command")
        store.apply(event: AgentRunEvent(id: "run-a", seq: 3, kind: .approvalResolved, payload: [
            "approval_id": .string("run-a"), "decision": .string("denied")], atMs: 2))
        #expect(entry.openApprovals.isEmpty)
    }

    /// Security: the board answers a legacy confirm card only where the chat would
    /// (`ApprovalRouting` .alert = request_permission). A computer-use task is answered on
    /// its own approval panel, which checks permissions and starts the live session.
    @Test func onlyPermissionRequestsCanBeAllowedFromTheBoard() {
        func note(_ tool: String) -> RunApprovalNote {
            RunApprovalNote(approvalID: "run-a", tool: tool, title: "Allow \(tool)", detail: "",
                            risk: "medium", requiresOwnerAuth: false)
        }
        #expect(note("request_permission").boardCanAnswer)
        #expect(note("computer_use").boardCanAnswer == false)
        #expect(note("files").boardCanAnswer == false)
    }

    @Test func openQuestionClearsWhenTheRunWorksAgain() throws {
        let store = store()
        let entry = try #require(store.entry("run-a"))
        store.apply(event: AgentRunEvent(id: "run-a", seq: 2, kind: .question, payload: [
            "question_id": .string("q-1"), "text": .string("Budget reached: 1,100 of 1,000 tokens."),
            "choices": .array([.string("Continue"), .string("Stop")])], atMs: 1))
        #expect(entry.openQuestion?.questionID == "q-1")
        #expect(entry.openQuestion?.choices == ["Continue", "Stop"])
        var working = entry.snapshot
        working.state = .working
        store.apply(state: 3, snapshot: working)
        #expect(entry.openQuestion == nil)
    }
}

@MainActor
@Suite struct RunBoardSnapshotTests {
    @Test func rendersInLightAndDark() {
        let store = store()
        store.upsert(RunSnapshot(id: "run-b", spec: RunSpec(task: "Tidy Downloads"), state: .needsYou,
                                 step: "Waiting for your approval", startedMs: 2, tokens: 0, costUSD: 0,
                                 filesTouched: 0, approvalsWaiting: 1))
        for scheme in [ColorScheme.light, .dark] {
            let view = RunBoardView(store: store, client: nil)
                .frame(width: 1100, height: 700)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            #expect(renderer.nsImage != nil)
        }
    }
}
