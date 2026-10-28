#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Owner-reported (2026-10-27): "starting a new chat causes a bug in usage counting for that
/// chat initially; it fixes itself after a few seconds". A chat's header must never show
/// another moment's number: a new chat is exactly zero from its first frame, a chat opened
/// shows its own cached total (or nothing) until its reply, and a `usage.chat` reply that
/// arrives after a live `usage.changed` for the same chat is older than it and is dropped.
@MainActor
@Suite struct ChatUsageFreshnessTests {
    private static func changed(session: String, request: String, cost: Double, calls: Int = 1) -> IPCSystemEvent {
        let totals: [String: Any] = ["calls": calls, "tokens_in": 1_000 * calls, "tokens_out": 100 * calls,
                                     "tokens_thinking": 0, "tokens_cached": 0, "cost_usd": cost,
                                     "estimated": false]
        return IPCSystemEvent(domain: "usage", action: "changed",
                              payload: ["session_id": session, "request_id": request,
                                        "request": totals, "chat": totals, "today": totals], seq: 1)
    }

    @Test func aNewChatIsExactlyZeroFromItsFirstFrame() {
        let store = UsageMeterStore()
        _ = store.receive(Self.changed(session: "old-chat", request: "r-old", cost: 1.25, calls: 9))
        store.startChat("new-chat")
        let entry = store.chat("new-chat")
        #expect(entry.totals == .zero)
        #expect(UsageTotalLabel.shows(entry))
        #expect(UsageFormat.chatTotal(entry.totals!) == "0 tokens · $0")
        #expect(store.chat("old-chat").totals?.costUSD == 1.25, "the other chat keeps its own")
    }

    @Test func aReplyOlderThanALiveEventIsDropped() {
        let store = UsageMeterStore()
        store.startChat("c")
        let mark = store.chatMark("c")                     // the app asks usage.chat here…
        _ = store.receive(Self.changed(session: "c", request: "r1", cost: 0.5))   // …a live event lands…
        store.setChatTotal("c", .zero, since: mark)        // …then the reply computed before it
        #expect(store.chat("c").totals?.costUSD == 0.5, "the newer live number stays")
    }

    @Test func aReplyWithNoEventSinceIsApplied() {
        let store = UsageMeterStore()
        let mark = store.chatMark("c")
        let total = UsageTotals(calls: 3, tokensIn: 3_000, tokensOut: 300, tokensThinking: 0,
                                tokensCached: 0, costUSD: 0.75, estimated: false)
        store.setChatTotal("c", total, since: mark)
        #expect(store.chat("c").totals == total)
    }

    @Test func anEventForAnotherChatDoesntStaleThisChatsReply() {
        let store = UsageMeterStore()
        let mark = store.chatMark("c")
        _ = store.receive(Self.changed(session: "other", request: "r9", cost: 2))
        let total = UsageTotals(calls: 1, tokensIn: 10, tokensOut: 1, tokensThinking: 0,
                                tokensCached: 0, costUSD: 0.01, estimated: false)
        store.setChatTotal("c", total, since: mark)
        #expect(store.chat("c").totals == total)
    }

    @Test func startingAChatNeverResetsOneThatAlreadyHasUsage() {
        let store = UsageMeterStore()
        _ = store.receive(Self.changed(session: "c", request: "r1", cost: 0.5))
        store.startChat("c")                                // e.g. reopening it
        #expect(store.chat("c").totals?.costUSD == 0.5)
    }
}
#endif
