#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
private final class AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private func snap(_ id: String, _ state: RunState, ws: String = "general", task: String = "Task", started: Int = 1) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: task, workspaceID: ws), state: state, step: "", startedMs: started,
                tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
}

@MainActor
private func environment(store: RunStore = RunStore(), client: PreviewRunsClient = PreviewRunsClient(),
                         grant: @escaping @MainActor (String) async throws -> Void = { _ in }) -> WorkspaceEnvironment {
    WorkspaceEnvironment(store: store, client: client,
                         workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth()),
                         grantFolder: grant, mission: nil)
}

@Suite("Workspace environment")
@MainActor
struct WorkspaceEnvironmentTests {
    struct Boom: Error {}

    @Test func probeTrueOnSuccessFalseOnFailure() async {
        let ok = RunsAvailability()
        await ok.probe { }
        #expect(ok.isAvailable && ok.hasProbed)
        let bad = RunsAvailability()
        await bad.probe { throw Boom() }
        #expect(!bad.isAvailable && bad.hasProbed)
    }

    @Test func loadUpsertsAndSubscribesLiveRuns() async {
        let client = PreviewRunsClient()
        client.listed = [snap("w1", .working), snap("d1", .done)]
        let env = environment(client: client)
        await env.connect()
        #expect(env.availability.isAvailable)
        #expect(env.store.entry("w1") != nil && env.store.entry("d1") != nil)
        #expect(client.subscribed == ["w1"])
    }

    @Test func syncPicksUpRunsStartedElsewhereAndSubscribesEachOnce() async {
        let client = PreviewRunsClient()
        client.listed = [snap("w1", .working)]
        let env = environment(client: client)
        await env.connect()
        client.listed = [snap("w1", .working), snap("bg1", .working, started: 9), snap("d9", .done)]
        await env.sync()
        await env.sync()
        #expect(env.store.entry("bg1") != nil)
        #expect(client.subscribed == ["w1", "bg1"])
    }

    @Test func boardAndMissionSelectionsReplayTheFinishedTimelineOnce() async {
        let client = PreviewRunsClient()
        let store = RunStore()
        var ended = snap("done", .done)
        ended.lastSeq = 3
        client.listed = [ended]
        client.snapshots[ended.id] = ended
        let env = environment(store: store, client: client)
        await env.connect()
        #expect(client.subscribed.isEmpty)

        var cursors: [Int] = []
        client.onSubscribe = { id, from in
            cursors.append(from)
            await Task.yield()
            store.apply(event: AgentRunEvent(id: id, seq: 3, kind: .finished, payload: [:], atMs: 10))
        }
        let info = RunPresentation.targetInfo(ended)
        env.navigation.selectRun(ended.id, workspaceID: "general", info: info)
        env.navigation.destination = .mission
        env.navigation.selectRun(ended.id, workspaceID: "general", info: info)
        let deadline = ContinuousClock.now + .seconds(3)
        while store.entry(ended.id)?.events.isEmpty == true && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(store.entry(ended.id)?.events.map(\.kind) == [.finished])
        env.openRun(ended.id)
        await env.sync()
        #expect(cursors == [0])
    }

    @Test func failedLiveSubscriptionRetriesAndReconnectResumesAtLastDeliveredEvent() async {
        let client = PreviewRunsClient()
        let store = RunStore()
        let live = snap("working", .working)
        client.listed = [live]
        client.snapshots[live.id] = live
        var cursors: [Int] = []
        client.onSubscribe = { id, from in
            cursors.append(from)
            if cursors.count == 1 { throw Boom() }
            store.apply(event: AgentRunEvent(id: id, seq: 2, kind: .status, payload: [:], atMs: 10))
        }
        let env = environment(store: store, client: client)
        await env.connect()
        await env.sync()
        env.commandNumber(1)
        await env.sync()
        await env.connect()
        #expect(cursors == [0, 0, 2])
    }

    @Test func selectedRunMissedWhileDisconnectedReplaysItsRemainingTerminalEvents() async {
        let client = PreviewRunsClient()
        let store = RunStore()
        let live = snap("working", .working)
        client.listed = [live]
        client.snapshots[live.id] = live
        let env = environment(store: store, client: client)
        await env.connect()
        env.commandNumber(1)
        store.apply(event: AgentRunEvent(id: live.id, seq: 2, kind: .status, payload: [:], atMs: 10))
        var ended = live
        ended.state = .done
        ended.lastSeq = 5
        client.listed = [ended]
        client.snapshots[live.id] = ended
        var cursors: [Int] = []
        client.onSubscribe = { id, from in
            cursors.append(from)
            store.apply(event: AgentRunEvent(id: id, seq: 5, kind: .finished, payload: [:], atMs: 20))
        }
        await env.connect()
        #expect(cursors == [2])
        #expect(store.entry(live.id)?.events.map(\.kind) == [.status, .finished])
    }

    @Test func stopAnswerRewindCallTheClient() async {
        let client = PreviewRunsClient()
        let env = environment(client: client)
        await env.stop("r1")
        await env.answer("r1", questionID: "q-1", choice: "Continue")
        await env.rewind("r1", checkpoint: "ckpt-2")
        #expect(client.stopped == ["r1"])
        #expect(client.answers == ["q-1: Continue"])
        #expect(client.rewound == ["ckpt-2"])
    }

    @Test func legacyConfirmGoesThroughConfirmRunApproval() async {
        let client = PreviewRunsClient()
        let env = environment(client: client)
        await env.confirm(approvalID: "approval-7", approved: false)
        #expect(client.answers == ["approval-7: denied"])
    }

    @Test func retryStartsTheSameTaskWithRetryOf() async {
        let store = RunStore()
        store.upsert(snap("r9", .failed, ws: "ledger-app", task: "Update dependencies"))
        let client = PreviewRunsClient()
        let env = environment(store: store, client: client)
        await env.retry("r9")
        #expect(client.started.last?.retryOf == "r9")
        #expect(client.started.last?.task == "Update dependencies")
        #expect(client.started.last?.workspaceID == "ledger-app")
    }

    @Test func newRunUsesTheCurrentWorkspace() async {
        let client = PreviewRunsClient()
        let env = environment(client: client)
        env.navigation.destination = .board("thesis")
        await env.startNewRun(NewRunDraft(task: "Summarize chapter 2"))
        #expect(client.started.last?.workspaceID == "thesis")
        #expect(!env.isNewRunSheetPresented)
    }

    @Test func openRunSelectsAndJumpsToItsBoard() {
        let store = RunStore()
        store.upsert(snap("r1", .working, ws: "ledger-app"))
        let env = environment(store: store)
        env.navigation.destination = .inbox
        env.openRun("r1")
        #expect(env.navigation.destination == .board("ledger-app"))
        #expect(env.navigation.selectedRunID == "r1")
    }

    @Test func reconcileNumbersLiveRunsAndFillsTheInbox() {
        let env = environment(store: RunFixtures.demoStore())
        env.reconcile()
        #expect(env.navigation.numbering.number(for: "run-demo-1") == 1)
        #expect(env.inbox.groups.contains { $0.kind == .result })
        #expect(env.inbox.badgeCount >= 1)
    }

    @Test func reconcileRefreshesTheTargetWhenItsRunEnds() {
        let store = RunStore()
        store.upsert(snap("r1", .working))
        let env = environment(store: store)
        env.navigation.selectRun("r1", workspaceID: "general", info: RunPresentation.targetInfo(store.entry("r1")!.snapshot))
        var ended = snap("r1", .done)
        ended.lastSeq = 5
        store.upsert(ended)
        env.reconcile()
        #expect(env.steering.target?.isLive == false)
    }

    @Test func addWorkspaceGrantsTheFolderFirst() async {
        var granted: [String] = []
        let env = environment(grant: { granted.append($0) })
        let workspace = await env.addWorkspace(folder: "/Users/x/Ledger App")
        #expect(granted == ["/Users/x/Ledger App"])
        #expect(workspace?.id == "ledger-app")
        #expect(env.navigation.destination == .board("ledger-app"))
    }

    @Test func failedGrantAddsNothing() async {
        let env = environment(grant: { _ in throw Boom() })
        let workspace = await env.addWorkspace(folder: "/Users/x/Secret")
        #expect(workspace == nil)
        #expect(env.workspaces.workspaces.count == 1)
        #expect(env.toast == "Couldn't add that folder. Nothing changed.")
    }

    @Test func rootRenders() throws {
        let env = environment(store: RunFixtures.demoStore())
        env.navigation.destination = .board("ledger-app")
        env.reconcile()
        env.navigation.selectRun("run-demo-1", workspaceID: "ledger-app",
                                 info: RunPresentation.targetInfo(env.store.entry("run-demo-1")!.snapshot))
        let shots = WorkspaceRender.allModes(WorkspaceRootView(env: env).frame(width: 1512, height: 860), name: "root")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
