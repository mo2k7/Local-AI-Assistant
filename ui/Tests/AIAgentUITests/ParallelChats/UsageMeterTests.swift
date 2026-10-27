#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// The usage meter in the app: the backend's `usage.changed` and `usage.summary` wire (the exact
/// shapes `agent_host/core/services/usage_ledger.py` emits) to the meters and the Usage page.
@MainActor
@Suite("Usage meter")
struct UsageMeterTests {
    /// What the ledger broadcast for one prompt in tests/unit/test_usage_meter_pipeline.py.
    static func changed(request: String, session: String, tokensOut: Int = 20_000,
                        cost: Double = 0.215) -> IPCSystemEvent {
        let totals: [String: Any] = ["calls": 1, "tokens_in": 400_000, "tokens_out": tokensOut,
                                     "tokens_thinking": 0, "tokens_cached": 100_000,
                                     "cost_usd": cost, "estimated": false]
        return IPCSystemEvent(domain: "usage", action: "changed",
                              payload: ["session_id": session, "request_id": request,
                                        "request": totals, "chat": totals, "today": totals],
                              seq: 7)
    }

    @Test func aUsageEventMovesOnlyItsOwnPromptAndChat() {
        let store = UsageMeterStore()
        let mine = store.request("req-a"), other = store.request("req-b")
        #expect(store.receive(Self.changed(request: "req-a", session: "chat-a")))
        #expect(mine.totals == UsageTotals(calls: 1, tokensIn: 400_000, tokensOut: 20_000, tokensThinking: 0,
                                           tokensCached: 100_000, costUSD: 0.215, estimated: false))
        #expect(other.totals == nil, "another chat's meter never moves")
        #expect(store.chat("chat-a").totals?.costUSD == 0.215)
        #expect(store.today?.tokensCached == 100_000)
        #expect(!store.receive(IPCSystemEvent(domain: "run", action: "state", payload: [:], seq: nil)))
    }

    @Test func aRunsMeterSumsItsPromptsAcrossAttempts() {
        let store = UsageMeterStore()
        let run = "run-" + String(repeating: "a", count: 32)
        _ = store.receive(Self.changed(request: run, session: "s", cost: 0.2))
        _ = store.receive(Self.changed(request: run, session: "s", tokensOut: 30_000, cost: 0.25))
        _ = store.receive(Self.changed(request: run + ".2", session: "s", cost: 0.1))
        #expect(store.run(run).totals?.costUSD == 0.35, "attempt 1's latest + attempt 2")
        #expect(store.run(run).totals?.calls == 2)
        #expect(UsageMeterStore.runID(ofRequest: run + ".2") == run)
        #expect(UsageMeterStore.runID(ofRequest: "run-123") == nil)
        #expect(UsageMeterStore.runID(ofRequest: "B3A0-REQUEST") == nil)
    }

    @Test func theMeterLineSaysInOutCachedAndCost() {
        let totals = UsageTotals(calls: 2, tokensIn: 400_000, tokensOut: 18_500, tokensThinking: 1_500,
                                 tokensCached: 100_000, costUSD: 0.215, estimated: false)
        #expect(UsageFormat.line(totals) == "400K in · 20K out · 100K cached · $0.2150")
        #expect(UsageFormat.tokens(9_999) == "9,999")
        #expect(UsageFormat.tokens(12_345) == "12.3K")
        #expect(UsageFormat.tokens(4_600_000) == "4.6M")
        #expect(UsageFormat.cost(12.5) == "$12.50")
        #expect(UsageFormat.cost(0.00001) == "<$0.0001")
        #expect(UsageFormat.cost(0.5, estimated: true) == "≈$0.5000")
        var noCache = totals
        noCache.tokensCached = 0
        #expect(!UsageFormat.line(noCache).contains("cached"))
        #expect(UsageFormat.spoken(totals).contains("100000 of them cached"))
    }

    @Test func theUsagePageDecodesTheLedgersSummary() async throws {
        final class Transport: UsageTransport {
            var calls: [(String, [String: AnyCodable])] = []
            func sendUsageRPC(method: String, params: [String: AnyCodable]) async throws -> String {
                calls.append((method, params))
                return """
                {"period":"month","from":"2026-10-01","to":"2026-10-27",
                 "total":{"calls":2,"tokens_in":2000000,"tokens_out":1000000,"tokens_thinking":0,"tokens_cached":0,"cost_usd":3.5,"estimated":false},
                 "by_model":[{"model":"gemini-3-flash-preview","calls":2,"tokens_in":2000000,"tokens_out":1000000,"tokens_thinking":0,"tokens_cached":0,"cost_usd":3.5,"estimated":false}],
                 "by_chat":[{"session_id":"chat-b","calls":1,"tokens_in":0,"tokens_out":1000000,"tokens_thinking":0,"tokens_cached":0,"cost_usd":3.0,"estimated":false},
                            {"session_id":"chat-a","calls":1,"tokens_in":2000000,"tokens_out":0,"tokens_thinking":0,"tokens_cached":0,"cost_usd":0.5,"estimated":false}],
                 "prices_as_of":"2026-10-26","cached_prices_as_of":"2026-10-27"}
                """
            }
        }
        let transport = Transport()
        let model = UsagePageModel(client: UsageClient(transport: transport))
        model.period = .month
        await model.load()
        #expect(transport.calls.first?.0 == "usage.summary")
        #expect(transport.calls.first?.1["period"]?.value as? String == "month")
        let summary = try #require(model.summary)
        #expect(summary.total.costUSD == 3.5)
        #expect(summary.byChat.map(\.sessionID) == ["chat-b", "chat-a"])
        #expect(summary.byModel.first?.totals.tokensOut == 1_000_000)
        await model.load(force: false)
        #expect(transport.calls.count == 1, "live reloads are throttled")
    }

    @Test func usageEventsNeverQueueBehindLifecycleEvents() async {
        var other: [String] = []
        let router = SystemEventRouter(computer: { _ in }, other: { other.append($0.domain) })
        router.receive(Self.changed(request: "req-router", session: "chat-r"))
        await Task.yield()
        #expect(other.isEmpty)
        #expect(UsageMeterStore.shared.request("req-router").totals?.calls == 1)
    }
}

@MainActor
@Suite("Chat notifications")
struct ChatNotificationTests {
    private func snapshot(_ state: RunState, background: Bool = false,
                          task: String = "Plan the Lisbon trip\nwith flights") -> RunSnapshot {
        var snapshot = RunSnapshot(id: "run-x", spec: RunSpec(task: task, workspaceID: "general"), state: state,
                                   step: "", startedMs: 0, tokens: 0, costUSD: 0, filesTouched: 0,
                                   approvalsWaiting: 0)
        snapshot.background = background
        return snapshot
    }

    @Test func aRunOffScreenNotifiesWhenItFinishesFailsOrNeedsYou() async {
        var posted: [(String, String, String)] = []
        let notifier = RunChatNotifier(isOnScreen: { _ in false }, isAuthorized: { true },
                                       post: { posted.append(($0, $1, $2)) }, scheduleRemoval: { _, _ in })
        notifier.observe("run-x", from: .working, to: snapshot(.needsYou))
        notifier.observe("run-x", from: .needsYou, to: snapshot(.done))
        notifier.observe("run-y", from: .working, to: snapshot(.failed))
        for _ in 0..<5 { await Task.yield() }
        #expect(posted.map(\.1) == ["“Plan the Lisbon trip” needs you", "“Plan the Lisbon trip” finished",
                                    "“Plan the Lisbon trip” didn't finish"])
        #expect(posted.first?.0 == "com.aiagent.run.run-x")
    }

    @Test func noNotificationOnScreenForBackgroundRunsOrAStop() async {
        var posted = 0
        let onScreen = RunChatNotifier(isOnScreen: { _ in true }, isAuthorized: { true },
                                       post: { _, _, _ in posted += 1 }, scheduleRemoval: { _, _ in })
        onScreen.observe("run-x", from: .working, to: snapshot(.done))
        let offScreen = RunChatNotifier(isOnScreen: { _ in false }, isAuthorized: { true },
                                        post: { _, _, _ in posted += 1 }, scheduleRemoval: { _, _ in })
        offScreen.observe("run-x", from: .working, to: snapshot(.done, background: true))
        offScreen.observe("run-x", from: .working, to: snapshot(.stopped))
        offScreen.observe("run-x", from: nil, to: snapshot(.done))       // first sight: history
        offScreen.observe("run-x", from: .done, to: snapshot(.done))     // no change
        for _ in 0..<5 { await Task.yield() }
        #expect(posted == 0)
    }

    @Test func notificationsCarryNoAnswerTextAndEscapeTheTitle() {
        let copy = RunChatNotifier.copy(.finished, task: "Fix \u{202E}evil\u{202C} bug")
        #expect(copy.title.contains("⟨U+202E⟩"))
        #expect(copy.body == "Open it to see the answer.")
        let chat = ChatNotifier.copy(ChatNotice(sessionId: "s", kind: .needsYou), chatTitle: "  ")
        #expect(chat == ("A chat needs you", "It's waiting for your answer."))
    }

    @Test func clicksRouteToTheirChatOrRun() {
        let open = "com.apple.UNNotificationDefaultActionIdentifier"
        #expect(AppNotificationRouter.route(category: ChatNotifier.category, actionIdentifier: open) == .chat)
        #expect(AppNotificationRouter.route(category: RunChatNotifier.category, actionIdentifier: open) == .run)
        #expect(AppNotificationRouter.route(category: ChatNotifier.category, actionIdentifier: "other") == .guardResponder)
    }

    @Test func theSidebarDotFollowsAChatOffScreen() {
        let chats = ParallelChats()
        var notices: [ChatNotice] = []
        chats.notify = { notices.append($0) }
        chats.began("chat-a")
        #expect(chats.activity("chat-a") == .working && chats.workingCount == 1)
        chats.receive("chat-a", .toolCall(ToolCall(name: "files", arguments: ["approval_id": .string("approval-1")],
                                                  status: .pending)))
        #expect(chats.activity("chat-a") == .needsYou && chats.needsYouCount == 1)
        chats.receive("chat-a", .toolCall(ToolCall(name: "files", arguments: [:], status: .success)))
        #expect(chats.activity("chat-a") == .working && chats.needsYouCount == 0)
        chats.receive("chat-a", .finished(.completed(content: "x")))
        #expect(chats.activity("chat-a") == .finished && chats.workingCount == 0)
        chats.opened("chat-a")
        #expect(chats.activity("chat-a") == .idle)
        #expect(notices == [ChatNotice(sessionId: "chat-a", kind: .needsYou),
                            ChatNotice(sessionId: "chat-a", kind: .finished)])
        let entry = chats.entry("chat-b")
        chats.receive("chat-a", .text("more"))
        #expect(entry.activity == .idle, "one chat's update never touches another's entry")
    }

    @Test func theSidebarListsLiveChatsFirstThenTheNewestFinished() {
        let ids = WorkspaceChatsSection.ids([.queued: ["q"], .working: ["w1", "w2"], .needsYou: ["n"],
                                             .done: ["d1", "d2", "d3"]], limit: 6)
        #expect(ids == ["n", "w1", "w2", "q", "d3", "d2"])
    }
}
#endif

#if os(macOS)
@MainActor
@Suite("Model warm-up")
struct ModelWarmupTests {
    @Test func typingWarmsTheConnectionAtMostEvery25Seconds() async {
        var now = ContinuousClock.now
        let warmup = ModelWarmup(now: { now })
        var sent = 0
        warmup.send = { sent += 1 }
        warmup.ownerIsTyping()
        warmup.ownerIsTyping()
        for _ in 0..<5 { await Task.yield() }
        #expect(sent == 1)
        now = now.advanced(by: .seconds(26))
        warmup.ownerIsTyping()
        for _ in 0..<5 { await Task.yield() }
        #expect(sent == 2)
    }

    @Test func nothingIsSentWithoutABackendHook() {
        let warmup = ModelWarmup()
        warmup.ownerIsTyping()  // no send installed: a no-op
    }
}
#endif

#if os(macOS)
/// A pause the test ends by hand: deterministic under any machine load.
final class ManualPause: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func sleep(_: Duration) async {
        await withCheckedContinuation { continuation in lock.withLock { waiting.append(continuation) } }
    }

    var sleepers: Int { lock.withLock { waiting.count } }

    /// Every pause started so far ends now.
    func end() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting.removeAll() }
            return waiting
        }
        all.forEach { $0.resume() }
    }
}

/// Recall prepared while the owner types: nothing leaves the Mac until they pause, never with
/// the setting off, never twice for the same draft.
@MainActor
@Suite("Prepare while typing")
struct SpeculativePrepTests {
    private func prep(enabled: Bool = true) -> (SpeculativePrep, UserDefaults, ManualPause) {
        let defaults = UserDefaults(suiteName: "speculative-prep-\(UUID().uuidString)")!
        let pause = ManualPause()
        let prep = SpeculativePrep(defaults: defaults, pause: .seconds(1), sleep: { await pause.sleep($0) })
        prep.isEnabled = enabled
        return (prep, defaults, pause)
    }

    private func settle(_ pause: ManualPause, sleepers: Int) async {
        for _ in 0..<200 where pause.sleepers < sleepers { await Task.yield() }
    }

    @Test func fastTypingSendsNothingUntilThePause() async {
        let (prep, _, pause) = prep()
        var sent: [String] = []
        prep.send = { text, _ in sent.append(text) }
        let drafts = ["When do", "When do we", "When do we fly", "When do we fly to", "When do we fly to Lisbon?"]
        for draft in drafts { prep.draftChanged(draft) }
        await settle(pause, sleepers: drafts.count - 1)  // "When do" is too short to start one
        #expect(sent.isEmpty, "a draft left before the pause ended")
        pause.end()
        #expect(await eventually(2) { sent == ["When do we fly to Lisbon?"] }, "only the newest draft")
        for _ in 0..<20 { await Task.yield() }
        #expect(sent.count == 1)
    }

    @Test func theSettingOffSendsNothing() async {
        let (prep, defaults, pause) = prep(enabled: false)
        var sent = 0
        prep.send = { _, _ in sent += 1 }
        prep.draftChanged("When do we fly to Lisbon?")
        for _ in 0..<20 { await Task.yield() }
        #expect(pause.sleepers == 0, "nothing even waits to be sent")
        pause.end()
        for _ in 0..<20 { await Task.yield() }
        #expect(sent == 0)
        #expect(defaults.bool(forKey: SpeculativePrep.defaultsKey) == false, "the choice is remembered")
    }

    @Test func turningTheSettingOffCancelsADraftWaitingForThePause() async {
        let (prep, _, pause) = prep()
        var sent = 0
        prep.send = { _, _ in sent += 1 }
        prep.draftChanged("When do we fly to Lisbon?")
        await settle(pause, sleepers: 1)
        prep.isEnabled = false
        pause.end()
        for _ in 0..<20 { await Task.yield() }
        #expect(sent == 0)
    }

    @Test func anUnchangedOrShortDraftIsNotSentAgain() async {
        let (prep, _, pause) = prep()
        var sent: [String] = []
        prep.send = { text, _ in sent.append(text) }
        prep.draftChanged("  When do we fly to Lisbon?  ")
        await settle(pause, sleepers: 1)
        pause.end()
        #expect(await eventually(2) { sent.count == 1 })
        prep.draftChanged("When do we fly to Lisbon?")
        prep.draftChanged("hi")
        for _ in 0..<20 { await Task.yield() }
        #expect(pause.sleepers == 0, "an unchanged or short draft doesn't even wait")
        #expect(sent == ["When do we fly to Lisbon?"])
    }

    @Test func onByDefault() {
        let defaults = UserDefaults(suiteName: "speculative-prep-default-\(UUID().uuidString)")!
        #expect(SpeculativePrep(defaults: defaults).isEnabled)
    }

    @Test func theUsagePageShowsWhatPreparingCost() throws {
        let json = """
        {"period":"today","from":"2026-10-27","to":"2026-10-27",
         "total":{"calls":3,"tokens_in":300,"tokens_out":20,"tokens_thinking":0,"tokens_cached":0,"cost_usd":0.001,"estimated":true},
         "speculative":{"calls":2,"tokens_in":200,"tokens_out":0,"tokens_thinking":0,"tokens_cached":0,"cost_usd":0.00003,"estimated":true},
         "by_model":[],"by_chat":[],"prices_as_of":"2026-10-26","cached_prices_as_of":"2026-10-27"}
        """
        let summary = try JSONDecoder().decode(UsageSummary.self, from: Data(json.utf8))
        #expect(summary.speculative?.calls == 2)
        let older = try JSONDecoder().decode(UsageSummary.self, from: Data(
            json.replacingOccurrences(of: #""speculative":{"calls":2,"tokens_in":200,"tokens_out":0,"tokens_thinking":0,"tokens_cached":0,"cost_usd":0.00003,"estimated":true},"#, with: "").utf8))
        #expect(older.speculative == nil, "an older backend's summary still decodes")
    }
}
#endif
