#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite("Chat projects for prompts")
@MainActor
struct ChatProjectsTests {
    private func item(_ id: String, project: String?) -> SessionListItem {
        var item = SessionListItem(sessionId: id, title: id, memoryMode: .on, updatedAt: 1, status: "active")
        item.projectID = project
        return item
    }

    @Test func aProjectChatsPromptRunsInItsProjectAndANormalChatInGeneral() {
        let projects = ChatProjects()
        projects.enforced = { $0 == "ledger-app" }
        projects.update([item("a", project: "ledger-app"), item("n", project: nil)])
        #expect(projects.workspace(for: "a") == "ledger-app")
        #expect(projects.workspace(for: "n") == AgentWorkspace.general)
        #expect(projects.workspace(for: "unknown") == AgentWorkspace.general)
        #expect(projects.workspace(for: nil) == AgentWorkspace.general)
    }

    @Test func aMoveAppliesToTheNextPromptAtOnce() {
        let projects = ChatProjects()
        projects.enforced = { _ in true }
        projects.update([item("a", project: nil)])
        projects.set("a", project: "thesis")
        #expect(projects.workspace(for: "a") == "thesis")
        projects.set("a", project: nil)
        #expect(projects.workspace(for: "a") == AgentWorkspace.general)
    }

    // Until the backend enforces a project (Session 5), its chats send General, so they never get
    // more access than General has. Their instructions and memory still follow the chat's own
    // signed project (project_for_prompt falls back to it for "general").
    @Test func anUnboundProjectsChatUsesGeneralsAccess() {
        let projects = ChatProjects()
        projects.update([item("a", project: "ledger-app")])
        #expect(projects.project(for: "a") == "ledger-app")
        #expect(projects.workspace(for: "a") == AgentWorkspace.general)   // unknown: fails closed to General
        projects.enforced = { _ in false }
        #expect(projects.workspace(for: "a") == AgentWorkspace.general)
        projects.enforced = { $0 == "ledger-app" }
        #expect(projects.workspace(for: "a") == "ledger-app")
    }

    @Test func theAppWiresEnforcementIntoTheChatsWorkspace() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../AIAgentUI/Workspace/LiveWorkspaceServices.swift").standardized, encoding: .utf8)
        #expect(source.contains("env.bindChatProjects(ChatProjects.shared)"))
    }

    @Test func theComposerSendsTheChatsWorkspace() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../AIAgentUI/IPC/SocketManager.swift").standardized, encoding: .utf8)
        #expect(source.contains("workspaceId: ChatProjects.shared.workspace(for: sessionId)"))
        #expect(!source.contains("workspaceId: AgentWorkspace.general"))
    }
}
#endif
