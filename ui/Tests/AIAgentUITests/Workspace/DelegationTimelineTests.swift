#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 3's Lead + workers (docs/mission-protocol.md §10) in the chat timeline: each
// `delegate` step is a live child agent linked to the Run Board; `collect` lists them.

private let child1 = "run-" + String(repeating: "1", count: 32)
private let child2 = "run-" + String(repeating: "2", count: 32)

private func delegateCall(_ status: ToolCallStatus, runID: String? = child1, task: String = "Read the Q3 filings") -> ToolCall {
    var arguments: [String: ArgumentValue] = ["task": .string(task)]
    if let runID { arguments["run_id"] = .string(runID) }
    return ToolCall(name: "delegate", arguments: arguments, status: status,
                    result: status == .success ? "Started agent: \(task)" : nil)
}

private func collectCall(_ ids: [String], status: ToolCallStatus = .executing) -> ToolCall {
    ToolCall(name: "collect", arguments: ["ids": .array(ids.map { .string($0) })], status: status)
}

/// A tool_call message exactly as the backend sends it (orchestrator `_run_delegation_tool`):
/// no per-call id, and the success message carries host-added arguments.
private func wire(_ name: String, _ arguments: String, _ status: String, result: String? = nil) throws -> ToolCall {
    let resultJSON = result.map { #","result":"\#($0)""# } ?? ""
    let json = #"{"jsonrpc":"2.0","id":"req-1","type":"tool_call","tool":{"name":"\#(name)","arguments":\#(arguments),"status":"\#(status)"\#(resultJSON)}}"#
    return try JSONDecoder().decode(ToolCallResponse.self, from: Data(json.utf8)).toToolCall()
}

@MainActor
private func snap(_ id: String, _ state: RunState, step: String = "Reading 10-Q", cost: Double = 0.02) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: "Read the Q3 filings", workspaceID: "general"), state: state, step: step,
                startedMs: 1, tokens: 900, costUSD: cost, filesTouched: 0, approvalsWaiting: 0)
}

@Suite("Delegation in the chat timeline")
@MainActor
struct DelegationTimelineTests {
    @Test func delegateReadsAsStartingAnAgent() {
        let running = ToolStepPresentation.describe(delegateCall(.executing, runID: nil))
        #expect(running.runningVerb == "Starting agent")
        #expect(running.verb == "Started agent")
        #expect(running.headerLabel == "Starting an agent")
        #expect(running.target == "Read the Q3 filings")
        #expect(running.icon == .spark)
    }

    @Test func collectSaysHowManyAgents() {
        #expect(ToolStepPresentation.describe(collectCall([child1, child2])).target == "2 agents")
        #expect(ToolStepPresentation.describe(collectCall([child1])).target == "1 agent")
        let presentation = ToolStepPresentation.describe(collectCall([child1]))
        #expect(presentation.runningVerb == "Waiting for")
        #expect(presentation.verb == "Collected")
        #expect(presentation.headerLabel == "Waiting for agents")
    }

    @Test func theLeadsStatusAndCancelReadAsCoordination() {
        let cancel = ToolStepPresentation.describe(ToolCall(name: "stop_agent", arguments: ["id": .string(child1)], status: .success))
        #expect(cancel.verb == "Stopped agent" && cancel.runningVerb == "Stopping agent")
        let status = ToolStepPresentation.describe(ToolCall(name: "agent_status", arguments: [:], status: .success))
        #expect(status.verb == "Checked agents" && status.runningVerb == "Checking agents")
        #expect(status.target == "")
    }

    @Test func onlyAStartedDelegateNamesItsChild() {
        #expect(TimelineDelegation.childRunID(delegateCall(.success)) == child1)
        #expect(TimelineDelegation.childRunID(delegateCall(.executing, runID: nil)) == nil)
        #expect(TimelineDelegation.childRunID(delegateCall(.failed, runID: nil)) == nil)
        #expect(TimelineDelegation.childRunID(ToolCall(name: "files", arguments: ["run_id": .string(child1)], status: .success)) == nil)
    }

    @Test func runIDsFromArgumentsMustBeRunIDs() {
        #expect(TimelineDelegation.childRunID(delegateCall(.success, runID: "../../etc")) == nil)
        #expect(TimelineDelegation.childRunID(delegateCall(.success, runID: "run-XYZ")) == nil)
        let many = (0..<30).map { "run-" + String(format: "%032x", $0) }
        let ids = TimelineDelegation.collectedRunIDs(collectCall(["nope"] + many + [child1, child1]))
        #expect(ids.count == TimelineDelegation.maxChildren)
        #expect(!ids.contains("nope"))
        #expect(Set(ids).count == ids.count)
    }

    @Test func childFactsFollowTheRun() {
        let store = RunStore()
        #expect(DelegatedAgentFacts.make(store.entry(child1)) == DelegatedAgentFacts(
            stateTitle: "Starting", state: nil, detail: "Shows here once it's on the Run Board", cost: nil))
        store.upsert(snap(child1, .working))
        let working = DelegatedAgentFacts.make(store.entry(child1))
        #expect(working.stateTitle == "Working")
        #expect(working.state == .working)
        #expect(working.detail == RunCardFacts.stepLine(snap(child1, .working)))
        #expect(working.cost == "$0.02")
        store.upsert(snap(child1, .needsYou))
        #expect(DelegatedAgentFacts.make(store.entry(child1)).stateTitle == "Needs You")
    }

    @Test func followSubscribesAChildOnceAndRevealOpensItOnTheBoard() async {
        let client = PreviewRunsClient()
        client.listed = []
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: DelegationAllowAuth())
        let env = WorkspaceEnvironment(store: RunStore(), client: client, workspaces: workspaces, grantFolder: { _ in })
        await env.connect()
        client.snapshots[child1] = snap(child1, .working)
        await env.follow(child1)
        await env.follow(child1)
        #expect(client.subscribed == [child1])
        #expect(env.store.entry(child1)?.snapshot.state == .working)
        #expect(await env.reveal(child1))
        #expect(env.navigation.destination == .board("general"))
        #expect(env.navigation.selectedRunID == child1)
    }

    @Test func revealNeedsTheRunsWindow() async {
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(),
                                       workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(),
                                                                  auth: DelegationAllowAuth()),
                                       grantFolder: { _ in })
        #expect(!(await env.reveal(child1)))
    }

    /// The owner's report: each delegate showed a "Starting agent" step spinning forever beside
    /// a separate "Started agent" step, because the success message adds `run_id`/`cap_usd` (and
    /// collect's adds `cut_short`), so it never matched its own call. The real sequence: two
    /// delegates in parallel, collect, the children end, collect returns; the lead still writes.
    @Test func eachCallIsOneStepThatStopsRunningWhenItsCallReturns() throws {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let rowID = UUID()
        let a = #"{"task":"Find the biggest CSV"}"#, b = #"{"task":"Find the newest PDF"}"#
        let events: [(TimeInterval, ToolCall)] = try [
            (0.0, wire("delegate", a, "executing")),
            (0.1, wire("delegate", b, "executing")),
            (0.2, wire("delegate", #"{"task":"Find the newest PDF","run_id":"\#(child2)","cap_usd":0.5}"#,
                       "success", result: "Started agent: Find the newest PDF")),
            (0.3, wire("delegate", #"{"task":"Find the biggest CSV","run_id":"\#(child1)","cap_usd":0.5}"#,
                       "success", result: "Started agent: Find the biggest CSV")),
            (0.4, wire("collect", #"{"ids":["\#(child1)","\#(child2)"]}"#, "executing")),
            (300.4, wire("collect", #"{"ids":["\#(child1)","\#(child2)"],"cut_short":["\#(child2)"]}"#,
                         "success", result: "Collected 2 agents, 1 cut short by its budget")),
        ]
        var lanes: [ToolCall] = []
        var ledger = TimelineRunLedger()
        for (seconds, incoming) in events {
            lanes = ToolLaneBoard.apply(lanes, incoming: incoming)
            ledger.observe(TimelineLiveSnapshot(
                streamingRowID: rowID, status: .callingTool(toolName: incoming.name), toolCall: incoming,
                pendingApprovalID: nil, isCancellationInFlight: false, isConnected: true, mode: .direct,
                deepThink: false, attachmentCount: 0, toolCalls: lanes), now: t0.addingTimeInterval(seconds))
        }
        #expect(lanes.count == 3)
        let rows = [TimelineRowSnapshot(id: UUID(), role: .user, content: "Find my files", timestamp: t0,
                                        isStreaming: false, toolCall: nil),
                    TimelineRowSnapshot(id: rowID, role: .assistant, content: "", timestamp: t0,
                                        isStreaming: true, toolCall: nil)]
        let run = try #require(TimelineBuilder.build(rows: rows, ledger: ledger, live: TimelineLiveContext(status: .streaming),
                                                     now: t0.addingTimeInterval(400)).last)
        #expect(run.isLive)                                     // the lead is still answering
        let nodes = run.items.compactMap { item -> TimelineToolNode? in
            if case .tool(let node) = item.kind { return node }
            return nil
        }
        #expect(nodes.map(\.call.name) == ["delegate", "delegate", "collect"])
        #expect(nodes.map(\.status) == [.done, .done, .done])  // no spinner once a call returned
        let durations = nodes.map { $0.duration ?? -1 }
        #expect(abs(durations[0] - 0.3) < 0.001 && abs(durations[1] - 0.1) < 0.001 && abs(durations[2] - 300) < 0.001)
        #expect(TimelineDelegation.childRunID(nodes[0].call) == child1)
        #expect(TimelineDelegation.budgetUSD(nodes[0].call) == 0.5)
        #expect(TimelineDelegation.childRunID(nodes[1].call) == child2)
        #expect(TimelineDelegation.cutShortRunIDs(nodes[2].call) == [child2])
        #expect(!TimelineDelegation.showsResultLine(nodes[0].call))   // its agent's card says it
        #expect(TimelineDelegation.showsResultLine(nodes[2].call))
    }

    /// Only the keys the host adds to these two tools are ignored when matching; any other
    /// difference is another call, for every tool.
    @Test func onlyTheHostsOwnKeysAreIgnoredWhenMatchingACall() {
        let running = ToolCall(name: "delegate", arguments: ["task": .string("A")], status: .executing)
        let otherTask = ToolCall(name: "delegate", arguments: ["task": .string("B"), "run_id": .string(child1)],
                                 status: .success)
        #expect(ToolLaneBoard.apply([running], incoming: otherTask).count == 2)
        let shell = ToolCall(name: "shell", arguments: ["command": .string("ls")], status: .executing)
        let shellDone = ToolCall(name: "shell", arguments: ["command": .string("ls"), "run_id": .string(child1)],
                                 status: .success)
        #expect(ToolLaneBoard.apply([shell], incoming: shellDone).count == 2)
        let started = ToolCall(name: "delegate", arguments: ["task": .string("A"), "run_id": .string(child1),
                                                             "cap_usd": .double(0.5)], status: .success)
        let merged = running.merged(with: started)
        #expect(merged.id == running.id && merged.status == .success)
        #expect(merged.arguments == started.arguments)            // the card reads the host's run id
    }

    /// The collect step doesn't repeat the agents' cards (each delegate step has its own): while it
    /// waits it says how many are still going.
    @Test func collectWaitsWithACompactCount() {
        #expect(TimelineDelegation.waitingLine([.working, .done, .done]) == "1 working, 2 done")
        #expect(TimelineDelegation.waitingLine([nil, .paused, .needsYou, .stopped, .failed, .queued])
                == "2 working, 1 needs you, 1 stopped, 1 failed, 1 starting")
        #expect(TimelineDelegation.waitingLine([]) == "")
        let store = RunStore()
        store.upsert(snap(child1, .working))
        store.upsert(snap(child2, .done, step: "Done"))
        #expect(TimelineDelegation.waitingLine(for: [child1, child2], in: store) == "1 working, 1 done")
    }

    @Test func delegateAndCollectStepsRenderWithLiveChildren() throws {
        let store = RunStore()
        store.upsert(snap(child1, .working))
        store.upsert(snap(child2, .done, step: "Done"))
        let delegate = TimelineToolNode(call: delegateCall(.success), presentation: .describe(delegateCall(.success)),
                                        status: .done, startedAt: nil, duration: 1.2, liveDetail: "")
        let collect = TimelineToolNode(call: collectCall([child1, child2]), presentation: .describe(collectCall([child1, child2])),
                                       status: .running, startedAt: Date(), duration: nil, liveDetail: "")
        let view = VStack(alignment: .leading, spacing: 12) {
            TimelineToolContent(node: delegate, stepIndex: 1)
            TimelineToolContent(node: collect, stepIndex: 2)
        }
        .environment(\.delegatedAgentStore, store)
        .padding(16)
        .frame(width: 520)
        let shots = WorkspaceRender.allModes(view, name: "timeline-delegation")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}

@MainActor
private final class DelegationAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}
#endif
