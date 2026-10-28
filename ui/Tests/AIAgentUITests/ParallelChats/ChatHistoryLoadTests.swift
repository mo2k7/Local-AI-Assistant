#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// "Some chats' history doesn't load" (2026-10-27): an opened chat shows its messages, and when
/// its history can't load it says so in the chat, with Retry, instead of a blank that reads as
/// an empty chat. Same app, IPC client and fake backend as the parallel-chats suite, in that
/// suite (it drives the shared `AppState`, so these run one at a time with it).
enum HistoryFixtures {
    static let page = """
    {"messages":[{"message_id":"m1","role":"user","content":"Plan the trip","created_at":1,"turn_index":0},\
    {"message_id":"m2","role":"assistant","content":"Here is a three-day plan.","created_at":2,"turn_index":1}],\
    "direction":"latest","oldest_turn_index":0,"newest_turn_index":1,"has_older":false}
    """
    static let rows = ["user: Plan the trip", "assistant: Here is a three-day plan."]
}

// Expectations here never capture `AppState` (or the backend) itself: on a failure Swift
// Testing reflects every captured value, and the app state's object graph overflows the stack.
// Values are copied into locals first.
extension ParallelChatsAppTests {
    private func shown(_ app: AppState) -> [String] {
        app.messageRows.map { "\($0.role.rawValue): \($0.content)" }
    }

    private func connected(_ rpc: [String: String]) async throws -> (FakeChatBackend, AppState, IPCClient) {
        let (backend, app, client, _) = try await connectedAt(rpc)
        return (backend, app, client)
    }

    /// Also returns the backend's address, to connect again (a listener starts only once).
    private func connectedAt(_ rpc: [String: String]) async throws -> (FakeChatBackend, AppState, IPCClient, String) {
        let backend = try FakeChatBackend(rpcContent: rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        let url = try await backend.start()
        try await connectForTest(client, to: url, token: "history-test")
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        app.parkedChats.removeAll()  // an earlier test's chats parked on the shared app state
        return (backend, app, client, url)
    }

    private func open(_ app: AppState, _ id: String, from other: String) async {
        if let item = app.sessions.first(where: { $0.sessionId == other }) { await app.switchSession(item) }
        if let item = app.sessions.first(where: { $0.sessionId == id }) { await app.switchSession(item) }
        _ = await eventually(30) { app.activeSessionId == id && !app.isSessionHistoryLoading }
    }

    @Test func anOpenedOldChatShowsItsMessages() async throws {
        var rpc = ChatFixtures.rpc
        rpc["session.history_page"] = HistoryFixtures.page
        let (backend, app, client) = try await connected(rpc)
        defer { client.disconnect(); backend.stop() }

        await open(app, "chat-a", from: "chat-b")
        let rows = shown(app), failure = app.historyLoadFailure
        #expect(rows == HistoryFixtures.rows)
        #expect(failure == nil)
    }

    @Test func aChatWhoseHistoryFailsSaysSoAndRetryLoadsIt() async throws {
        let (backend, app, client) = try await connected(ChatFixtures.rpc)
        defer { client.disconnect(); backend.stop() }
        backend.failRPC("session.history_page", message: "Session data corrupted")

        await open(app, "chat-a", from: "chat-b")
        let blank = shown(app), recorded = app.historyLoadFailure
        #expect(blank.isEmpty)
        let failure = try #require(recorded)
        #expect(failure.sessionId == "chat-a")
        #expect(failure.detail.contains("Session data corrupted"))

        backend.setRPC("session.history_page", content: HistoryFixtures.page)
        await app.retryHistoryLoad()
        let rows = shown(app), cleared = app.historyLoadFailure
        #expect(rows == HistoryFixtures.rows)
        #expect(cleared == nil)
    }

    @Test func aChatOpenedWhileDisconnectedSaysSoAndRetryLoadsItOnceConnected() async throws {
        // The app's own reconnect loop stays out of this test (it would start a backend).
        let defaults = UserDefaults.standard
        let reconnectWas = defaults.object(forKey: "reconnectOnFailure")
        defaults.set(false, forKey: "reconnectOnFailure")
        defer { defaults.set(reconnectWas, forKey: "reconnectOnFailure") }
        let (backend, app, client, url) = try await connectedAt(ChatFixtures.rpc)
        defer { client.disconnect(); backend.stop() }
        await open(app, "chat-b", from: "chat-a")
        backend.setRPC("session.history_page", content: HistoryFixtures.page)

        client.disconnect()
        #expect(await eventually(30) { !app.isConnected })
        if let item = app.sessions.first(where: { $0.sessionId == "chat-a" }) { await app.switchSession(item) }
        let active = app.activeSessionId, blank = shown(app), failure = app.historyLoadFailure
        #expect(active == "chat-a")
        #expect(blank.isEmpty)
        #expect(failure == HistoryLoadFailure(sessionId: "chat-a", detail: HistoryLoadFailure.notConnected))

        // Back online, the owner presses Retry: the chat's messages load.
        try await connectForTest(client, to: url, token: "history-test-again")
        #expect(await eventually(30) { app.isConnected && !app.isSessionHistoryLoading })
        await app.retryHistoryLoad()
        #expect(await eventually(30) { shown(app) == HistoryFixtures.rows })
        let cleared = app.historyLoadFailure
        #expect(cleared == nil)
    }

    @Test func showingTheOpenChatLoadsAHistoryThatNeverArrived() async throws {
        // The window's chat surface used to skip a chat that was already open, so a chat whose
        // first load failed stayed blank there for good.
        let (backend, app, client) = try await connected(ChatFixtures.rpc)
        defer { client.disconnect(); backend.stop() }
        backend.failRPC("session.history_page", message: "Session data corrupted")
        await open(app, "chat-a", from: "chat-b")
        let blank = shown(app)
        #expect(blank.isEmpty)

        backend.setRPC("session.history_page", content: HistoryFixtures.page)
        await app.showChat("chat-a")
        let rows = shown(app), cleared = app.historyLoadFailure
        #expect(rows == HistoryFixtures.rows)
        #expect(cleared == nil)
        let asked = backend.requests("session.history_page").count
        await app.showChat("chat-a")  // loaded: showing it again asks nothing more
        let askedAgain = backend.requests("session.history_page").count
        #expect(askedAgain == asked)
    }
}
#endif
