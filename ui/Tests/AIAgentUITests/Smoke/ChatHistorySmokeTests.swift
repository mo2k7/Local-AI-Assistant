#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Live-states smoke for chat history (2026-10-27: "some chats' history doesn't load"): the
/// window's real chat surface, drawn in a hidden window over the real app state and IPC client,
/// shows an old chat's messages, and a chat whose history fails says so on screen with Retry.
/// Read from the drawn pixels, like the other smoke checks. Part of the parallel-chats suite (it
/// drives the shared `AppState`).
extension ParallelChatsAppTests {
    private func openOnScreen(_ rpc: [String: String], fail: String?, scheme: ColorScheme)
        async throws -> (FakeChatBackend, IPCClient, SmokeHost) {
        let backend = try FakeChatBackend(rpcContent: rpc)
        let app = AppState.shared
        let client = app.ipcClientForSkillsInbox
        try await connectForTest(client, to: backend.start(), token: "history-smoke")
        #expect(await eventually(30) { app.isConnected && app.sessions.count == 2 && !app.isSessionHistoryLoading })
        app.parkedChats.removeAll()
        if let fail { backend.failRPC("session.history_page", message: fail) }
        if let item = app.sessions.first(where: { $0.sessionId == "chat-b" }) { await app.switchSession(item) }
        if let item = app.sessions.first(where: { $0.sessionId == "chat-a" }) { await app.switchSession(item) }
        #expect(await eventually(30) { app.activeSessionId == "chat-a" && !app.isSessionHistoryLoading })
        let smoke = SmokeHost(WorkspaceChatSurface(sessionID: "chat-a", appState: app),
                              size: CGSize(width: 900, height: 640), scheme: scheme)
        await smoke.settle(1.0)
        return (backend, client, smoke)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func smokeAnOldChatOpensWithItsMessagesOnScreen(_ scheme: ColorScheme) async throws {
        var rpc = ChatFixtures.rpc
        rpc["session.history_page"] = HistoryFixtures.page
        let (backend, client, smoke) = try await openOnScreen(rpc, fail: nil, scheme: scheme)
        defer { smoke.close(); client.disconnect(); backend.stop() }

        let read = smoke.readText()
        let strings = read.map(\.string)
        print("SMOKE history \(scheme): read=\(strings.prefix(20))")
        for line in ["Plan the trip", "three-day plan"] {
            let found = read.first { $0.string.localizedCaseInsensitiveContains(line) }
            #expect(found != nil, "the old chat (\(scheme)) doesn't show \u{201C}\(line)\u{201D}; read: \(strings)")
            #expect((found?.contrast ?? 0) >= LiveStatesSmokeTests.minContrast,
                    "\u{201C}\(line)\u{201D} is drawn too faintly (\(scheme))")
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func smokeAChatWhoseHistoryFailsSaysSoOnScreen(_ scheme: ColorScheme) async throws {
        let (backend, client, smoke) = try await openOnScreen(ChatFixtures.rpc, fail: "Session data corrupted",
                                                               scheme: scheme)
        defer { smoke.close(); client.disconnect(); backend.stop() }

        let read = smoke.readText()
        let strings = read.map(\.string)
        print("SMOKE history failed \(scheme): read=\(strings.prefix(20))")
        // Recognition may read the curly apostrophes as straight ones: match the words around them.
        for line in ["load this chat", "Retry", "Session data corrupted"] {
            let found = read.first { $0.string.localizedCaseInsensitiveContains(line) }
            #expect(found != nil, "the failed chat (\(scheme)) doesn't show \u{201C}\(line)\u{201D}; read: \(strings)")
            #expect((found?.contrast ?? 0) >= LiveStatesSmokeTests.minContrast,
                    "\u{201C}\(line)\u{201D} is drawn too faintly (\(scheme))")
        }
    }
}
#endif
