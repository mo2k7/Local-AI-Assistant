#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// A running step's live timer must not keep laying out an idle chat (Session 2's smoke: the chat
/// timeline with helpers laid out 46,542 times in 2 s at 100% main-thread CPU; every running
/// step did it, through the timer's tenth-of-a-second tick).
private let helperA = "run-" + String(repeating: "a", count: 32)
private let helperB = "run-" + String(repeating: "b", count: 32)

@MainActor
private func snap(_ id: String, _ state: RunState) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: "Read the Q3 filings", workspaceID: "general"), state: state,
                step: "Reading 10-Q", startedMs: 1, tokens: 900, costUSD: 0.02, filesTouched: 0, approvalsWaiting: 0)
}

@MainActor
private func idleLayouts<V: View>(_ view: V) async -> Int {
    let smoke = SmokeHost(view, size: CGSize(width: 620, height: 520), scheme: .light)
    defer { smoke.close() }
    await smoke.settle(1.0)
    return await smoke.idle(2).layouts
}

@Suite("A running step stays calm when idle", .serialized)
@MainActor
struct TimelineIdleTests {
    @Test func aRunningStepsTimerDoesNotLoop() async {
        let call = ToolCall(name: "files", arguments: ["action": .string("find"), "query": .string("csv")],
                            status: .executing)
        let node = TimelineToolNode(call: call, presentation: .describe(call), status: .running,
                                    startedAt: Date(), duration: nil, liveDetail: "")
        let layouts = await idleLayouts(TimelineToolContent(node: node, stepIndex: 1).padding(16))
        #expect(layouts <= LiveStatesSmokeTests.idleLayoutLimit, "a running step laid out \(layouts)× in 2 s idle")
    }

    @Test func theChatTimelineWithHelpersIsCalm() async {
        let store = RunStore()
        store.upsert(snap(helperA, .working))
        store.upsert(snap(helperB, .done))
        func delegate(_ id: String) -> TimelineToolNode {
            let call = ToolCall(name: "delegate", arguments: ["task": .string("Read"), "run_id": .string(id)],
                                status: .success, result: "Started agent: Read")
            return TimelineToolNode(call: call, presentation: .describe(call), status: .done, startedAt: nil,
                                    duration: 1.2, liveDetail: "")
        }
        let collectCall = ToolCall(name: "collect", arguments: ["ids": .array([.string(helperA), .string(helperB)])],
                                   status: .executing)
        let collect = TimelineToolNode(call: collectCall, presentation: .describe(collectCall), status: .running,
                                       startedAt: Date(), duration: nil, liveDetail: "")
        let view = ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TimelineToolContent(node: delegate(helperA), stepIndex: 1)
                TimelineToolContent(node: delegate(helperB), stepIndex: 2)
                TimelineToolContent(node: collect, stepIndex: 3)
            }
            .padding(16)
        }
        .environment(\.delegatedAgentStore, store)
        let layouts = await idleLayouts(view)
        #expect(layouts <= LiveStatesSmokeTests.idleLayoutLimit, "the helpers' timeline laid out \(layouts)× in 2 s idle")
    }

    @Test func theLiveTimerTicksOncePerSecond() {
        #expect(TimelineLiveTimer.interval == 1)
    }
}
#endif
