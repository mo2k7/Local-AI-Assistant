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
}
#endif
