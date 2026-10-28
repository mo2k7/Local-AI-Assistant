#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 3: the owner controls a chat's helpers from the chat (docs/mission-protocol.md §10):
// Stop (asks first), Steer at the next step, Pause / Continue on each helper card; a helper that
// looks stuck says so; the collect step offers Stop All Helpers and Continue Without the Rest;
// the lead chat's Stop asks to stop its helpers too.

private let child1 = "run-" + String(repeating: "1", count: 32)
private let child2 = "run-" + String(repeating: "2", count: 32)

@MainActor
private func snap(_ id: String, _ state: RunState, steps: Int = 3, startedMs: Int = 1) -> RunSnapshot {
    var snapshot = RunSnapshot(id: id, spec: RunSpec(task: "Find the biggest CSV", workspaceID: "general"),
                               state: state, step: "Refining plan", startedMs: startedMs, tokens: 900,
                               costUSD: 0.09, filesTouched: 0, approvalsWaiting: 0)
    snapshot.stepIndex = steps - 1
    return snapshot
}

@MainActor
private final class RecordingTransport: MissionTransport {
    var calls: [(method: String, params: [String: Any])] = []
    var reply = #"{"stopped":1}"#
    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params.mapValues(\.value)))
        return reply
    }
}

@Suite("Helper controls in the chat")
@MainActor
struct HelperControlTests {
    @Test func eachStateOffersItsControls() {
        #expect(HelperControls.available(.working) == [.steer, .pause, .stop])
        #expect(HelperControls.available(.paused) == [.steer, .resume, .stop])
        #expect(HelperControls.available(.needsYou) == [.steer, .stop])
        #expect(HelperControls.available(.queued) == [.stop])
        #expect(HelperControls.available(.done).isEmpty)
        #expect(HelperControls.available(.stopped).isEmpty)
        #expect(HelperControls.available(nil).isEmpty)
    }

    @Test func aHelperLooksStuckAfterManyStepsAndTwoMinutes() {
        let minute = 60_000
        #expect(HelperControls.looksStuck(snap(child1, .working, steps: 19), nowMs: 1 + 6 * minute)
                == "Looks stuck: 19 steps, no new results")
        #expect(HelperControls.looksStuck(snap(child1, .working, steps: 14), nowMs: 1 + 6 * minute) == nil)
        #expect(HelperControls.looksStuck(snap(child1, .working, steps: 30), nowMs: 1 + minute) == nil)
        #expect(HelperControls.looksStuck(snap(child1, .done, steps: 30), nowMs: 1 + 6 * minute) == nil)
    }

    @Test func theLeadsStopAsksAboutItsLiveHelpers() {
        let store = RunStore()
        store.upsert(snap(child1, .working))
        store.upsert(snap(child2, .done))
        func started(_ id: String) -> ToolCall {
            ToolCall(name: "delegate", arguments: ["task": .string("x"), "run_id": .string(id)], status: .success)
        }
        let unknown = "run-" + String(repeating: "3", count: 32)
        let calls = [started(child1), started(child2), started(unknown),
                     ToolCall(name: "files", arguments: [:], status: .success)]
        // Live, or not on the board yet (never leave one running unasked); a finished one isn't.
        #expect(HelperControls.liveHelpers(in: calls, store: store) == [child1, unknown])
        #expect(HelperControls.stopChatTitle(3) == "Also stop its 3 helpers?")
        #expect(HelperControls.stopChatTitle(1) == "Also stop its helper?")
    }

    /// The lead chat's Stop is instant and one click: the chat stops at once, with or without
    /// helpers. Only when helpers are still going does a question follow, and it decides them
    /// alone: Stop Helpers (the default; stopped with the chat, audited) or Keep Them Running.
    @Test func theLeadsStopIsInstantAndOnlyTheHelpersWait() async {
        var stopped: [([String], Bool)] = []
        var cancelled = 0
        let gate = ChatHelperStop(stopHelpers: { stopped.append(($0, $1)) }, cancelChat: { cancelled += 1 })
        await gate.request(helpers: [])
        #expect(cancelled == 1 && gate.pending == nil)                       // no question at all
        await gate.request(helpers: [child1, child2])
        #expect(cancelled == 2 && gate.pending == [child1, child2] && stopped.isEmpty)
        #expect(gate.title == "Also stop its 2 helpers?")
        await gate.stopHelpers()
        #expect(stopped.count == 1 && stopped[0].0 == [child1, child2] && stopped[0].1)
        #expect(cancelled == 2 && gate.pending == nil)                       // the chat isn't stopped twice
        await gate.request(helpers: [child1])
        gate.keepRunning()
        #expect(stopped.count == 1 && cancelled == 3 && gate.pending == nil)
    }

    @Test func theClientStopsAndContinuesHelpers() async throws {
        let transport = RecordingTransport()
        let client = MissionClient(transport: transport, ownerAuth: {})
        #expect(try await client.helpersStop([child1], withChat: true) == 1)
        #expect(transport.calls[0].method == "mission.helpers_stop")
        #expect(transport.calls[0].params["ids"] as? [String] == [child1])
        #expect(transport.calls[0].params["with_chat"] as? Bool == true)
        _ = try await client.helpersContinue([child1, child2])
        #expect(transport.calls[1].method == "mission.helpers_continue")
        #expect(transport.calls[1].params["ids"] as? [String] == [child1, child2])
    }

    @Test func steeringAHelperLandsAtItsNextStep() async {
        let client = PreviewRunsClient()
        let env = WorkspaceEnvironment(store: RunStore(), client: client,
                                       workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(),
                                                                  auth: HelperAllowAuth()),
                                       grantFolder: { _ in })
        #expect(await env.steerHelper(child1, text: "Use only the newest file"))
        #expect(client.steers.last?.runID == child1)
        #expect(client.steers.last?.how == .nextStep)
        #expect(!(await env.steerHelper(child1, text: "   ")))   // nothing to say, nothing sent
    }

    @Test func helperCardsRenderWithControlsAndAStuckLine() throws {
        let store = RunStore()
        store.upsert(snap(child1, .working, steps: 19))
        let view = VStack(spacing: 8) {
            DelegatedAgentRow(runID: child1, budgetUSD: 0.5, controls: true)
            DelegatedAgentRow(runID: child2, controls: true)
        }
        .environment(\.delegatedAgentStore, store)
        .padding(16)
        .frame(width: 560)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
            renderer.scale = 1
            #expect(renderer.nsImage != nil)
        }
    }
}

@MainActor
private final class HelperAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}
#endif
