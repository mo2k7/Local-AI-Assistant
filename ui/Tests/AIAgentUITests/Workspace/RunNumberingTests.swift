import Testing
@testable import AIAgentApp

@Suite("Run numbering")
struct RunNumberingTests {
    @Test func assignsLowestFreeInAdmissionOrder() {
        var numbering = RunNumbering()
        numbering.reconcile(live: ["a", "b", "c"])
        #expect(numbering.number(for: "a") == 1)
        #expect(numbering.number(for: "b") == 2)
        #expect(numbering.number(for: "c") == 3)
    }

    @Test func numberSurvivesReorderAndColumnMoves() {
        var numbering = RunNumbering()
        numbering.reconcile(live: ["a", "b", "c"])
        numbering.reconcile(live: ["c", "a", "b"])
        #expect(numbering.number(for: "a") == 1)
        #expect(numbering.number(for: "c") == 3)
    }

    @Test func doneReleasesNumberAndNextLiveTakesLowest() {
        var numbering = RunNumbering()
        numbering.reconcile(live: ["a", "b", "c"])
        numbering.reconcile(live: ["b", "c", "d"])
        #expect(numbering.number(for: "a") == nil)
        #expect(numbering.number(for: "d") == 1)
        #expect(numbering.number(for: "b") == 2)
    }

    @Test func tenthLiveRunHasNoNumberUntilOneFrees() {
        var numbering = RunNumbering()
        let ids = (1...10).map { "r\($0)" }
        numbering.reconcile(live: ids)
        #expect(numbering.number(for: "r9") == 9)
        #expect(numbering.number(for: "r10") == nil)
        numbering.reconcile(live: ids.filter { $0 != "r4" })
        #expect(numbering.number(for: "r10") == 4)
        let all = ids.compactMap { numbering.number(for: $0) }
        #expect(Set(all).count == all.count)
    }

    @Test func lookupByNumber() {
        var numbering = RunNumbering()
        numbering.reconcile(live: ["a", "b"])
        #expect(numbering.run(forNumber: 2) == "b")
        #expect(numbering.run(forNumber: 7) == nil)
        #expect(numbering.run(forNumber: 0) == nil)
    }
}
