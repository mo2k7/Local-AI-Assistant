#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Parallel chats end to end in the app: the real `AppState`, its `IPCClient` over a loopback
/// WebSocket, two chats answering at once, and the owner switching between them mid-answer.
enum ChatFixtures {
    static let sessions = """
    [{"session_id":"chat-a","title":"Trip plan","memory_mode":"on","created_at":1,"updated_at":3,\
    "last_activity":3,"status":"active","store_version":1},
    {"session_id":"chat-b","title":"Fix the bug","memory_mode":"on","created_at":1,"updated_at":2,\
    "last_activity":2,"status":"active","store_version":1}]
    """
    static let rpc: [String: String] = [
        "session.list": sessions,
        "session.list_since": "{\"sessions\":\(sessions),\"max_version\":1}",
        "session.history_page": """
        {"messages":[],"direction":"latest","oldest_turn_index":null,"newest_turn_index":null,"has_older":false}
        """,
        "models.list": """
        {"default_model":"gemini-test","models":[{"name":"gemini-test","display_name":"Gemini Test",\
        "description":"","supported_actions":["generateContent"],"input_token_limit":1000000,\
        "output_token_limit":65536,"is_preview":false,"supports_deep_think":true}]}
        """,
        "device.register": """
        {"device_id":"test","platform":"macOS","device_name":"test","app_version":"1","capabilities":[]}
        """,
        "notes.list": "[]",
    ]
}

@Suite("Parallel chats: the app", .serialized)
@MainActor
struct ParallelChatsAppTests {
    private func rows(_ app: AppState) -> [(MessageRole, String)] {
        app.messageRows.map { ($0.role, $0.content) }
    }

    /// The id of the `count`-th prompt the backend received (it arrives a moment after send).
    private func prompt(_ backend: FakeChatBackend, _ count: Int) async throws -> String {
        #expect(await eventually(30) { backend.requests("prompt").count >= count })
        return try #require(backend.requests("prompt").dropFirst(count - 1).first?.id)
    }

    private func session(_ app: AppState, _ id: String) throws -> SessionListItem {
        try #require(app.sessions.first { $0.sessionId == id })
    }

    /// Opens `id` freshly loaded from the (empty) fake history, whatever an earlier run left
    /// in the test process's saved window state.
    private func openFresh(_ app: AppState, _ id: String, other: String) async throws {
        app.parkedChats.removeAll()  // an earlier test's chats parked on the shared app state
        await app.switchSession(try session(app, other))
        await app.switchSession(try session(app, id))
        #expect(await eventually(30) { app.activeSessionId == id && !app.isSessionHistoryLoading })
        #expect(app.messageRows.isEmpty)
    }

    @Test func aChatKeepsAnsweringOffScreenAndSwitchingBackLosesNothing() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-test")
        defer { client.disconnect(); backend.stop(); ParallelChats.shared.notify = nil }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        var notices: [ChatNotice] = []
        ParallelChats.shared.notify = { notices.append($0) }

        // Chat A starts answering.
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Plan the trip", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        let alpha = (0..<30).map { "alpha\($0) " }
        for word in alpha[0..<10] { backend.delta(a, word) }
        #expect(await eventually(30) { app.messageRows.last?.content == alpha[0..<10].joined() })

        // The owner switches to chat B mid-answer: A keeps answering, nothing is cancelled.
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) { app.activeSessionId == "chat-b" && !app.isSessionHistoryLoading })
        #expect(backend.requests("cancel").isEmpty, "switching chats must not stop the answer")
        #expect(ParallelChats.shared.activity("chat-a") == .working)
        #expect(app.messageRows.isEmpty)

        // Chat B answers too, at the same time, while A finishes off screen.
        #expect(await app.sendPrompt(text: "Fix the bug", extraInputPaths: []))
        let b = try await prompt(backend, 2)
        #expect(a != b)
        for (index, word) in alpha[10...].enumerated() {
            backend.delta(a, word)
            backend.delta(b, "bravo\(index) ")
        }
        backend.result(a, alpha.joined())
        #expect(await eventually(30) { notices.contains(ChatNotice(sessionId: "chat-a", kind: .finished)) })
        #expect(ParallelChats.shared.activity("chat-a") == .finished)
        #expect(ParallelChats.shared.activity("chat-b") == .working)
        #expect(await eventually(30) { app.messageRows.last?.content.hasSuffix("bravo19 ") == true })
        #expect(!app.messageRows.contains { $0.content.contains("alpha") }, "chat A's answer leaked into chat B")

        // Back to A: its whole answer is there, once, and B keeps answering off screen.
        await app.switchSession(try session(app, "chat-a"))
        #expect(await eventually(30) {
            rows(app).map(\.1) == ["Plan the trip", alpha.joined()] && app.messageRows.allSatisfy { !$0.isStreaming }
        })
        #expect(rows(app).map(\.0) == [.user, .assistant], "rows: \(rows(app))")
        #expect(ParallelChats.shared.activity("chat-a") == .idle)
        #expect(ParallelChats.shared.activity("chat-b") == .working)

        // B finishes off screen; opening it shows its answer, once.
        backend.result(b, "Fixed: the off-by-one in the loop.")
        #expect(await eventually(30) { notices.contains(ChatNotice(sessionId: "chat-b", kind: .finished)) })
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) {
            rows(app).map(\.1) == ["Fix the bug", "Fixed: the off-by-one in the loop."]
        })
        #expect(backend.requests("cancel").isEmpty)
        #expect(client.prompts.isEmpty)
    }

    /// Always on: a long chat stays bounded. A hundred turns sent and answered in one chat
    /// leave at most 50 rendered rows and no prompt tracks behind.
    @Test func aLongChatStaysBounded() async throws {
        let fixture = try await ChatPerfFixture.make()
        defer { fixture.close() }
        await fixture.open("chat-6")
        for turn in 0..<100 {
            let before = fixture.backend.requests("prompt").count
            #expect(await fixture.app.sendPrompt(text: "Turn \(turn)", extraInputPaths: []))
            #expect(await eventually(30) { fixture.backend.requests("prompt").count > before })
            let id = try #require(fixture.backend.requests("prompt").last?.id)
            fixture.ingest(["jsonrpc": "2.0", "id": id, "type": "stream", "delta": "Answer \(turn)", "done": false])
            fixture.ingest(["jsonrpc": "2.0", "id": id, "type": "result", "result": ["content": "Answer \(turn)"]])
            #expect(await eventually(30) { fixture.app.status.canSubmit && fixture.client.inFlightRequestIds.isEmpty })
        }
        #expect(fixture.app.messageRows.count <= 50)
        #expect(fixture.app.messageRows.last?.content == "Answer 99")
        #expect(fixture.client.prompts.isEmpty)
    }

    @Test func stoppingAChatFromTheSidebarStopsOnlyThatChat() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-test-3")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Long task", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) { app.activeSessionId == "chat-b" && !app.isSessionHistoryLoading })
        #expect(await app.sendPrompt(text: "Quick one", extraInputPaths: []))
        let b = try await prompt(backend, 2)

        await app.stopChat("chat-a")  // the sidebar's Stop on the chat off screen
        #expect(await eventually(30) { backend.requests("cancel").count == 1 })
        #expect(backend.requests("cancel").first?.params["request_id"] as? String == a)
        backend.error(a, code: -32800, message: "Request cancelled by user")
        #expect(await eventually(30) { ParallelChats.shared.activity("chat-a") == .idle })
        #expect(client.currentRequestId == b, "the chat on screen keeps answering")
        backend.result(b, "Done.")
        #expect(await eventually(30) { client.inFlightRequestIds.isEmpty })
    }

    /// Time to first token in the app: the first words are on the row as soon as the main
    /// actor runs the frame's hop, not a coalescing frame (16.7 ms) later.
    @Test func theFirstWordsOfAReplyAreShownAtOnce() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-test-4")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Say hi", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        var data = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": a, "type": "stream", "delta": "Hello", "done": false])
        data.append(0x0A)
        let clock = ContinuousClock()
        let start = clock.now
        client.socketManager.ingest(data)
        for _ in 0..<3 { await Task.yield() }
        #expect(app.messageRows.last?.content == "Hello", "the first words waited for a frame")
        if ChatPerf.gate {  // wall clock only on a quiet machine; the line above is the behaviour
            #expect(clock.now - start < .milliseconds(16))
        }
        backend.result(a, "Hello there.")
        #expect(await eventually(30) { client.inFlightRequestIds.isEmpty })
        #expect(await eventually(30) { app.messageRows.last?.content == "Hello there." })
    }

    @Test func anApprovalCardStaysInItsOwnChat() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-test-2")
        defer { client.disconnect(); backend.stop(); ParallelChats.shared.notify = nil }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        var notices: [ChatNotice] = []
        ParallelChats.shared.notify = { notices.append($0) }

        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Tidy my Downloads", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) { app.activeSessionId == "chat-b" && !app.isSessionHistoryLoading })

        // Chat A asks for approval while chat B is on screen: B never sees the card.
        backend.toolCall(a, name: "files", status: "pending",
                         arguments: ["approval_id": "approval-123", "title": "Move 4 files"])
        #expect(await eventually(30) { notices.contains(ChatNotice(sessionId: "chat-a", kind: .needsYou)) })
        #expect(ParallelChats.shared.activity("chat-a") == .needsYou)
        #expect(app.currentToolCall == nil && app.pendingDestructiveToolCall == nil)
        #expect(!app.messageRows.contains { !$0.laneCalls.isEmpty })

        // Opening chat A shows its card there.
        await app.switchSession(try session(app, "chat-a"))
        #expect(await eventually(30) { app.currentToolCall?.isApprovalRequest == true })
        #expect(app.currentToolCall?.name == "files")
        #expect(ParallelChats.shared.activity("chat-a") == .working)
        backend.error(a, code: -32800, message: "Request cancelled by user")
        #expect(await eventually(30) { client.prompts.isEmpty })
    }

    // MARK: Pause after this step (Session 1) with chats answering at once

    private static let pauseRPC = ChatFixtures.rpc.merging(["prompt.continue": #"{"state":"running"}"#]) { $1 }

    /// The backend's `steer.pause` status for one chat prompt (runs protocol §3.5).
    private func pauseEvent(_ backend: FakeChatBackend, _ request: String, _ state: String, step: Int) {
        backend.push(["jsonrpc": "2.0", "id": request, "type": "system",
                      "system": ["event": "lifecycle", "domain": "steer", "action": "pause",
                                 "payload": ["state": state, "step": step]]])
    }

    /// What the live timeline view does on every change (no view is mounted in a test).
    private func observeTimeline(_ app: AppState) -> UUID? {
        let snapshot = TimelineLive.liveSnapshot(chat: ChatState.shared, app: app, isConnected: app.isConnected)
        TimelineRunRecorder.shared.observe(snapshot)
        return snapshot.streamingRowID
    }

    @Test func aPausedChatStaysPausedAcrossSwitchesAndEachChatContinuesAlone() async throws {
        let backend = try FakeChatBackend(rpcContent: Self.pauseRPC)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-pause-1")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        let pause = ChatPause.shared

        // Chat A pauses after step 1, then the owner opens chat B, which is idle.
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Tidy my Downloads", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        pauseEvent(backend, a, "paused", step: 1)
        #expect(await eventually(30) { pause.label(for: app.currentPromptRequestID) == "Paused after step 1" })
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) { app.activeSessionId == "chat-b" && !app.isSessionHistoryLoading })
        #expect(pause.phase(for: a) == .paused, "switching chats never ends a pause")
        #expect(pause.label(for: app.currentPromptRequestID) == nil, "chat B isn't paused")

        // Chat B pauses too: each keeps its own state, and continuing B leaves A paused.
        #expect(await app.sendPrompt(text: "Fix the bug", extraInputPaths: []))
        let b = try await prompt(backend, 2)
        pauseEvent(backend, b, "paused", step: 2)
        #expect(await eventually(30) { pause.label(for: app.currentPromptRequestID) == "Paused after step 2" })
        #expect(pause.phase(for: a) == .paused)
        try await pause.resume(requestID: b, client: app.promptPausing)
        #expect(pause.phase(for: b) == nil && pause.phase(for: a) == .paused)

        // Back on chat A: Paused and Continue are there, and Continue works.
        await app.switchSession(try session(app, "chat-a"))
        #expect(await eventually(30) { app.currentPromptRequestID == a })
        #expect(pause.label(for: app.currentPromptRequestID) == "Paused after step 1")
        try await pause.resume(requestID: a, client: app.promptPausing)
        #expect(backend.requests("prompt.continue").compactMap { $0.params["request_id"] as? String } == [b, a])
        #expect(pause.phase(for: a) == nil)
        backend.result(a, "Done.")
        backend.result(b, "Fixed.")
        #expect(await eventually(30) { client.inFlightRequestIds.isEmpty })
    }

    @Test func anOffScreenChatsPauseNoteLandsInItsOwnTimelineOnly() async throws {
        let backend = try FakeChatBackend(rpcContent: Self.pauseRPC)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-pause-2")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        let ledger = { TimelineRunRecorder.shared.ledger }

        // Chat A answers; the owner opens chat B, idle: A's run stays open, not ended.
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Tidy my Downloads", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        backend.delta(a, "Looking")
        #expect(await eventually(30) { app.messageRows.last?.content == "Looking" })
        let rowA = try #require(observeTimeline(app))
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) { app.activeSessionId == "chat-b" && !app.isSessionHistoryLoading })
        _ = observeTimeline(app)
        #expect(ledger().record(for: rowA)?.endedAt == nil, "a chat off screen is still answering")

        // Chat B answers on screen; chat A reaches its pause boundary off screen.
        #expect(await app.sendPrompt(text: "Fix the bug", extraInputPaths: []))
        let b = try await prompt(backend, 2)
        backend.delta(b, "Reading")
        #expect(await eventually(30) { app.messageRows.last?.content == "Reading" })
        let rowB = try #require(observeTimeline(app))
        #expect(rowB != rowA && ledger().liveRowID == rowB)
        pauseEvent(backend, a, "paused", step: 1)
        #expect(await eventually(30) { ChatPause.shared.phase(for: a) == .paused })
        #expect(ledger().record(for: rowB)?.pauseNotes.isEmpty == true, "never on the chat on screen")
        #expect(ledger().record(for: rowA)?.pauseNotes.map(\.text) == ["Paused after step 1"])

        // Back on chat A: its run is live again, with its note; B's run stays open off screen.
        await app.switchSession(try session(app, "chat-a"))
        #expect(await eventually(30) { app.currentPromptRequestID == a })
        #expect(observeTimeline(app) == rowA && ledger().liveRowID == rowA)
        #expect(ledger().record(for: rowA)?.pauseNotes.map(\.text) == ["Paused after step 1"])
        #expect(ledger().record(for: rowB)?.endedAt == nil)

        // B ends off screen: its run ends then, as it really ended. A ends on screen.
        backend.result(b, "Fixed.")
        #expect(await eventually(30) { ledger().record(for: rowB)?.outcome == .finished })
        backend.result(a, "Done.")
        #expect(await eventually(30) { client.inFlightRequestIds.isEmpty && app.messageRows.last?.content == "Done." })
        _ = observeTimeline(app)
        #expect(ledger().record(for: rowA)?.outcome == .finished)
    }

    @Test func aPauseEndsWithItsPromptOnScreenOffScreenOrOnADroppedConnection() async throws {
        let backend = try FakeChatBackend(rpcContent: Self.pauseRPC)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-pause-3")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        let pause = ChatPause.shared

        // Stop on a paused prompt on screen: the backend cancels the wait, no "running" comes.
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "First", extraInputPaths: []))
        let first = try await prompt(backend, 1)
        pauseEvent(backend, first, "paused", step: 1)
        #expect(await eventually(30) { pause.phase(for: first) == .paused })
        await app.stopChat("chat-a")
        #expect(await eventually(30) { backend.requests("cancel").count == 1 })
        backend.error(first, code: -32800, message: "Request cancelled by user")
        #expect(await eventually(30) { pause.phase(for: first) == nil && client.inFlightRequestIds.isEmpty })

        // A paused prompt that ends off screen.
        #expect(await app.sendPrompt(text: "Second", extraInputPaths: []))
        let second = try await prompt(backend, 2)
        pauseEvent(backend, second, "paused", step: 2)
        #expect(await eventually(30) { pause.phase(for: second) == .paused })
        await app.switchSession(try session(app, "chat-b"))
        #expect(await eventually(30) { app.activeSessionId == "chat-b" && !app.isSessionHistoryLoading })
        backend.result(second, "Done.")
        #expect(await eventually(30) { pause.phase(for: second) == nil })

        // A paused prompt whose connection drops.
        #expect(await app.sendPrompt(text: "Third", extraInputPaths: []))
        let third = try await prompt(backend, 3)
        pauseEvent(backend, third, "paused", step: 1)
        #expect(await eventually(30) { pause.phase(for: third) == .paused })
        backend.dropConnections()
        #expect(await eventually(30) { pause.phase(for: third) == nil })
    }

    /// Session 6 · Stop is instant: the chat shows Stopped in the same turn as the click, the
    /// partial answer stays, and the backend's late reply (its outbox may hold it for seconds,
    /// or never send it) changes nothing.
    @Test func stopShowsStoppedAtOnceEvenWhenTheBackendNeverReplies() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "parallel-chats-stop-instant")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        try await openFresh(app, "chat-a", other: "chat-b")
        #expect(await app.sendPrompt(text: "Write a long essay", extraInputPaths: []))
        let a = try await prompt(backend, 1)
        backend.status(a, "streaming")
        backend.delta(a, "The first words")
        #expect(await eventually(30) { app.messageRows.last?.content == "The first words" })

        let clicked = ContinuousClock.now
        await app.cancel()  // the backend never answers this cancel
        let shown = ContinuousClock.now - clicked
        #expect(app.status == .idle && !app.isCancellationInFlight, "Stopped, not Cancelling…")
        #expect(client.currentRequestId == nil && client.inFlightRequestIds.isEmpty)
        #expect(app.messageRows.last?.content == "The first words", "the partial answer stays")
        #expect(shown < .milliseconds(50), "Stop took \(shown) to show")
        #expect(await eventually(30) { backend.requests("cancel").first?.params["request_id"] as? String == a })

        // Its late frames, then its cancelled reply: nothing moves.
        let rows = app.messageRows.count
        backend.delta(a, "The first words and more")
        backend.error(a, code: -32800, message: "Request cancelled by user")
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.messageRows.count == rows && app.messageRows.last?.content == "The first words")
        #expect(app.status == .idle && app.lastError == nil)
    }
}
#endif
