import Foundation
import Testing
@testable import AIAgentApp

/// An approval card (a pending tool call) for a run the store doesn't know yet — a worker,
/// a background run, a run started before the board opened — waits for that run's first
/// snapshot instead of being dropped. Events need no buffer: `run.subscribe` replays them.
private func runID(_ n: Int) -> RunID { "run-" + String(format: "%032x", n) }

private func card(_ approvalID: String) -> ToolCall {
    ToolCall(name: "shell", arguments: [
        "approval_id": .string(approvalID), "title": .string("Run a command"),
        "detail": .string("make test"), "risk": .string("medium"),
        "reasons": .array([]), "offers_always": .bool(false), "requires_owner_auth": .bool(false),
    ], status: .pending)
}

private func snapshot(_ id: RunID, _ state: RunState = .needsYou) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: "Run the tests"), state: state, step: "Waiting for you",
                startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 1)
}

@MainActor
@Suite struct RunStoreEarlyCardsTests {
    @Test func aCardForAnUnknownRunShowsWhenTheRunArrives() throws {
        let store = RunStore()
        #expect(store.receiveApproval(card("approval-1"), requestID: runID(1)))
        #expect(store.entry(runID(1)) == nil)
        store.upsert(snapshot(runID(1)))
        #expect(try #require(store.entry(runID(1))).approvalCards.map(\.approvalId) == ["approval-1"])
    }

    @Test func aResumedAttemptsCardWaitsForItsRun() throws {
        let store = RunStore()
        _ = store.receiveApproval(card("approval-2"), requestID: runID(2) + ".2")
        store.apply(state: 4, snapshot: snapshot(runID(2)))  // a run.state note creates it too
        #expect(try #require(store.entry(runID(2))).approvalCards.map(\.approvalId) == ["approval-2"])
    }

    @Test func aRunThatAlreadyEndedDropsItsWaitingCards() throws {
        let store = RunStore()
        _ = store.receiveApproval(card("approval-3"), requestID: runID(3))
        store.upsert(snapshot(runID(3), .stopped))
        #expect(try #require(store.entry(runID(3))).approvalCards.isEmpty)
    }

    @Test func theWaitIsBounded() throws {
        let store = RunStore()
        for n in 0...RunStore.maxWaitingRuns {  // one more run than the limit: the oldest goes
            _ = store.receiveApproval(card("approval-\(n)"), requestID: runID(100 + n))
        }
        for n in 0..<(RunStore.maxWaitingCardsPerRun + 5) {
            _ = store.receiveApproval(card("approval-extra-\(n)"), requestID: runID(999))
        }
        store.upsert(snapshot(runID(100)))
        store.upsert(snapshot(runID(100 + RunStore.maxWaitingRuns)))
        store.upsert(snapshot(runID(999)))
        #expect(try #require(store.entry(runID(100))).approvalCards.isEmpty)
        #expect(try #require(store.entry(runID(100 + RunStore.maxWaitingRuns))).approvalCards.count == 1)
        let kept = try #require(store.entry(runID(999))).approvalCards.map(\.approvalId)
        #expect(kept.count == RunStore.maxWaitingCardsPerRun, "\(kept)")
    }
}
