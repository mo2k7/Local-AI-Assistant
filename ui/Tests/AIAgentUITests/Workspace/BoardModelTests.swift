import Testing
@testable import AIAgentApp

@Suite("Board model")
struct BoardModelTests {
    private func run(_ id: String, _ state: String, ws: String = "general", start: Int = 0, end: Int? = nil) -> BoardRunInfo {
        BoardRunInfo(id: id, workspaceID: ws, state: state, startedMs: start, endedMs: end)
    }

    @Test func mapsEveryWireState() {
        #expect(BoardColumn.column(forWireState: "queued") == .queued)
        #expect(BoardColumn.column(forWireState: "working") == .working)
        #expect(BoardColumn.column(forWireState: "paused") == .working)
        #expect(BoardColumn.column(forWireState: "needs_you") == .needsYou)
        #expect(BoardColumn.column(forWireState: "done") == .done)
        #expect(BoardColumn.column(forWireState: "failed") == .done)
        #expect(BoardColumn.column(forWireState: "stopped") == .done)
        #expect(BoardColumn.allCases.map(\.title) == ["Queued", "Working", "Needs You", "Done"])
    }

    @Test func unknownWireStateFallsIntoWorking() {
        #expect(BoardColumn.column(forWireState: "rebooting") == .working)
    }

    @Test func filtersToWorkspace() {
        let columns = BoardModel.columns([run("a", "working"), run("b", "working", ws: "ledger")], workspaceID: "ledger")
        #expect(columns[.working] == ["b"])
        #expect(columns[.queued] == [])
    }

    @Test func ordersLiveByStartAndDoneNewestFirst() {
        let columns = BoardModel.columns([
            run("w2", "working", start: 20), run("w1", "working", start: 10),
            run("n1", "needs_you", start: 5), run("q1", "queued", start: 30),
            run("d1", "done", start: 1, end: 100), run("d2", "failed", start: 2, end: 300),
            run("d3", "stopped", start: 3, end: 200),
        ], workspaceID: "general")
        #expect(columns[.working] == ["w1", "w2"])
        #expect(columns[.needsYou] == ["n1"])
        #expect(columns[.queued] == ["q1"])
        #expect(columns[.done] == ["d2", "d3", "d1"])
    }

    @Test func doneStaysForever() {
        let old = (0..<100).map { run("d\($0)", "done", start: $0, end: $0 + 1) }
        let columns = BoardModel.columns(old, workspaceID: "general")
        #expect(columns[.done]?.count == 100)
    }
}
