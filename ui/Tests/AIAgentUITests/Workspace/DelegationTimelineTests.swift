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
