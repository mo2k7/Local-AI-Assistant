//
//  RunBoardPreviews.swift
//  AIAgentUI
//
//  The minimal Run board with a fixture store: light, dark and Reduce Motion. run-1 leads two
//  workers (one beside it, one done) and a chat delegated one more (Session 3).
//

#if DEBUG
import SwiftUI

@MainActor
enum RunBoardPreviewFixture {
    static func store() -> RunStore {
        let store = RunStore()
        func add(_ id: String, _ task: String, _ state: RunState, step: String, tokens: Int,
                 cost: Double, started: Int, ended: Int? = nil, approvals: Int = 0,
                 parent: RunID? = nil, leadSession: String? = nil, background: Bool = false) {
            var spec = RunSpec(task: task)
            spec.parent = parent
            spec.leadSession = leadSession
            var snapshot = RunSnapshot(id: id, spec: spec, state: state, step: step,
                                       startedMs: started, tokens: tokens, costUSD: cost,
                                       filesTouched: 0, approvalsWaiting: approvals)
            snapshot.endedMs = ended
            snapshot.background = background
            if state == .working, parent == nil, leadSession == nil {
                snapshot.pinnedRules = [PinnedRule(ruleID: "rule-1", text: "Only Apple's own store prices")]
                snapshot.checkpoints = [CheckpointRef(checkpoint: "ckpt-0001", step: 1,
                                                      label: "After browse_web", createdMs: started)]
            }
            store.upsert(snapshot)
        }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        add("run-1", "Compare M4 laptop prices and write a table", .working, step: "Calling browse_web",
            tokens: 18_342, cost: 0.0041, started: now - 95_000)
        add("run-2", "Tidy the Downloads folder", .needsYou, step: "Waiting for your approval",
            tokens: 4_210, cost: 0.0009, started: now - 40_000, approvals: 1)
        add("run-3", "Summarize this week's notes", .queued, step: "Queued", tokens: 0, cost: 0,
            started: now - 2_000, background: true)
        add("run-4", "Draft the release notes", .done, step: "Done", tokens: 9_870, cost: 0.0022,
            started: now - 600_000, ended: now - 420_000)
        add("run-5", "Prices at the Apple Store", .working, step: "Reading the page", tokens: 2_120,
            cost: 0.0004, started: now - 80_000, parent: "run-1")
        add("run-6", "Prices at two resellers", .done, step: "Done", tokens: 3_400, cost: 0.0007,
            started: now - 85_000, ended: now - 30_000, parent: "run-1")
        add("run-7", "Find last month's receipts", .working, step: "Calling files", tokens: 1_050,
            cost: 0.0002, started: now - 20_000, leadSession: "chat-preview")
        store.entry("run-2")?.apply(AgentRunEvent(id: "run-2", seq: 1, kind: .approval, payload: [
            "approval_id": .string("run-2"), "tool": .string("request_permission"),
            "title": .string("Allow files"), "detail": .string("Move 14 screenshots to Pictures/Screenshots"),
            "risk": .string("medium"), "requires_owner_auth": .bool(false), "expires_at_ms": .null], atMs: now))
        return store
    }
}

#Preview("Run Board · Light") {
    RunBoardView(store: RunBoardPreviewFixture.store(), client: nil)
        .frame(width: 1180, height: 760).preferredColorScheme(.light)
}

#Preview("Run Board · Dark") {
    RunBoardView(store: RunBoardPreviewFixture.store(), client: nil)
        .frame(width: 1180, height: 760).preferredColorScheme(.dark)
}

#Preview("Run Board · Reduce Motion") {
    RunBoardView(store: RunBoardPreviewFixture.store(), client: nil)
        .frame(width: 1180, height: 760).forceReducedMotion()
}
#endif
