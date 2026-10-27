import Foundation
import Testing
@testable import AIAgentApp

/// Session 7 (spec §21.2): a run's usage in its inspector (`arch.run_usage`, protocol §5).
@MainActor
private final class FakeRunUsage: RunUsageClient {
    var calls: [(String, [String: AnyCodable])] = []
    var reply = ""
    var failure: Error?

    func runUsageRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params))
        if let failure { throw failure }
        return reply
    }
}

private let wire = #"{"run_id":"run-aaaa","calls":14,"measured_usd":"0.0412","estimated_usd":"0.0031","possibly_charged_calls":1,"unpriced_calls":2,"models":[{"model":"gemini-3.6-flash","calls":12,"usd":"0.0398"},{"model":"gemini-embedding-001","calls":2,"usd":"0.0014"}]}"#

@MainActor
@Suite struct RunUsageTests {
    @Test func itDecodesExactAmountsAndAsksOnlyForItsRun() async throws {
        let client = FakeRunUsage()
        client.reply = wire
        let model = RunUsageModel(client: client)
        await model.load("run-aaaa")
        let usage = try #require(model.usage)
        #expect(client.calls.map(\.0) == ["arch.run_usage"])
        #expect(client.calls.first?.1["run_id"]?.value as? String == "run-aaaa")
        #expect(usage.measuredUSD == Decimal(string: "0.0412"))
        #expect(usage.possiblyCharged == 1 && usage.unpriced == 2 && usage.models.count == 2)
    }

    @Test func anotherRunsReplyAFailureOrAnOldBackendLeaveItHidden() async {
        let client = FakeRunUsage()
        client.reply = wire
        let other = RunUsageModel(client: client)
        await other.load("run-bbbb")                               // the reply is run-aaaa's
        #expect(other.usage == nil)
        client.failure = IPCRequestError.disconnected
        let failed = RunUsageModel(client: client)
        await failed.load("run-aaaa")
        #expect(failed.usage == nil)
        let none = RunUsageModel(client: nil)
        await none.load("run-aaaa")
        #expect(none.usage == nil)
    }

    @Test func theWordsKeepMeasuredEstimatedAndUnknownApart() throws {
        let usage = try JSONDecoder().decode(RunUsage.self, from: Data(wire.utf8))
        #expect(RunUsageCopy.summary(usage) == "14 model calls · $0.0412 measured · about $0.0031 estimated")
        #expect(RunUsageCopy.possiblyCharged(1) == "1 call ended early and may have been charged.")
        #expect(RunUsageCopy.possiblyCharged(3) == "3 calls ended early and may have been charged.")
        #expect(RunUsageCopy.possiblyCharged(0) == nil)
        #expect(RunUsageCopy.unpriced(2) == "2 calls have no known cost, so the total leaves them out.")
        #expect(RunUsageCopy.unpriced(1) == "1 call has no known cost, so the total leaves it out.")
        #expect(RunUsageCopy.byModel(usage) == ["gemini-3.6-flash · 12 calls · $0.0398",
                                                "gemini-embedding-001 · 2 calls · $0.0014"])
        let words = [RunUsageCopy.summary(usage), RunUsageCopy.possiblyCharged(2)!, RunUsageCopy.unpriced(2)!]
        for jargon in ["journal", "rpc", "token", "status", "unknown_", "possibly_charged"] {
            #expect(!words.joined().lowercased().contains(jargon))
        }
    }

    @Test func moneyNeverReadsAsFreeAndBigAmountsAreGrouped() {
        #expect(RunUsageCopy.money(Decimal(string: "0.0004")!) == "$0.0004")
        #expect(RunUsageCopy.money(Decimal(string: "5.6")!) == "$5.60")
        #expect(RunUsageCopy.money(Decimal(string: "1234.5")!) == "$1,234.50")
    }

    @Test func aRunWithoutCallsSaysSoAndOneModelHasNoBreakdown() throws {
        let json = #"{"run_id":"run-c","calls":0,"measured_usd":"0","estimated_usd":"0","possibly_charged_calls":0,"unpriced_calls":0,"models":[]}"#
        let usage = try JSONDecoder().decode(RunUsage.self, from: Data(json.utf8))
        #expect(RunUsageCopy.summary(usage) == "No model calls yet.")
        let one = #"{"run_id":"run-c","calls":1,"measured_usd":"0.01","estimated_usd":"0","models":[{"model":"m","calls":1,"usd":"0.01"}]}"#
        let single = try JSONDecoder().decode(RunUsage.self, from: Data(one.utf8))
        #expect(RunUsageCopy.byModel(single).isEmpty)
        #expect(RunUsageCopy.summary(single) == "1 model call · $0.0100 measured")
    }
}
