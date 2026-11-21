//
//  RunFixtures.swift
//  AIAgentUI
//
//  Session 4. An in-memory `RunsClient` and a demo set of runs (the prototype's nine) for
//  previews, render tests and the performance gate. Never used by the live app: the app's
//  client is `IPCClient` and its runs come from the backend.
//

import Foundation

@MainActor
final class PreviewRunsClient: RunsClient {
    struct Steer: Equatable { let runID: RunID; let text: String; let how: SteerHow }

    private(set) var steers: [Steer] = []
    private(set) var started: [RunSpec] = []
    private(set) var pins: [String] = []
    private(set) var subscribed: [RunID] = []
    private(set) var stopped: [RunID] = []
    private(set) var rewound: [String] = []
    private(set) var answers: [String] = []
    private(set) var resumed: [RunID] = []
    private(set) var paused: [RunID] = []
    private(set) var continued: [RunID] = []
    /// What `listRuns` returns.
    var listed: [RunSnapshot] = []
    /// What `subscribeRun` returns for a run (a working stand-in otherwise).
    var snapshots: [RunID: RunSnapshot] = [:]

    /// Simulate replay notifications or a subscription error in memory.
    var onSubscribe: ((RunID, Int) async throws -> Void)?
    var onStart: ((RunSpec) async throws -> Void)?

    func startRun(_ spec: RunSpec) async throws -> RunSnapshot {
        started.append(spec)
        let id = "run-preview-\(started.count)"
        try await onStart?(spec)
        return RunSnapshot(id: id, spec: spec, state: .queued, step: "Queued",
                           startedMs: Int(Date().timeIntervalSince1970 * 1000), tokens: 0, costUSD: 0,
                           filesTouched: 0, approvalsWaiting: 0)
    }

    func stopRun(_ id: RunID) async throws -> RunSnapshot {
        stopped.append(id)
        return RunSnapshot(id: id, spec: RunSpec(task: id), state: .stopped, step: "Stopped", startedMs: 0,
                           tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
    }

    func listRuns() async throws -> [RunSnapshot] { listed }

    func subscribeRun(_ id: RunID, fromSeq: Int) async throws -> RunSnapshot {
        subscribed.append(id)
        try await onSubscribe?(id, fromSeq)
        return snapshots[id] ?? RunSnapshot(id: id, spec: RunSpec(task: id), state: .working, step: "", startedMs: 0,
                                            tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
    }

    func unsubscribeRun(_ id: RunID) async throws {}

    func steerRun(_ id: RunID, text: String, how: SteerHow) async throws -> String {
        steers.append(Steer(runID: id, text: text, how: how))
        return "steer-\(steers.count)"
    }

    func pinRule(_ id: RunID, rule: String) async throws -> String {
        pins.append("\(id): \(rule)")
        return "rule-\(pins.count)"
    }

    func unpinRule(_ id: RunID, ruleID: String) async throws {}

    func rewindRun(_ id: RunID, checkpoint: String) async throws -> (run: RunSnapshot, undone: Int) {
        rewound.append(checkpoint)
        // Not a subscription: the store follows an ended run again itself (Session 1).
        let snapshot = snapshots[id] ?? RunSnapshot(id: id, spec: RunSpec(task: id), state: .working, step: "",
                                                    startedMs: 0, tokens: 0, costUSD: 0, filesTouched: 0,
                                                    approvalsWaiting: 0)
        return (snapshot, 0)
    }

    func pauseRun(_ id: RunID) async throws -> RunSnapshot {
        var snapshot = try await resumeRun(id)  // Session 1: pause after this step
        resumed.removeLast()
        paused.append(id)
        snapshot.state = .paused
        return snapshot
    }

    func continueRun(_ id: RunID) async throws -> RunSnapshot {
        var snapshot = try await resumeRun(id)
        resumed.removeLast()
        continued.append(id)
        snapshot.state = .working
        return snapshot
    }

    func resumeRun(_ id: RunID) async throws -> RunSnapshot {
        resumed.append(id)
        var snapshot = snapshots[id] ?? RunSnapshot(id: id, spec: RunSpec(task: id), state: .working, step: "",
                                                    startedMs: 0, tokens: 0, costUSD: 0, filesTouched: 0,
                                                    approvalsWaiting: 0)
        snapshot.state = .working
        return snapshot
    }

    func setRunBudget(_ id: RunID, _ budget: RunBudget) async throws -> RunSnapshot {
        try await subscribeRun(id, fromSeq: 0)
    }

    func answerRun(_ id: RunID, questionID: String, choice: String) async throws {
        answers.append("\(questionID): \(choice)")
    }

    func confirmRunApproval(_ id: String, approved: Bool) async throws {
        answers.append("\(id): \(approved ? "approved" : "denied")")
    }
}

/// The prototype's nine runs, with events for the ones a preview opens.
@MainActor
enum RunFixtures {
    struct Demo {
        let task: String
        let workspace: String
        let state: RunState
        let step: String
        let stepIndex: Int
        let tokens: Int
        let cost: Double
        let files: Int
        let approvals: Int
        let reason: String
        let pins: [String]
    }

    static let demos: [Demo] = [
        Demo(task: "Fix failing invoice tests", workspace: "ledger-app", state: .working, step: "Running pytest tests/invoices",
             stepIndex: 4, tokens: 18_400, cost: 0.21, files: 3, approvals: 0, reason: "", pins: ["Don’t touch migrations"]),
        Demo(task: "Compare M4 laptop prices", workspace: "ledger-app", state: .working, step: "Opening the bestbuy.com listing",
             stepIndex: 2, tokens: 9_200, cost: 0.09, files: 0, approvals: 0, reason: "", pins: ["US stores only"]),
        Demo(task: "Summarize Q3 board PDF", workspace: "ledger-app", state: .needsYou, step: "Asking about the appendix",
             stepIndex: 2, tokens: 12_100, cost: 0.11, files: 0, approvals: 0, reason: "Include the appendix tables?", pins: []),
        Demo(task: "Clean up Downloads folder", workspace: "ledger-app", state: .needsYou, step: "Waiting for approval",
             stepIndex: 2, tokens: 4_300, cost: 0.04, files: 0, approvals: 1, reason: "Approve moving 48 files", pins: ["Never delete, only move"]),
        Demo(task: "Chart monthly spend from CSV", workspace: "ledger-app", state: .working, step: "Grouping by month",
             stepIndex: 1, tokens: 3_100, cost: 0.03, files: 1, approvals: 0, reason: "", pins: []),
        Demo(task: "Book dentist on clinic site", workspace: "ledger-app", state: .working, step: "Picking 9:30 AM",
             stepIndex: 3, tokens: 7_600, cost: 0.08, files: 0, approvals: 0, reason: "", pins: ["Mornings only"]),
        Demo(task: "Rename screenshots by date", workspace: "ledger-app", state: .queued, step: "Queued",
             stepIndex: 0, tokens: 0, cost: 0, files: 0, approvals: 0, reason: "", pins: []),
        Demo(task: "Draft release notes v2.3", workspace: "ledger-app", state: .done, step: "Finished",
             stepIndex: 5, tokens: 21_800, cost: 0.12, files: 4, approvals: 0, reason: "", pins: []),
        Demo(task: "Update dependencies", workspace: "ledger-app", state: .failed, step: "Failed",
             stepIndex: 2, tokens: 5_200, cost: 0.05, files: 0, approvals: 0, reason: "pip couldn’t find numpy==3.0", pins: []),
    ]

    static let baseMs = 1_793_000_000_000

    static func snapshot(_ index: Int) -> RunSnapshot {
        let demo = demos[index]
        var snapshot = RunSnapshot(id: "run-demo-\(index + 1)", spec: RunSpec(task: demo.task, workspaceID: demo.workspace),
                                   state: demo.state, step: demo.step, startedMs: baseMs + index * 60_000,
                                   tokens: demo.tokens, costUSD: demo.cost, filesTouched: demo.files,
                                   approvalsWaiting: demo.approvals)
        snapshot.stepIndex = demo.stepIndex
        snapshot.reason = demo.reason
        snapshot.pinnedRules = demo.pins.enumerated().map { PinnedRule(ruleID: "rule-\(index)-\($0)", text: $1) }
        if demo.state.isTerminal { snapshot.endedMs = baseMs + index * 60_000 + 400_000 }
        return snapshot
    }

    /// A store holding the nine demo runs; the first two carry timeline events.
    static func demoStore() -> RunStore {
        let store = RunStore()
        for index in demos.indices { store.upsert(snapshot(index)) }
        var seq = 0
        func add(_ run: RunID, _ kind: RunEventKind, _ payload: [String: RunPayloadValue]) {
            seq += 1
            store.apply(event: AgentRunEvent(id: run, seq: seq, kind: kind, payload: payload, atMs: baseMs + seq))
        }
        let code = "run-demo-1"
        add(code, .tool, ["name": .string("shell"), "status": .string("executing"), "summary": .string("pytest tests/invoices -q")])
        add(code, .tool, ["name": .string("shell"), "status": .string("failed"), "summary": .string("3 failed, 6 passed")])
        add(code, .checkpoint, ["checkpoint": .string("ckpt-1"), "step": .int(1), "label": .string("After shell")])
        add(code, .tool, ["name": .string("files"), "status": .string("success"), "summary": .string("Edited invoice_total.py")])
        add(code, .checkpoint, ["checkpoint": .string("ckpt-2"), "step": .int(2), "label": .string("After files")])
        add(code, .steer, ["steer_id": .string("steer-1"), "text": .string("Use Decimal, not float"), "how": .string("next_step")])
        add(code, .tool, ["name": .string("shell"), "status": .string("executing"), "summary": .string("pytest tests/invoices -q")])
        add(code, .text, ["delta": .string("The rounding bug is in `invoice_total.py`: totals used `round()` on floats.")])
        let research = "run-demo-2"
        seq = 0
        add(research, .tool, ["name": .string("browse_web"), "status": .string("success"), "summary": .string("apple.com · $1,599")])
        add(research, .tool, ["name": .string("browse_web"), "status": .string("success"), "summary": .string("notebookcheck.net review")])
        add(research, .tool, ["name": .string("browse_web"), "status": .string("executing"), "summary": .string("bestbuy.com listing")])
        store.apply(steer: SteerStatusUpdate(id: research, seq: 99, steerID: "steer-2", status: .applied, step: 3))
        return store
    }
}

/// A steer sender that sends nothing (previews and render tests).
@MainActor
final class PreviewSteerSender: SteeringSending {
    func steer(runID: String, text: String, how: String) async throws -> String { "steer-preview" }
    func pin(runID: String, rule: String) async throws -> String { "rule-preview" }
    func startFollowUp(of runID: String, task: String) async throws -> String { "run-preview" }
    func startRun(task: String) async throws -> String { "run-preview" }
}
