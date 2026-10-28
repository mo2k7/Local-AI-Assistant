#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Plays the backend's project.* and session project requests (docs/projects-protocol.md).
@MainActor
final class FakeProjectsClient: ProjectsClient {
    var projects: [String: ProjectWire] = [:]
    var versions: [String: [ProjectInstructionsWire]] = [:]
    var chats: [String: String?] = [:]
    var failNext = false
    /// session.delete fails for these ids (the backend is unreachable, or the chat is gone).
    var failDelete: Set<String> = []
    private(set) var calls: [String] = []
    private var clock = 100

    struct Down: Error {}

    private func tick() -> Int { clock += 1; return clock }
    private func check(_ call: String) throws {
        calls.append(call)
        if failNext { failNext = false; throw Down() }
    }
    private func put(_ id: String, name: String? = nil, instructions: ProjectInstructionsWire?? = .none,
                     trashed: Int?? = .none) -> ProjectWire {
        let old = projects[id]
        let wire = ProjectWire(projectID: id, name: name ?? old?.name ?? id, createdMs: old?.createdMs ?? tick(),
                               updatedMs: tick(), trashedMs: trashed ?? old?.trashedMs,
                               instructions: instructions ?? old?.instructions)
        projects[id] = wire
        return wire
    }

    func listProjects(includeTrashed: Bool) async throws -> [ProjectWire] {
        try check("project.list")
        return projects.values.filter { includeTrashed || $0.trashedMs == nil }.sorted { $0.projectID < $1.projectID }
    }
    func createProject(id: String, name: String) async throws -> ProjectWire {
        try check("project.create \(id) \(name)")
        if projects[id] != nil { throw Down() }
        return put(id, name: name)
    }
    func renameProject(id: String, name: String) async throws -> ProjectWire {
        try check("project.rename \(id) \(name)"); return put(id, name: name)
    }
    func setInstructions(id: String, text: String) async throws -> ProjectWire {
        try check("project.set_instructions \(id)")
        let version = ProjectInstructionsWire(text: text, version: (versions[id]?.first?.version ?? 0) + 1, savedMs: tick())
        versions[id, default: []].insert(version, at: 0)
        return put(id, instructions: .some(version))
    }
    func instructionsHistory(id: String) async throws -> [ProjectInstructionsWire] {
        try check("project.instructions_history \(id)"); return versions[id] ?? []
    }
    func trashProject(id: String) async throws -> ProjectWire {
        try check("project.trash \(id)"); return put(id, trashed: .some(tick()))
    }
    func restoreProject(id: String) async throws -> ProjectWire {
        try check("project.restore \(id)"); return put(id, trashed: .some(nil))
    }
    func createChat(title: String?, projectID: String?) async throws -> String {
        try check("session.create \(projectID ?? "-")")
        let id = "chat-\(chats.count + 1)"
        chats[id] = projectID
        return id
    }
    func setChatProject(sessionID: String, projectID: String?) async throws {
        try check("session.set_project \(sessionID) \(projectID ?? "-")")
        chats[sessionID] = projectID
    }
    func renameChat(sessionID: String, title: String) async throws {
        try check("session.rename \(sessionID) \(title)")
    }
    func deleteChat(sessionID: String) async throws {
        try check("session.delete \(sessionID)")
        if failDelete.contains(sessionID) { throw Down() }
        chats.removeValue(forKey: sessionID)
    }
}

@MainActor
private final class ProjectsAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@Suite("Projects model")
@MainActor
struct ProjectsModelTests {
    private func workspaces(_ folders: [String]) -> WorkspaceStore {
        let store = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: ProjectsAllowAuth())
        folders.forEach { _ = store.addFolder($0) }
        return store
    }

    @Test func everyExistingWorkspaceBecomesAProjectOnceAndGeneralNever() async {
        let client = FakeProjectsClient()
        let model = ProjectsModel(client: client)
        let store = workspaces(["/Users/me/ledger-app", "/Users/me/Thesis"])
        await model.load()
        #expect(await model.migrate(workspaces: store.workspaces) == 2)
        #expect(model.live.map(\.projectID).sorted() == ["ledger-app", "thesis"])
        #expect(model.project("thesis")?.name == "Thesis")
        #expect(!client.calls.contains { $0.contains("general") })
        // A second launch creates nothing; an existing project keeps its own name.
        _ = try? await client.renameProject(id: "thesis", name: "My Thesis")
        await model.load()
        #expect(await model.migrate(workspaces: store.workspaces) == 0)
        #expect(model.project("thesis")?.name == "My Thesis")
    }

    @Test func aTrashedProjectIsNotRecreatedByTheMigration() async {
        let client = FakeProjectsClient()
        let model = ProjectsModel(client: client)
        let store = workspaces(["/Users/me/ledger-app"])
        await model.load()
        _ = await model.migrate(workspaces: store.workspaces)
        #expect(await model.trash("ledger-app"))
        #expect(model.live.isEmpty)
        await model.load()
        #expect(await model.migrate(workspaces: store.workspaces) == 0)
        await model.restore("ledger-app")
        #expect(model.live.map(\.projectID) == ["ledger-app"])
    }

    @Test func instructionsSaveAsVersionsAndAnOldOneCanBeRestored() async {
        let client = FakeProjectsClient()
        let model = ProjectsModel(client: client)
        _ = await model.create(name: "Ledger", id: "ledger-app")
        #expect(await model.saveInstructions("ledger-app", text: "Be brief."))
        #expect(await model.saveInstructions("ledger-app", text: "Be thorough."))
        let history = await model.history("ledger-app")
        #expect(history.map(\.version) == [2, 1])
        #expect(await model.saveInstructions("ledger-app", text: history[1].text))
        #expect(model.project("ledger-app")?.instructions?.text == "Be brief.")
        #expect(model.project("ledger-app")?.instructions?.version == 3)
    }

    @Test func chatsStartInAProjectAndMoveInAndOut() async {
        let client = FakeProjectsClient()
        let model = ProjectsModel(client: client)
        #expect(await model.newChat(in: "ledger-app") == "chat-1")
        #expect(client.chats["chat-1"] == .some("ledger-app"))
        #expect(await model.newChat(in: nil) == "chat-2")
        #expect(await model.move(chat: "chat-2", to: "thesis"))
        #expect(client.chats["chat-2"] == .some("thesis"))
        #expect(await model.move(chat: "chat-2", to: nil))
        #expect(client.chats["chat-2"] == .some(nil))
    }

    @Test func aFailureSaysSoAndChangesNothing() async {
        let client = FakeProjectsClient()
        let model = ProjectsModel(client: client)
        _ = await model.create(name: "Ledger", id: "ledger-app")
        client.failNext = true
        #expect(!(await model.saveInstructions("ledger-app", text: "x")))
        #expect(model.lastError == "Couldn't save the instructions. Nothing changed.")
        client.failNext = true
        #expect(!(await model.move(chat: "chat-1", to: "ledger-app")))
        #expect(model.lastError == "Couldn't move that chat. It stays where it was.")
        client.failNext = true
        await model.load()
        #expect(!model.isAvailable)
    }

    @Test func aNewProjectsIdComesFromItsName() {
        #expect(ProjectsModel.newID(for: "Ledger App", taken: []) == "ledger-app")
        #expect(ProjectsModel.newID(for: "Ledger App", taken: ["ledger-app"]) == "ledger-app-2")
        #expect(ProjectsModel.newID(for: "General", taken: []) == "general-project")
        #expect(ProjectsModel.newID(for: "!!!", taken: []) == "project")
    }
}
#endif
