#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// Projects (Session 4) in the window: migration on connect, the sidebar sections, new chats in a
// project, moves, rename, and deletes and project trash behind Undo (nothing is lost until the
// Undo window passes).

@MainActor
private final class WindowAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private func window(_ client: FakeProjectsClient, folders: [String] = ["/Users/me/ledger-app"],
                    sessions: [SessionListItem] = []) -> WorkspaceEnvironment {
    let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: WindowAllowAuth())
    folders.forEach { _ = workspaces.addFolder($0) }
    let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                   grantFolder: { _ in }, projects: ProjectsModel(client: client))
    env.legacySessions = sessions
    env.undoDelay = .zero
    return env
}

private func session(_ id: String, _ title: String, project: String?, at time: Double) -> SessionListItem {
    var item = SessionListItem(sessionId: id, title: title, memoryMode: .on, updatedAt: time, status: "active")
    item.projectID = project
    return item
}

@Suite("Projects in the window")
@MainActor
struct ProjectsWindowTests {
    @Test func connectingMigratesWorkspacesAndNestsChatsUnderTheirProjects() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s1", "Plan Q3", project: "ledger-app", at: 5),
                                            session("s2", "Groceries", project: nil, at: 9)])
        await env.connect()
        let sections = env.sidebarSections
        #expect(sections.projects.map(\.id) == ["ledger-app"])
        #expect(sections.projects[0].chats.map(\.title) == ["Plan Q3"])
        #expect(sections.recents.map(\.title) == ["Groceries"])
        #expect(client.calls.contains("project.create ledger-app ledger-app"))
    }

    @Test func aNewChatInAProjectOpensAndItsPromptsRunThere() async {
        let client = FakeProjectsClient()
        let env = window(client)
        await env.connect()
        await env.newChat(in: "ledger-app")
        #expect(env.navigation.destination == .chat("chat-1"))
        #expect(ChatProjects.shared.workspace(for: "chat-1") == "ledger-app")
        #expect(env.currentWorkspaceID == "ledger-app")
    }

    @Test func movingAChatUpdatesItsPromptsAtOnce() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        await env.connect()
        await env.moveChat("s2", to: "ledger-app")
        #expect(client.chats["s2"] == .some("ledger-app"))
        #expect(ChatProjects.shared.workspace(for: "s2") == "ledger-app")
        #expect(env.toast == "Moved to ledger-app.")
        await env.moveChat("s2", to: nil)
        #expect(env.toast == "Moved to Recents.")
    }

    @Test func aDeletedChatIsHiddenAndComesBackOnUndo() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        await env.connect()
        env.deleteChat("s2", title: "Groceries")
        #expect(env.sidebarSections.recents.isEmpty)
        #expect(env.undo?.message == "Deleted \u{201C}Groceries\u{201D}.")
        env.undoLast()
        #expect(env.sidebarSections.recents.map(\.id) == ["s2"])
        await env.settlePendingUndo()
        #expect(!client.calls.contains { $0.hasPrefix("session.delete") })
    }

    @Test func aDeleteIsSentOnlyAfterTheUndoWindow() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        await env.connect()
        env.deleteChat("s2", title: "Groceries")
        #expect(!client.calls.contains("session.delete s2"))
        await env.settlePendingUndo()
        #expect(client.calls.contains("session.delete s2"))
        #expect(env.undo == nil)
    }

    @Test func aTrashedProjectComesBackOnUndo() async {
        let client = FakeProjectsClient()
        let env = window(client)
        await env.connect()
        await env.trashProject("ledger-app")
        #expect(env.sidebarSections.projects.isEmpty)
        #expect(env.undo?.message == "Moved \u{201C}ledger-app\u{201D} to the Trash.")
        env.undoLast()
        await env.settlePendingUndo()
        #expect(env.sidebarSections.projects.map(\.id) == ["ledger-app"])
        #expect(client.calls.contains("project.restore ledger-app"))
    }

    @Test func renamingAChatGoesToTheBackend() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        await env.connect()
        await env.renameChat("s2", to: "  Weekly shop  ")
        #expect(client.calls.contains("session.rename s2 Weekly shop"))
        await env.renameChat("s2", to: "   ")
        #expect(!client.calls.contains("session.rename s2 "))
    }
}
#endif
