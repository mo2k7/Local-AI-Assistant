import Testing
@testable import AIAgentApp

@MainActor
private func snapshot(_ id: RunID, ws: String = "general", state: RunState = .working, started: Int,
                      tokens: Int = 0, seq: Int = 0) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: id, workspaceID: ws), state: state, step: "Working",
                startedMs: started, tokens: tokens, costUSD: 0, filesTouched: 0, approvalsWaiting: 0, lastSeq: seq)
}

@MainActor
private func settle() async {
    for _ in 0..<5 { await Task.yield() }
}

@Suite("Board index")
@MainActor
struct BoardIndexTests {
    @Test func columnsFromStore() {
        let store = RunStore()
        store.upsert(snapshot("a", started: 1))
        store.upsert(snapshot("b", state: .needsYou, started: 2))
        store.upsert(snapshot("c", ws: "ledger", started: 3))
        let index = BoardIndex(store: store)
        #expect(index.columns(for: "general")[.working] == ["a"])
        #expect(index.columns(for: "general")[.needsYou] == ["b"])
        #expect(index.columns(for: "ledger")[.working] == ["c"])
    }

    @Test func stateMoveUpdatesColumnsAfterObservation() async {
        let store = RunStore()
        store.upsert(snapshot("a", started: 1))
        let index = BoardIndex(store: store)
        store.apply(state: 1, snapshot: snapshot("a", state: .done, started: 1, seq: 1))
        await settle()
        #expect(index.columns(for: "general")[.done] == ["a"])
        #expect(index.columns(for: "general")[.working] == [])
    }

    @Test func selectedCardLocationTracksMovesAndStaysInItsWorkspace() async {
        let store = RunStore()
        store.upsert(snapshot("a", ws: "ledger", started: 1))
        let index = BoardIndex(store: store)
        #expect(index.location(of: nil, in: "ledger") == nil)
        #expect(index.location(of: "a", in: "general") == nil)
        #expect(index.location(of: "a", in: "ledger") == .init(id: "a", column: .working))
        store.apply(state: 1, snapshot: snapshot("a", ws: "ledger", state: .done, started: 1, seq: 1))
        await settle()
        #expect(index.location(of: "a", in: "ledger") == .init(id: "a", column: .done))
        store.remove("a")
        await settle()
        #expect(index.location(of: "a", in: "ledger") == nil)
    }

    @Test func tokenOnlyUpdateKeepsColumnsUnchanged() async {
        let store = RunStore()
        store.upsert(snapshot("a", started: 1))
        let index = BoardIndex(store: store)
        let before = index.revision
        for seq in 1...20 {
            store.apply(state: seq, snapshot: snapshot("a", started: 1, tokens: seq * 10, seq: seq))
            await settle()
        }
        #expect(index.revision == before)
    }

    @Test func newRunAppearsAfterObservation() async {
        let store = RunStore()
        let index = BoardIndex(store: store)
        store.upsert(snapshot("z", state: .queued, started: 5))
        await settle()
        #expect(index.columns(for: "general")[.queued] == ["z"])
    }

    @Test func liveIDsInAdmissionOrder() {
        let store = RunStore()
        store.upsert(snapshot("b", started: 2))
        store.upsert(snapshot("a", started: 1))
        store.upsert(snapshot("d", state: .done, started: 0))
        let index = BoardIndex(store: store)
        #expect(index.liveIDs == ["a", "b"])
        #expect(index.allIDs == ["d", "a", "b"])
    }

    @Test func removedRunLeavesColumns() async {
        let store = RunStore()
        store.upsert(snapshot("a", started: 1))
        let index = BoardIndex(store: store)
        store.remove("a")
        await settle()
        #expect(index.columns(for: "general")[.working] == [])
    }
}
