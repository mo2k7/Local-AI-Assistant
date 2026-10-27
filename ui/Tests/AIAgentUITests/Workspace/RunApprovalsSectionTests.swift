import Testing
@testable import AIAgentApp

@Suite("Run approvals in the inspector")
@MainActor
struct RunApprovalsSectionTests {
    private let runID = "run-" + String(repeating: "c", count: 32)

    @Test func cardsThenUncardedNotes() {
        let store = RunStore()
        store.upsert(RunSnapshot(id: runID, spec: RunSpec(task: "t"), state: .needsYou, step: "", startedMs: 1,
                                 tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 2))
        for (seq, id, tool) in [(1, "a-1", "files"), (2, "a-2", "request_permission")] {
            store.apply(event: AgentRunEvent(id: runID, seq: seq, kind: .approval, payload: [
                "approval_id": .string(id), "tool": .string(tool), "title": .string(id), "detail": .string(""),
                "risk": .string("medium"), "requires_owner_auth": .bool(false), "expires_at_ms": .null], atMs: seq))
        }
        _ = store.receiveApproval(ToolCall(name: "files", arguments: [
            "approval_id": .string("a-1"), "title": .string("Move files"), "detail": .string("x"), "risk": .string("medium"),
            "reasons": .array([]), "offers_always": .bool(false), "requires_owner_auth": .bool(false)], status: .pending),
            requestID: runID)
        let items = RunApprovalsSection.items(store.entry(runID)!)
        #expect(items.map(\.id) == ["a-1", "a-2"])
        #expect(items.first?.isCard == true)
        #expect(items.last?.isCard == false)
    }
}
