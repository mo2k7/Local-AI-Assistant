#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
final class FakeMissionTransport: MissionTransport {
    struct Missing: Error {}
    var replies: [String: String] = [:]
    private(set) var calls: [(method: String, params: [String: AnyCodable])] = []

    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params))
        guard let reply = replies[method] else { throw Missing() }
        return reply
    }
}

@MainActor
private final class AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

private func layoutJSON(_ run: String, intent: String, seq: Int, pinned: Bool = false) -> String {
    """
    {"run_id":"\(run)","intent":"\(intent)","panels":[{"id":"\(run).timeline","kind":"timeline","role":"side"},\
    {"id":"\(run).terminal","kind":"terminal","role":"primary"}],"reason":"classified","pinned":\(pinned),\
    "layout_seq":\(seq),"can_undo":true}
    """
}

private let spendJSON = #"{"day":"2026-10-27","spent_usd":1.35,"limit_usd":10,"blocked":false,"estimated":true,"reset":false,"audit":null}"#
private let lowerJSON = #"{"day":"2026-10-27","spent_usd":1.35,"limit_usd":5,"blocked":false,"estimated":true,"reset":false,"audit":null}"#
private let groupJSON = #"""
{"group_id":"bo-1","task":"Find the bug","workspace_id":"general","mode":"plan","state":"running","variants":[{"run_id":"run-a","letter":"A","approach":"direct","model":null,"label":"Direct"},{"run_id":"run-b","letter":"B","approach":"thorough","model":null,"label":"Thorough"}],"chosen_run_id":null,"follow_up_run_id":null,"created_ms":1}
"""#

@MainActor
private func settle() async { for _ in 0..<8 { await Task.yield() } }

@Suite("Mission integration")
@MainActor
struct MissionIntegrationTests {
    @Test func remoteLayoutMapsToSlotsPrimaryFirst() throws {
        let provider = MissionLayoutProvider(client: MissionClient(transport: FakeMissionTransport(), ownerAuth: {}))
        provider.apply(try JSONDecoder().decode(RunLayout.self, from: Data(layoutJSON("r1", intent: "code", seq: 2).utf8)))
        let info = provider.layout(for: "r1")
        #expect(info.intent == "code")
        #expect(info.slots.map(\.id) == ["r1.terminal", "r1.timeline"])
        #expect(info.slots.map(\.isPrimary) == [true, false])
        #expect(info.canUndo)
    }

    @Test func olderLayoutIsIgnored() throws {
        let provider = MissionLayoutProvider(client: MissionClient(transport: FakeMissionTransport(), ownerAuth: {}))
        provider.apply(try JSONDecoder().decode(RunLayout.self, from: Data(layoutJSON("r1", intent: "data", seq: 5).utf8)))
        provider.apply(try JSONDecoder().decode(RunLayout.self, from: Data(layoutJSON("r1", intent: "code", seq: 4).utf8)))
        #expect(provider.layout(for: "r1").intent == "data")
    }

    @Test func localUntilTheEngineAnswersThenAsksOnce() async {
        let transport = FakeMissionTransport()
        transport.replies["layout.get"] = layoutJSON("r1", intent: "research", seq: 1)
        let provider = MissionLayoutProvider(client: MissionClient(transport: transport, ownerAuth: {}))
        provider.observe(runID: "r1", toolNames: ["shell"])
        #expect(provider.layout(for: "r1").intent == "code")
        await settle()
        provider.observe(runID: "r1", toolNames: ["shell", "shell"])
        await settle()
        #expect(provider.layout(for: "r1").intent == "research")
        #expect(transport.calls.filter { $0.method == "layout.get" }.count == 1)
    }

    @Test func pinGoesThroughTheEngine() async {
        let transport = FakeMissionTransport()
        transport.replies["layout.pin"] = layoutJSON("r1", intent: "code", seq: 3, pinned: true)
        let provider = MissionLayoutProvider(client: MissionClient(transport: transport, ownerAuth: {}))
        await provider.perform(.pin, runID: "r1")
        #expect(transport.calls.map(\.method) == ["layout.pin"])
        #expect(provider.layout(for: "r1").pinned)
    }

    @Test func refusedPinFallsBackToTheLocalLayout() async {
        let provider = MissionLayoutProvider(client: MissionClient(transport: FakeMissionTransport(), ownerAuth: {}))
        provider.observe(runID: "r1", toolNames: ["shell"])
        await provider.perform(.pin, runID: "r1")
        #expect(provider.layout(for: "r1").pinned)
    }

    @Test func spendLimitLowersWithoutAuthAndUpdatesTheChip() async {
        let transport = FakeMissionTransport()
        transport.replies["spend.status"] = spendJSON
        transport.replies["spend.set_limit"] = lowerJSON
        var asked = false
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(),
                                       workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth()),
                                       grantFolder: { _ in },
                                       mission: MissionClient(transport: transport, ownerAuth: { asked = true }))
        await env.refreshSpend()
        #expect(env.spend.label == "Today $1.35 of $10.00")
        await env.setSpendLimit(5)
        #expect(!asked)
        #expect(env.spend.limitUSD == 5)
        #expect(transport.calls.last?.method == "spend.set_limit")
    }

    @Test func bestOfStartsThroughTheEngine() async {
        let transport = FakeMissionTransport()
        transport.replies["bestof.start"] = groupJSON
        transport.replies["bestof.list"] = "{\"groups\":[\(groupJSON)]}"
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(),
                                       workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth()),
                                       grantFolder: { _ in }, mission: MissionClient(transport: transport, ownerAuth: {}))
        #expect(env.bestOfAvailable)
        var draft = NewRunDraft(task: "Find the bug")
        draft.bestOf = 2
        draft.mode = .plan
        await env.startNewRun(draft)
        let start = transport.calls.first { $0.method == "bestof.start" }
        #expect(start?.params["n"]?.value as? Int == 2)
        #expect(env.bestOfGroups.first?.groupID == "bo-1")
    }

    @Test func layoutEventsReachTheProvider() {
        var received: [MissionNotification] = []
        MissionEvents.sink = { received.append($0) }
        defer { MissionEvents.sink = nil }
        let payload: [String: Any] = try! JSONSerialization.jsonObject(with: Data(layoutJSON("r9", intent: "code", seq: 1).utf8)) as! [String: Any]
        #expect(MissionEvents.receive(IPCSystemEvent(domain: "run", action: "layout", payload: payload, seq: nil)))
        #expect(!MissionEvents.receive(IPCSystemEvent(domain: "run", action: "state", payload: [:], seq: nil)))
        #expect(received.count == 1)
    }

    @Test func comparisonRenders() throws {
        let comparison = RunComparison(
            a: ComparedRun(runID: "a", task: "Find the bug", state: .done, model: nil, tokens: 1_200, costUSD: 0.02,
                           durationMs: 60_000, filesTouched: 2, approvals: 0, steps: 4, answer: "Use Decimal."),
            b: ComparedRun(runID: "b", task: "Find the bug", state: .done, model: nil, tokens: 2_400, costUSD: 0.04,
                           durationMs: 90_000, filesTouched: 3, approvals: 1, steps: 6, answer: "Round half up."),
            answerDiff: [AnswerDiffLine(op: .removed, text: "Use Decimal."), AnswerDiffLine(op: .added, text: "Round half up.")],
            answerDiffTruncated: false, filesOnlyA: ["a.py"], filesOnlyB: ["b.py"], filesBoth: ["c.py"], filesKnown: true)
        let shots = WorkspaceRender.allModes(RunComparisonView(comparison: comparison, onClose: {}).frame(width: 760, height: 520),
                                             name: "comparison")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
