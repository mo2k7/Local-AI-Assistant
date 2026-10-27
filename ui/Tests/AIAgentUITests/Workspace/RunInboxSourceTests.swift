#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
private func store(_ snapshots: [RunSnapshot]) -> RunStore {
    let store = RunStore()
    snapshots.forEach { store.upsert($0) }
    return store
}

@MainActor
private func snap(_ id: String, _ state: RunState, task: String = "Task", started: Int = 1, ended: Int? = nil,
                  approvals: Int = 0) -> RunSnapshot {
    var s = RunSnapshot(id: id, spec: RunSpec(task: task, workspaceID: "ledger-app"), state: state, step: "",
                        startedMs: started, tokens: 0, costUSD: 0, filesTouched: 2, approvalsWaiting: approvals)
    s.endedMs = ended
    return s
}

private func ev(_ id: String, _ seq: Int, _ kind: RunEventKind, _ payload: [String: RunPayloadValue]) -> AgentRunEvent {
    AgentRunEvent(id: id, seq: seq, kind: kind, payload: payload, atMs: 1_000 + seq)
}

private let approvalPayload: [String: RunPayloadValue] = [
    "approval_id": .string("approval-1"), "tool": .string("Files · apply"), "title": .string("Move 48 files"),
    "detail": .string("files apply plan-7f3c"), "risk": .string("high"), "requires_owner_auth": .bool(true),
    "expires_at_ms": .int(2_000_000),
]

@Suite("Run inbox source")
@MainActor
struct RunInboxSourceTests {
    @Test func questionRowFromNeedsYouRun() {
        let s = store([snap("r1", .needsYou, task: "Summarize Q3")])
        s.apply(event: ev("r1", 1, .question, ["question_id": .string("q-1"), "text": .string("Budget reached"),
                                              "choices": .array([.string("Continue"), .string("Stop")])]))
        let rows = RunInboxSource.rows(store: s)
        #expect(rows.count == 1)
        #expect(rows[0].kind == .question)
        #expect(rows[0].title == "Budget reached")
        #expect(rows[0].choices == ["Continue", "Stop"])
        #expect(rows[0].questionID == "q-1")
        #expect(rows[0].from == "Summarize Q3")
    }

    private let runID = "run-" + String(repeating: "b", count: 32)

    @Test func approvalCardRowsComeFromTheRunsCards() {
        let s = store([snap(runID, .needsYou, task: "Clean up Downloads", approvals: 1)])
        let call = ToolCall(name: "files", arguments: [
            "approval_id": .string("approval-1"), "title": .string("Move 48 files"), "detail": .string("files apply"),
            "risk": .string("high"), "reasons": .array([]), "offers_always": .bool(false), "requires_owner_auth": .bool(true),
        ], status: .pending)
        #expect(s.receiveApproval(call, requestID: runID))
        let rows = RunInboxSource.rows(store: s)
        #expect(rows.map(\.kind) == [.approval])
        #expect(rows.first?.approvalCard?.approvalId == "approval-1")
        #expect(rows.first?.approvalNote == nil)
        #expect(rows.first?.from == "Clean up Downloads")
        s.apply(event: ev(runID, 2, .approvalResolved, ["approval_id": .string("approval-1"), "decision": .string("approved")]))
        #expect(RunInboxSource.rows(store: s).allSatisfy { $0.kind != .approval })
    }

    @Test func legacyConfirmNotesAreRowsUntilResolved() {
        let s = store([snap("r1", .needsYou, approvals: 1)])
        var payload = approvalPayload
        payload["tool"] = .string("request_permission")
        s.apply(event: ev("r1", 1, .approval, payload))
        let row = RunInboxSource.rows(store: s).first { $0.kind == .approval }
        #expect(row?.approvalNote?.approvalID == "approval-1")
        #expect(row?.approvalNote?.boardCanAnswer == true)
        #expect(row?.approvalCard == nil)
        s.apply(event: ev("r1", 2, .approvalResolved, ["approval_id": .string("approval-1"), "decision": .string("denied")]))
        #expect(RunInboxSource.rows(store: s).allSatisfy { $0.kind != .approval })
    }

    @Test func aCardWinsOverItsOwnNote() {
        let s = store([snap(runID, .needsYou, approvals: 1)])
        s.apply(event: ev(runID, 1, .approval, approvalPayload))
        let call = ToolCall(name: "files", arguments: [
            "approval_id": .string("approval-1"), "title": .string("Move 48 files"), "detail": .string("x"),
            "risk": .string("high"), "reasons": .array([]), "offers_always": .bool(false), "requires_owner_auth": .bool(true),
        ], status: .pending)
        _ = s.receiveApproval(call, requestID: runID)
        let approvals = RunInboxSource.rows(store: s).filter { $0.kind == .approval }
        #expect(approvals.count == 1)
        #expect(approvals.first?.approvalCard != nil)
    }

    @Test func resultRowsForEndedRuns() {
        let s = store([snap("r1", .done, task: "Release notes", ended: 50), snap("r2", .failed, task: "Deps", ended: 60),
                       snap("r3", .working)])
        s.apply(event: ev("r1", 1, .finished, ["outcome": .string("done"), "task_id": .string("t1"),
                                              "sentence": .string("Created RELEASE-2.3.md.")]))
        let rows = RunInboxSource.rows(store: s)
        #expect(rows.map(\.kind) == [.result, .result])
        let done = rows.first { $0.runID == "r1" }
        #expect(done?.outcome == "done")
        #expect(done?.sentence == "Created RELEASE-2.3.md.")
        #expect(rows.first { $0.runID == "r2" }?.outcome == "failed")
    }

    @Test func inboxRendersEachKind() throws {
        let model = InboxListModel()
        let s = RunFixtures.demoStore()
        s.apply(event: ev("run-demo-4", 500, .approval, approvalPayload))
        s.apply(event: ev("run-demo-3", 500, .question, ["question_id": .string("q-9"), "text": .string("Include the appendix?"),
                                                        "choices": .array([.string("Yes"), .string("No")])]))
        model.update(RunInboxSource.rows(store: s))
        for kind in InboxRowKind.allCases {
            model.selectedID = model.groups.first { $0.kind == kind }?.rows.first?.id
            let shots = WorkspaceRender.allModes(
                WorkspaceInboxView(model: model, responder: nil, actions: InboxActions()).frame(width: 900, height: 560),
                name: "inbox-\(kind.rawValue)")
            let light = try #require(shots.light, "\(kind)")
            let dark = try #require(shots.dark, "\(kind)")
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(kind)")
        }
    }
}
#endif
