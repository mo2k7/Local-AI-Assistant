import Testing
@testable import AIAgentApp

@Suite("Mission tally and spend")
struct MissionTallyTests {
    @Test func tallyCountsLiveAndNeedsYou() {
        let tally = MissionTally.of([
            (wireState: "working", tokens: 100, costUSD: 0.10, approvals: 0, files: 2),
            (wireState: "needs_you", tokens: 50, costUSD: 0.05, approvals: 1, files: 0),
            (wireState: "queued", tokens: 0, costUSD: 0, approvals: 0, files: 0),
            (wireState: "done", tokens: 1000, costUSD: 1.00, approvals: 0, files: 4),
        ])
        #expect(tally.live == 3)
        #expect(tally.needsYou == 1)
        #expect(tally.tokens == 1150)
        #expect(abs(tally.costUSD - 1.15) < 0.0001)
        #expect(tally.approvals == 1)
        #expect(tally.files == 6)
    }

    @Test func orderPutsNeedsYouFirst() {
        let order = MissionTally.order([
            (id: "d1", wireState: "done", startedMs: 1), (id: "w1", wireState: "working", startedMs: 5),
            (id: "n1", wireState: "needs_you", startedMs: 9), (id: "q1", wireState: "queued", startedMs: 2),
            (id: "w0", wireState: "working", startedMs: 3), (id: "d2", wireState: "failed", startedMs: 7),
        ])
        #expect(order == ["n1", "w0", "w1", "q1", "d2", "d1"])
    }

    @Test func noLimitLabelAndNeverBlocked() {
        let spend = SpendInfo(spentUSD: 1.35, limitUSD: nil, blocked: false)
        #expect(spend.label == "Today $1.35")
        #expect(!spend.blocked)
    }

    @Test func limitLabel() {
        #expect(SpendInfo(spentUSD: 1.35, limitUSD: 10, blocked: false).label == "Today $1.35 of $10.00")
    }
}
