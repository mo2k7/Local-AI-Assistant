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
        let chats = ChatProjects()
        env.bindChatProjects(chats)
        await env.connect()
        await env.newChat(in: "ledger-app")
        #expect(env.navigation.destination == .chat("chat-1"))
        #expect(chats.project(for: "chat-1") == "ledger-app")
        // No access engine here, so nothing enforces the project: its chat runs with General's access.
        #expect(env.currentWorkspaceID == Workspace.generalID)
    }

    @Test func movingAChatUpdatesItsPromptsAtOnce() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        let chats = ChatProjects()
        env.bindChatProjects(chats)
        await env.connect()
        await env.moveChat("s2", to: "ledger-app")
        #expect(client.chats["s2"] == .some("ledger-app"))
        #expect(chats.project(for: "s2") == "ledger-app")
        #expect(env.toast == "Moved to ledger-app.")
        await env.moveChat("s2", to: nil)
        #expect(env.toast == "Moved to Recents.")
    }

    // The window's Undo is also Edit › Undo (⌘Z), and VoiceOver hears the toast: the button alone
    // disappears after 8 s and can't be reached from the keyboard.
    @Test func commandZUndoesADeleteThroughTheWindowsUndoManager() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        env.undoManager = undoManager
        await env.connect()
        env.deleteChat("s2", title: "Groceries")
        #expect(undoManager.canUndo)
        #expect(undoManager.undoActionName == "Delete Chat")
        undoManager.undo()
        #expect(env.sidebarSections.recents.map(\.id) == ["s2"])
        #expect(env.undo == nil)
        await env.settlePendingUndo()
        #expect(!client.calls.contains { $0.hasPrefix("session.delete") })
    }

    @Test func commandZUndoesMovingAProjectToTheTrash() async {
        let client = FakeProjectsClient()
        let env = window(client)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        env.undoManager = undoManager
        await env.connect()
        await env.trashProject("ledger-app")
        #expect(undoManager.undoActionName == "Move Project to Trash")
        undoManager.undo()
        await env.settlePendingUndo()
        #expect(client.calls.contains("project.restore ledger-app"))
    }

    @Test func onceAChangeGoesThroughThereIsNothingLeftToUndo() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        env.undoManager = undoManager
        await env.connect()
        env.deleteChat("s2", title: "Groceries")
        await env.settlePendingUndo()
        #expect(client.calls.contains { $0.hasPrefix("session.delete") })
        #expect(!undoManager.canUndo)
    }

    @Test func voiceOverHearsTheUndoToastAndItsShortcut() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        var heard: [String] = []
        env.announce = { heard.append($0) }
        await env.connect()
        env.deleteChat("s2", title: "Groceries")
        #expect(heard == ["Deleted \u{201C}Groceries\u{201D}. Undo with Command-Z."])
    }

    @Test func deleteOnTheSelectedRowInViewAllDeletesWithUndo() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s2", "Groceries", project: nil, at: 9)])
        await env.connect()
        env.deleteSelectedChat(nil)                                       // nothing selected: nothing happens
        #expect(env.undo == nil)
        env.deleteSelectedChat("missing")
        #expect(env.undo == nil)
        env.deleteSelectedChat("s2")
        #expect(env.undo?.message == "Deleted \u{201C}Groceries\u{201D}.")
        #expect(env.sidebarSections.recents.isEmpty)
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

    @Test func failedReloadKeepsTrashedProjectsAndTheirChatsOutOfSearch() async {
        let client = FakeProjectsClient()
        let env = window(client, sessions: [session("s1", "Plan Q3", project: "ledger-app", at: 5)])
        env.announce = { _ in }
        await env.connect()
        await env.trashProject("ledger-app")
        client.failNext = true
        await env.projects?.load()
        #expect(env.projects?.isAvailable == false)
        #expect(env.sidebarSections.projects.isEmpty)
        #expect(env.sidebarSections(matching: "Q3").projects.isEmpty)
        await env.settlePendingUndo()
    }

    @Test func trashingAProjectLeavesItsChatHistoryAndOpenChat() async {
        for destination in [WorkspaceDestination.allChats("ledger-app"), .chat("s1"), .history("ledger-app")] {
            let env = window(FakeProjectsClient(), sessions: [session("s1", "Plan", project: "ledger-app", at: 1)])
            env.bindChatProjects(ChatProjects())
            env.announce = { _ in }
            await env.connect()
            env.navigation.destination = destination
            await env.trashProject("ledger-app")
            #expect(env.navigation.destination == .board(Workspace.generalID))
            await env.settlePendingUndo()
        }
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

// Integrator rulings: a delete the owner made always sticks (closing the window or quitting
// mid-Undo), and a failed delete brings the chat back with a plain-words error.
@MainActor
final class MemoryPendingDeletes: PendingDeletePersisting {
    var saved: [String] = []
    func load() -> [String] { saved }
    func save(_ ids: [String]) { saved = ids }
}

@Suite("Chat deletes always stick")
@MainActor
struct ChatDeleteTests {
    private func env(_ client: FakeProjectsClient, pending: MemoryPendingDeletes, delay: Duration = .seconds(60)) -> WorkspaceEnvironment {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: DeleteAllowAuth())
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                       grantFolder: { _ in }, projects: ProjectsModel(client: client), pendingDeletes: pending)
        env.legacySessions = [SessionListItem(sessionId: "s2", title: "Groceries", memoryMode: .on, updatedAt: 9, status: "active")]
        env.undoDelay = delay
        return env
    }

    @Test func closingTheWindowSendsAPendingDeleteAtOnce() async {
        let client = FakeProjectsClient()
        let window = env(client, pending: MemoryPendingDeletes())
        await window.connect()
        window.deleteChat("s2", title: "Groceries")
        #expect(!client.calls.contains("session.delete s2"))
        await window.flushPendingUndo()
        #expect(client.calls.contains("session.delete s2"))
        #expect(window.undo == nil)
    }

    @Test func aDeleteMadeBeforeAQuitIsSentOnTheNextLaunch() async {
        let client = FakeProjectsClient()
        let pending = MemoryPendingDeletes()
        let before = env(client, pending: pending)
        await before.connect()
        before.deleteChat("s2", title: "Groceries")
        #expect(pending.saved == ["s2"])            // saved the moment it was made
        // The app quits before the Undo window passes; the next launch finishes it.
        let after = env(client, pending: pending)
        await after.connect()
        #expect(client.calls.contains("session.delete s2"))
        #expect(pending.saved.isEmpty)
    }

    @Test func undoForgetsTheSavedDelete() async {
        let client = FakeProjectsClient()
        let pending = MemoryPendingDeletes()
        let window = env(client, pending: pending)
        await window.connect()
        window.deleteChat("s2", title: "Groceries")
        window.undoLast()
        #expect(pending.saved.isEmpty)
        await env(client, pending: pending).connect()
        #expect(!client.calls.contains("session.delete s2"))
    }

    // A delete saved before a quit is retried once at launch. Whatever happens it is then
    // forgotten: a failed retry brings the chat back (it never vanishes later without Undo), and
    // an id for a chat that's gone is dropped quietly.
    @Test func aSavedDeleteThatFailsAtLaunchBringsTheChatBackAndIsNeverRetried() async {
        let client = FakeProjectsClient()
        let pending = MemoryPendingDeletes()
        pending.saved = ["s2"]
        client.failDelete = ["s2"]
        let window = env(client, pending: pending)
        await window.connect()
        #expect(pending.saved.isEmpty)
        #expect(window.sidebarSections.recents.map(\.id) == ["s2"])
        #expect(window.toast == "Couldn\u{2019}t delete \u{201C}Groceries\u{201D}. It\u{2019}s back in the list.")
        await env(client, pending: pending).connect()
        #expect(client.calls.filter { $0 == "session.delete s2" }.count == 1)
    }

    @Test func aSavedDeleteForAChatThatsGoneIsForgottenQuietly() async {
        let client = FakeProjectsClient()
        let pending = MemoryPendingDeletes()
        pending.saved = ["gone-chat"]
        client.failDelete = ["gone-chat"]
        let window = env(client, pending: pending)
        await window.connect()
        #expect(pending.saved.isEmpty)
        #expect(window.toast == nil)
    }

    @Test func savedDeletesAreBounded() async {
        let client = FakeProjectsClient()
        let pending = MemoryPendingDeletes()
        pending.saved = (1...WorkspaceEnvironment.maxPendingDeletes).map { "old-\($0)" }
        let window = env(client, pending: pending, delay: .seconds(60))
        window.deleteChat("s2", title: "Groceries")
        #expect(pending.saved.count == WorkspaceEnvironment.maxPendingDeletes)
        #expect(pending.saved.last == "s2")
        #expect(!pending.saved.contains("old-1"))
    }

    @Test func aFailedDeleteBringsTheChatBackAndSaysSo() async {
        let client = FakeProjectsClient()
        let window = env(client, pending: MemoryPendingDeletes(), delay: .zero)
        await window.connect()
        client.failNext = true
        window.deleteChat("s2", title: "Groceries")
        await window.settlePendingUndo()
        #expect(window.sidebarSections.recents.map(\.id) == ["s2"])
        #expect(window.toast == "Couldn\u{2019}t delete \u{201C}Groceries\u{201D}. It\u{2019}s back in the list.")
    }

    @Test func everyWorkspaceAndChatIsStillThereAfterTheMigration() async {
        let client = FakeProjectsClient()
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: DeleteAllowAuth())
        ["/Users/me/ledger-app", "/Users/me/Thesis", "/Users/me/Recipes", "/Users/me/Taxes 2026"].forEach { _ = workspaces.addFolder($0) }
        let window = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                          grantFolder: { _ in }, projects: ProjectsModel(client: client))
        let chats = (1...30).map { SessionListItem(sessionId: "s\($0)", title: "Chat \($0)", memoryMode: .on, updatedAt: Double($0), status: "active") }
        window.legacySessions = chats
        let workspacesBefore = workspaces.workspaces.count
        await window.connect()
        #expect(workspaces.workspaces.count == workspacesBefore)                       // nothing removed
        #expect(window.projects?.live.count == workspacesBefore - 1)                     // every one but General
        #expect(Set(window.projects?.live.map(\.projectID) ?? []) == Set(workspaces.workspaces.map(\.id)).subtracting(["general"]))
        let sections = window.sidebarSections
        #expect(sections.recentsTotal + sections.projects.reduce(0) { $0 + $1.totalChats } == chats.count)
    }
}

@MainActor
private final class DeleteAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}
