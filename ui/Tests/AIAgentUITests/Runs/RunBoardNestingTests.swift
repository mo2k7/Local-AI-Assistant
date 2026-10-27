import Foundation
import Testing
@testable import AIAgentApp

/// Lead + workers (Session 3): a delegated run sits under its lead on the board.
private func run(_ id: RunID, _ task: String, state: RunState = .working, started: Int,
                 parent: RunID? = nil, leadSession: String? = nil) -> RunSnapshot {
    var spec = RunSpec(task: task)
    spec.parent = parent
    spec.leadSession = leadSession
    return RunSnapshot(id: id, spec: spec, state: state, step: "Working", startedMs: started, tokens: 0,
                       costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
}

@Suite struct RunBoardNestingTests {
    private func layout(_ groups: [RunBoardGroup]) -> [String] {
        groups.flatMap { group in
            (group.header.map { ["# " + $0] } ?? [])
                + group.cards.map { ($0.isNested ? "  " : "") + $0.run.id + ($0.from.map { " (" + $0 + ")" } ?? "") }
        }
    }

    @Test func workersSitUnderTheirLeadInTheSameColumn() {
        let runs = [run("lead", "Compare laptops", started: 1),
                    run("other", "Tidy Downloads", started: 2),
                    run("w1", "Prices at shop A", started: 3, parent: "lead"),
                    run("w2", "Prices at shop B", started: 4, parent: "lead")]
        let working = RunListModel.columns(runs)[.working] ?? []
        #expect(layout(RunListModel.groups(working, all: runs)) == ["lead", "  w1", "  w2", "other"])
    }

    @Test func aWorkerInAnotherColumnSaysWhichTaskItCameFrom() {
        let runs = [run("lead", "Compare laptop prices across four shops", started: 1),
                    run("w1", "Prices at shop A", state: .done, started: 2, parent: "lead"),
                    run("w2", "Prices at shop B", state: .done, started: 3, parent: "gone")]
        let done = RunListModel.columns(runs)[.done] ?? []
        #expect(layout(RunListModel.groups(done, all: runs)).sorted() == [
            "w1 (From \u{201C}Compare laptop prices across four shops\u{201D})",
            "w2 (From a lead task)"])
    }

    @Test func chatDelegatedRunsAreGroupedPerChatAfterTheColumnsOwnRuns() {
        let runs = [run("c1", "Summarise notes", started: 1, leadSession: "chat-a"),
                    run("own", "Tidy Downloads", started: 2),
                    run("c2", "Draft the email", started: 3, leadSession: "chat-b"),
                    run("c3", "Find the receipt", started: 4, leadSession: "chat-a")]
        let groups = RunListModel.groups(RunListModel.columns(runs)[.working] ?? [], all: runs)
        #expect(layout(groups) == ["own", "# From chat", "  c1", "  c3", "# From chat", "  c2"])
        #expect(groups.map(\.id) == ["", "chat:chat-a", "chat:chat-b"])
    }

    @Test func aLongLeadTaskIsShortenedToOneLine() {
        let long = "Compare every laptop under two thousand dollars\nacross the shops I use"
        #expect(RunListModel.fromLabel(leadTask: long)
                == "From \u{201C}Compare every laptop under two thousand…\u{201D}")
        #expect(RunListModel.fromLabel(leadTask: nil) == "From a lead task")
    }

    @Test func leadSessionIsReadButNeverSentOnRunStart() throws {
        let json = #"{"task":"Summarise","workspace_id":"general","mode":"direct","skills":[],"#
            + #""skill_mode":"assistant","budget":{"max_tokens":null,"max_cost_usd":null,"max_seconds":null},"#
            + #""parent":null,"model":null,"deep_think":false,"retry_of":null,"continues":null,"#
            + #""continues_session":null,"lead_session":"chat-a"}"#
        let spec = try JSONDecoder().decode(RunSpec.self, from: Data(json.utf8))
        #expect(spec.leadSession == "chat-a")
        #expect(spec.wireParams()["lead_session"] == nil)
        #expect(RunSpec(task: "x").leadSession == nil)
    }
}
