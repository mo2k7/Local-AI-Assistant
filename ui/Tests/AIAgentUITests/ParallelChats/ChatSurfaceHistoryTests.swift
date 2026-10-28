#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// The window's chat surface (`WorkspaceChatSurface`) shows the chat it was opened on, even when
/// that chat reaches the list only after the surface opened, and loads the open chat's history
/// when it didn't arrive. Part of the parallel-chats suite (it drives the shared `AppState`).
extension ParallelChatsAppTests {
    private static let withChatC = """
    [{"session_id":"chat-a","title":"Trip plan","memory_mode":"on","created_at":1,"updated_at":3,\
    "last_activity":3,"status":"active","store_version":1},
    {"session_id":"chat-b","title":"Fix the bug","memory_mode":"on","created_at":1,"updated_at":2,\
    "last_activity":2,"status":"active","store_version":1},
    {"session_id":"chat-c","title":"Budget","memory_mode":"on","created_at":4,"updated_at":4,\
    "last_activity":4,"status":"active","store_version":2}]
    """

    @MainActor
    private func hostSurface(_ sessionID: String, _ app: AppState) -> NSWindow {
        let host = NSHostingView(rootView: WorkspaceChatSurface(sessionID: sessionID, appState: app))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        HiddenTestWindow.orderIn(window)
        return window
    }

    @Test func theWindowShowsAChatOnceItAppearsInTheList() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "surface-test")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        app.parkedChats.removeAll()
        if let item = app.sessions.first(where: { $0.sessionId == "chat-a" }) { await app.switchSession(item) }
        #expect(await eventually(30) { app.activeSessionId == "chat-a" && !app.isSessionHistoryLoading })

        // The window opens on chat-c before the list has it (a chat made a moment ago).
        let window = hostSurface("chat-c", app)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let before = app.activeSessionId  // never capture the app state itself in an expectation
        #expect(before == "chat-a")

        backend.setRPC("session.list", content: Self.withChatC)
        backend.setRPC("session.list_since", content: "{\"sessions\":\(Self.withChatC),\"max_version\":2}")
        backend.setRPC("session.history_page", content: HistoryFixtures.page)
        await app.refreshSessions()
        #expect(await eventually(30) { app.sessions.contains { $0.sessionId == "chat-c" } })
        #expect(await eventually(30) { app.activeSessionId == "chat-c" && !app.isSessionHistoryLoading })
        let rows = app.messageRows.map { "\($0.role.rawValue): \($0.content)" }
        #expect(rows == HistoryFixtures.rows)
    }

    @Test func theWindowLoadsTheOpenChatsHistoryWhenItDidntArrive() async throws {
        let backend = try FakeChatBackend(rpcContent: ChatFixtures.rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "surface-test")
        defer { client.disconnect(); backend.stop() }
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        app.parkedChats.removeAll()
        backend.failRPC("session.history_page", message: "Session data corrupted")
        if let item = app.sessions.first(where: { $0.sessionId == "chat-b" }) { await app.switchSession(item) }
        if let item = app.sessions.first(where: { $0.sessionId == "chat-a" }) { await app.switchSession(item) }
        #expect(await eventually(30) { app.activeSessionId == "chat-a" && !app.isSessionHistoryLoading })
        let blank = app.messageRows.isEmpty
        #expect(blank)

        // The owner opens the already-open chat in the window; its history now loads.
        backend.setRPC("session.history_page", content: HistoryFixtures.page)
        let window = hostSurface("chat-a", app)
        defer { window.orderOut(nil); window.close() }
        #expect(await eventually(30) {
            app.messageRows.map { "\($0.role.rawValue): \($0.content)" } == HistoryFixtures.rows
        })
    }
}
#endif
