#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// A search_past_chats step's chats open from the timeline, so the owner can check what context
// the agent used. Only the app's own chats, in the same project as the chat on screen, ever open
// (ids from the tool result are checked against the app's session list, never a model-written link).

@Suite("Past chats a search used open from its step")
@MainActor
struct PastChatLinksTests {
    private let current = "0b6f3c1e-2a4d-4e8f-9b1c-5d6e7f8a9b0c"
    private let sameProject = "1c2d3e4f-5a6b-4c7d-8e9f-0a1b2c3d4e5f"
    private let otherProject = "2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a"
    private let normal = "3e4f5a6b-7c8d-4e9f-0a1b-2c3d4e5f6a7b"
    private let unknown = "4f5a6b7c-8d9e-4f0a-1b2c-3d4e5f6a7b8c"

    private func call(_ results: [[String: Any]], status: ToolCallStatus = .success) -> ToolCall {
        let body: [String: Any] = ["ok": true, "output": ["ok": true, "scope": "project:ledger-app", "results": results]]
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        return ToolCall(name: "search_past_chats", arguments: ["query": .string("budget")], status: status, result: text)
    }

    private func item(_ id: String, project: String?) -> SessionListItem {
        var item = SessionListItem(sessionId: id, title: id, memoryMode: .on, updatedAt: 1, status: "active")
        item.projectID = project
        return item
    }

    private var chats: ChatProjects {
        let chats = ChatProjects()
        chats.update([item(current, project: "ledger-app"), item(sameProject, project: "ledger-app"),
                      item(otherProject, project: "thesis"), item(normal, project: nil)])
        return chats
    }

    @Test func aSearchsChatsCarryTheirIdsAndTitles() {
        let used = TimelinePastChats.usedChats(call([
            ["session_id": sameProject, "title": "Q3 budget review"],
            ["session_id": "../etc", "title": "Not an id"],
            ["title": "No id at all"],
            ["session_id": otherProject, "title": "bad\u{202E}txt"],
        ]))
        #expect(used == [UsedPastChat(id: sameProject, title: "Q3 budget review"),
                         UsedPastChat(id: otherProject, title: "bad⟨U+202E⟩txt")])
        #expect(TimelinePastChats.usedChats(call([["session_id": sameProject, "title": "x"]], status: .executing)).isEmpty)
    }

    @Test func onlyTheAppsOwnChatsInTheSameProjectOpen() {
        let used = [sameProject, otherProject, normal, unknown, current].map { UsedPastChat(id: $0, title: $0) }
        #expect(TimelinePastChats.openable(used, current: current, chats: chats).map(\.id) == [sameProject])
    }

    @Test func aNormalChatOpensOnlyNormalChats() {
        let chats = self.chats
        let other = "5a6b7c8d-9e0f-4a1b-2c3d-4e5f6a7b8c9d"
        chats.set(other, project: nil)
        let used = [sameProject, normal].map { UsedPastChat(id: $0, title: $0) }
        #expect(TimelinePastChats.openable(used, current: other, chats: chats).map(\.id) == [normal])
    }

    @Test func nothingOpensFromAChatTheAppDoesntKnow() {
        let used = [sameProject, normal].map { UsedPastChat(id: $0, title: $0) }
        #expect(TimelinePastChats.openable(used, current: unknown, chats: chats).isEmpty)
        #expect(TimelinePastChats.openable(used, current: nil, chats: chats).isEmpty)
    }

    @Test func theChatSurfaceProvidesTheCheckedOpener() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../AIAgentUI/Views/MainContentAreaView.swift").standardized, encoding: .utf8)
        #expect(source.contains(".environment(\\.pastChatOpener, PastChatOpener(current: appState.activeSessionId, chats: .shared)"))
        #expect(source.contains("appState.sessions.first(where: { $0.sessionId == id })"))
    }
}
#endif
