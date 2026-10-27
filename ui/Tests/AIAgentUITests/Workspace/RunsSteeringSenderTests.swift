import Testing
@testable import AIAgentApp

@Suite("Runs steering sender")
@MainActor
struct RunsSteeringSenderTests {
    private func setup() -> (PreviewRunsClient, RunStore, RunsSteeringSender) {
        let client = PreviewRunsClient()
        let store = RunStore()
        store.upsert(RunSnapshot(id: "run-1", spec: RunSpec(task: "Compare prices", workspaceID: "ledger"),
                                 state: .done, step: "Finished", startedMs: 1, tokens: 0, costUSD: 0,
                                 filesTouched: 0, approvalsWaiting: 0))
        let sender = RunsSteeringSender(client: client, store: store, currentWorkspace: { "thesis" })
        return (client, store, sender)
    }

    @Test func steerMapsHowAndReturnsID() async throws {
        let (client, _, sender) = setup()
        let id = try await sender.steer(runID: "run-1", text: "Use B&H", how: "queue")
        #expect(client.steers.first?.how == .queue)
        #expect(client.steers.first?.text == "Use B&H")
        #expect(id == "steer-1")
    }

    @Test func unknownHowIsRefused() async {
        let (client, _, sender) = setup()
        await #expect(throws: RunsSteeringSender.Failure.self) {
            _ = try await sender.steer(runID: "run-1", text: "x", how: "sideways")
        }
        #expect(client.steers.isEmpty)
    }

    @Test func followUpContinuesInSameWorkspace() async throws {
        let (client, store, sender) = setup()
        let newID = try await sender.startFollowUp(of: "run-1", task: "Also check refurbished")
        let spec = try #require(client.started.first)
        #expect(spec.continues == "run-1")
        #expect(spec.workspaceID == "ledger")
        #expect(spec.task == "Also check refurbished")
        #expect(store.entry(newID) != nil)
    }

    @Test func startRunUsesCurrentWorkspace() async throws {
        let (client, _, sender) = setup()
        _ = try await sender.startRun(task: "Summarize notes")
        #expect(client.started.first?.workspaceID == "thesis")
        #expect(client.started.first?.continues == nil)
    }

    @Test func pinCallsPinRule() async throws {
        let (client, _, sender) = setup()
        let rule = try await sender.pin(runID: "run-1", rule: "Don't touch tests")
        #expect(client.pins == ["run-1: Don't touch tests"])
        #expect(rule == "rule-1")
    }
}
