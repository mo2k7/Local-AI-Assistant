import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeAuth: OwnerAuthorizing {
    var answer: Bool
    private(set) var calls = 0
    init(answer: Bool) { self.answer = answer }
    func authorize(reason: String) async -> Bool {
        calls += 1
        return answer
    }
}

private final class CountingPersistence: WorkspacePersisting {
    var stored: [Workspace] = []
    private(set) var saves = 0
    func load() -> [Workspace] { stored }
    func save(_ workspaces: [Workspace]) {
        saves += 1
        stored = workspaces
    }
}

@Suite("Workspace store")
@MainActor
struct WorkspaceStoreTests {
    @Test func generalAlwaysExistsFirstAndReadOnly() {
        let store = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: FakeAuth(answer: true))
        #expect(store.workspaces.first?.id == Workspace.generalID)
        #expect(store.workspaces.first?.name == "General")
        #expect(store.workspaces.first?.mode == .readOnly)
        #expect(store.workspaces.first?.folderPath == nil)
        #expect(store.selectedID == Workspace.generalID)
    }

    @Test func addFolderSlugsUniqueIDs() {
        let store = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: FakeAuth(answer: true))
        let first = store.addFolder("/Users/x/Ledger App")
        let second = store.addFolder("/Users/y/Ledger App")
        #expect(first.id == "ledger-app")
        #expect(second.id == "ledger-app-2")
        #expect(first.name == "Ledger App")
        #expect(first.mode == .edit)
        #expect(store.workspaces.map(\.id) == ["general", "ledger-app", "ledger-app-2"])
    }

    @Test func slugHandlesOddNames() {
        #expect(WorkspaceStore.slug(forFolder: "/a/  Thesis — Research!! ", taken: []) == "thesis-research")
        #expect(WorkspaceStore.slug(forFolder: "/a/!!!", taken: []) == "workspace")
        #expect(WorkspaceStore.slug(forFolder: "/a/general", taken: ["general"]) == "general-2")
        #expect(WorkspaceStore.slug(forFolder: "/a/" + String(repeating: "x", count: 90), taken: []).count == 64)
    }

    @Test func tighteningIsInstantWithoutAuth() async {
        let auth = FakeAuth(answer: false)
        let store = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: auth)
        let ws = store.addFolder("/p/Code")
        let changed = await store.setMode(.readOnly, for: ws.id)
        #expect(changed)
        #expect(store.workspace(ws.id)?.mode == .readOnly)
        #expect(auth.calls == 0)
    }

    @Test func looseningNeedsAuth() async {
        let auth = FakeAuth(answer: true)
        let store = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: auth)
        let changed = await store.setMode(.edit, for: Workspace.generalID)
        #expect(changed)
        #expect(auth.calls == 1)
        #expect(store.workspace(Workspace.generalID)?.mode == .edit)
    }

    @Test func cancelledAuthLeavesModeUnchanged() async {
        let auth = FakeAuth(answer: false)
        let persistence = CountingPersistence()
        let store = WorkspaceStore(persistence: persistence, auth: auth)
        let savesBefore = persistence.saves
        let changed = await store.setMode(.full, for: Workspace.generalID)
        #expect(!changed)
        #expect(store.workspace(Workspace.generalID)?.mode == .readOnly)
        #expect(persistence.saves == savesBefore)
    }

    @Test func fullAccessResetsOnReload() async {
        let persistence = CountingPersistence()
        let store = WorkspaceStore(persistence: persistence, auth: FakeAuth(answer: true))
        let ws = store.addFolder("/p/Code")
        _ = await store.setMode(.full, for: ws.id)
        #expect(store.workspace(ws.id)?.mode == .full)
        #expect(store.workspace(ws.id)?.lastNonFullMode == .edit)
        let reloaded = WorkspaceStore(persistence: persistence, auth: FakeAuth(answer: true))
        #expect(reloaded.workspace(ws.id)?.mode == .edit)
    }

    @Test func roundTripsThroughFilePersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("workspaces.json")
        let store = WorkspaceStore(persistence: FileWorkspacePersistence(url: url), auth: FakeAuth(answer: true))
        _ = store.addFolder("/p/Thesis")
        let reloaded = WorkspaceStore(persistence: FileWorkspacePersistence(url: url), auth: FakeAuth(answer: true))
        #expect(reloaded.workspaces.map(\.id) == ["general", "thesis"])
        #expect(reloaded.workspace("thesis")?.folderPath == "/p/Thesis")
    }

    @Test func modeCopyAndOrder() {
        #expect(WorkspaceAccessMode.readOnly.title == "Read Only")
        #expect(WorkspaceAccessMode.edit.title == "Edit Approved Files")
        #expect(WorkspaceAccessMode.full.title == "Full Access")
        #expect(WorkspaceAccessMode.readOnly.isLoosening(to: .edit))
        #expect(!WorkspaceAccessMode.full.isLoosening(to: .edit))
        #expect(WorkspaceAccessMode.full.rawValue == "full")
        #expect(WorkspaceAccessMode.readOnly.rawValue == "read_only")
    }
}
