#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 3, item 3: the agents a lead started sit under it in Mission Control (docs/mission-
// protocol.md §4.2, §10), and a best-of-N group exports as one report (`bestof.report`).

private func rid(_ digit: Character) -> RunID { "run-" + String(repeating: digit, count: 32) }

private let lead = rid("1"), childA = rid("2"), childB = rid("3"), plain = rid("4")
private let chatA = rid("5"), chatB = rid("6"), orphan = rid("7"), otherChat = rid("8")
private let gone = rid("9")

@MainActor
private func snap(_ id: RunID, _ state: RunState, parent: RunID? = nil, leadSession: String? = nil,
                  started: Int = 1, tokens: Int = 100) -> RunSnapshot {
    var spec = RunSpec(task: "Task \(id.suffix(1))", workspaceID: "general")
    spec.parent = parent
    spec.leadSession = leadSession
    return RunSnapshot(id: id, spec: spec, state: state, step: "Working", startedMs: started, tokens: tokens,
                       costUSD: 0.01, filesTouched: 0, approvalsWaiting: 0)
}

@MainActor
private final class ReportTransport: MissionTransport {
    var calls: [(method: String, params: [String: Any])] = []
    var reply = ##"{"title": "Fix it", "filename": "Best-of-N report - Fix it.md", "markdown": "# Fix it"}"##

    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params.mapValues(\.value)))
        return reply
    }
}

private final class NestingAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@Suite("Agents under their lead in Mission Control")
@MainActor
struct MissionNestingTests {
    @Test func theSnapshotFixtureCarriesLeadFields() throws {
        let snap = try JSONDecoder().decode(MissionSnapshot.self, from: missionFixture("mission_snapshot"))
        let live = try #require(snap.live.first)
        #expect(live.leadSession == "chat-session-7" && live.parent == nil)
        #expect(try #require(snap.ended.first).leadSession == nil)
    }

    @Test func leadOfASpec() {
        var spec = RunSpec(task: "x")
        #expect(MissionLead.of(spec) == nil)
        spec.parent = lead
        #expect(MissionLead.of(spec) == .run(lead))
        spec.parent = nil
        spec.leadSession = "chat-1"
        #expect(MissionLead.of(spec) == .chat("chat-1"))
    }

    @Test func agentsFollowTheirLeadRunInTheirOwnOrder() {
        // Mission order puts Needs You first, so child B comes before its lead.
        let order = [childB, plain, lead, childA]
        let rows = MissionNesting.rows(order: order, leads: [childA: .run(lead), childB: .run(lead)])
        #expect(rows == [.run(plain, nested: false), .run(lead, nested: false),
                         .run(childB, nested: true), .run(childA, nested: true)])
    }

    @Test func aChatsAgentsShareOneHeaderWhereTheFirstOneWas() {
        let order = [plain, chatA, otherChat, chatB]
        let rows = MissionNesting.rows(order: order, leads: [chatA: .chat("s1"), chatB: .chat("s1"),
                                                             otherChat: .chat("s2")])
        #expect(rows == [.run(plain, nested: false),
                         .chatAgents(session: "s1", count: 2), .run(chatA, nested: true), .run(chatB, nested: true),
                         .chatAgents(session: "s2", count: 1), .run(otherChat, nested: true)])
    }

    @Test func anAgentWhoseLeadIsGoneStandsAlone() {
        let rows = MissionNesting.rows(order: [orphan, plain], leads: [orphan: .run(gone)])
        #expect(rows == [.run(orphan, nested: false), .run(plain, nested: false)])
    }

    @Test func boardIndexPublishesLeadsAndIgnoresStreamingTokens() {
        let store = RunStore()
        store.upsert(snap(lead, .working, started: 1))
        store.upsert(snap(childA, .working, parent: lead, started: 2))
        store.upsert(snap(chatA, .done, leadSession: "s1", started: 3))
        let index = BoardIndex(store: store)
        #expect(index.missionLeads == [childA: .run(lead), chatA: .chat("s1")])
        let rows = MissionNesting.rows(order: index.missionOrder, leads: index.missionLeads)
        #expect(rows.contains(.run(childA, nested: true)))
        #expect(rows.contains(.chatAgents(session: "s1", count: 1)))
        let revision = index.revision
        store.upsert(snap(childA, .working, parent: lead, started: 2, tokens: 5_000))
        index.rebuild()
        #expect(index.revision == revision)
        #expect(index.missionLeads == [childA: .run(lead), chatA: .chat("s1")])
    }

    @Test func missionControlRendersNestedAgentsAndGroupExport() throws {
        let store = RunStore()
        store.upsert(snap(lead, .working, started: 1))
        store.upsert(snap(childA, .needsYou, parent: lead, started: 2))
        store.upsert(snap(chatA, .working, leadSession: "s1", started: 3))
        let index = BoardIndex(store: store)
        let totals = MissionTotalsModel()
        totals.refresh(store: store)
        let navigation = WorkspaceNavigation(steering: SteeringController(sender: PreviewSteerSender()))
        let group = try JSONDecoder().decode(BestOfGroup.self, from: missionFixture("best_of_group"))
        var exported: [String] = []
        let view = MissionControlView(index: index, store: store, totals: totals,
                                      spend: SpendInfo(spentUSD: 0.4, limitUSD: nil, blocked: false),
                                      workspaceName: { $0 }, navigation: navigation, onStop: { _ in },
                                      bestOfGroups: [group],
                                      bestOfActions: BestOfActions(onExport: { group, pdf in exported.append("\(group.groupID) \(pdf)") }))
        let shots = WorkspaceRender.allModes(view.frame(width: 900, height: 600), name: "mission-nested")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
        BestOfActions(onExport: { group, pdf in exported.append("\(group.groupID) \(pdf)") }).onExport(group, true)
        #expect(exported == ["\(group.groupID) true"])
    }

    @Test func groupReportFailureSaysSoAndNoBackendIsQuiet() async {
        func env(_ mission: MissionClient?) -> WorkspaceEnvironment {
            WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(),
                                 workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(),
                                                            auth: NestingAllowAuth()),
                                 grantFolder: { _ in }, mission: mission)
        }
        let transport = ReportTransport()
        transport.reply = "not json"
        let failing = env(MissionClient(transport: transport, ownerAuth: {}))
        #expect(await failing.groupReport("bestof-00112233445566778899aabbccddeeff") == nil)
        #expect(failing.toast == "The report isn't available for this group.")
        let none = env(nil)
        #expect(await none.groupReport("bestof-00112233445566778899aabbccddeeff") == nil)
        #expect(none.toast == nil)
    }

    @Test func groupReportAsksForTheWholeGroup() async throws {
        let transport = ReportTransport()
        let client = MissionClient(transport: transport, ownerAuth: {})
        let document = try await client.bestOfReport("bestof-00112233445566778899aabbccddeeff")
        #expect(transport.calls.map(\.method) == ["bestof.report"])
        #expect(transport.calls[0].params["group_id"] as? String == "bestof-00112233445566778899aabbccddeeff")
        #expect(document.filename == "Best-of-N report - Fix it.md" && document.markdown == "# Fix it")
    }
}
#endif
