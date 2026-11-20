#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Session 7: a chat's header includes what its delegated agents (helpers) spent. The shapes are
/// the ones `agent_host/core/services/usage_ledger.py` emits (test_helpers_usage_rollup.py).
@MainActor
@Suite struct HelpersUsageTests {
    private static func totals(_ cost: Double, calls: Int = 1, tokens: Int = 1_000) -> [String: Any] {
        ["calls": calls, "tokens_in": tokens, "tokens_out": 0, "tokens_thinking": 0,
         "tokens_cached": 0, "cost_usd": cost, "estimated": false]
    }

    private static func changed(session: String, request: String, chat: Double,
                                helpers: Double? = nil, count: Int? = nil) -> IPCSystemEvent {
        var payload: [String: Any] = ["session_id": session, "request_id": request,
                                      "request": totals(0), "chat": totals(chat),
                                      "today": totals(chat + (helpers ?? 0))]
        if let helpers { payload["helpers"] = totals(helpers, calls: 3, tokens: 9_000) }
        if let count { payload["helper_count"] = count }
        return IPCSystemEvent(domain: "usage", action: "changed", payload: payload, seq: 1)
    }

    @Test func aHelpersCallMovesTheLeadsHeaderButNotItsReplyMeter() {
        let store = UsageMeterStore()
        let reply = store.request("req-lead")
        _ = store.receive(Self.changed(session: "chat-lead", request: "req-lead", chat: 0.5))
        let before = reply.totals
        _ = store.receive(Self.changed(session: "chat-lead", request: "", chat: 0.5, helpers: 4.5, count: 2))
        let lead = store.chat("chat-lead")
        #expect(reply.totals == before, "the meter under the lead's reply stays its own")
        #expect(lead.totals?.costUSD == 0.5 && lead.helpers?.costUSD == 4.5 && lead.helperCount == 2)
    }

    @Test func anEventWithoutHelpersClearsThemAndAnOldBackendNeverSetsThem() {
        let store = UsageMeterStore()
        _ = store.receive(Self.changed(session: "chat-a", request: "r", chat: 0.5, helpers: 1, count: 1))
        _ = store.receive(Self.changed(session: "chat-a", request: "r", chat: 0.6))
        #expect(store.chat("chat-a").helpers == nil && store.chat("chat-a").helperCount == 0)
        _ = store.receive(Self.changed(session: "chat-b", request: "r2", chat: 0.2))
        #expect(store.chat("chat-b").helpers == nil)
    }

    @Test func theChatReplyCarriesHelpersAndAnOlderReplyStillDecodes() throws {
        let new = #"{"session_id":"c","total":{"calls":1,"tokens_in":10,"tokens_out":0,"tokens_thinking":0,"tokens_cached":0,"cost_usd":0.5,"estimated":false},"helpers":{"calls":3,"tokens_in":90,"tokens_out":0,"tokens_thinking":0,"tokens_cached":0,"cost_usd":4.5,"estimated":false},"helper_count":2}"#
        let reply = try JSONDecoder().decode(ChatUsageReply.self, from: Data(new.utf8))
        #expect(reply.helpers?.costUSD == 4.5 && reply.helperCount == 2)
        let old = #"{"session_id":"c","total":{"calls":1,"tokens_in":10,"tokens_out":0,"tokens_thinking":0,"tokens_cached":0,"cost_usd":0.5,"estimated":false}}"#
        let plain = try JSONDecoder().decode(ChatUsageReply.self, from: Data(old.utf8))
        #expect(plain.helpers == nil && plain.helperCount == nil)
        let store = UsageMeterStore()
        store.setChatTotal("c", reply.total, helpers: reply.helpers, helperCount: reply.helperCount)
        #expect(store.chat("c").helpers?.costUSD == 4.5)
    }

    @Test func theHeaderSaysTheWholeCostAndWhoSpentIt() {
        let own = UsageTotals(calls: 1, tokensIn: 1_000, tokensOut: 200, tokensThinking: 0,
                              tokensCached: 0, costUSD: 0.5, estimated: false)
        let helpers = UsageTotals(calls: 3, tokensIn: 9_000, tokensOut: 800, tokensThinking: 0,
                                  tokensCached: 0, costUSD: 4.5, estimated: false)
        #expect(UsageFormat.chatLabel(own, helpers: nil, count: 0) == "1,200 tokens · $0.5000")
        #expect(UsageFormat.chatLabel(own, helpers: helpers, count: 2) == "11K tokens · $5.00 · with 2 helpers")
        #expect(UsageFormat.chatLabel(own, helpers: helpers, count: 1).hasSuffix("with 1 helper"))
        let help = UsageFormat.chatHelp(own, helpers: helpers, count: 2)
        #expect(help.hasPrefix("This chat so far: ") && help.contains("\nIts 2 helpers: "))
        #expect(UsageFormat.chatHelp(own, helpers: nil, count: 0) == "This chat so far: " + UsageFormat.line(own))
    }
}
#endif
