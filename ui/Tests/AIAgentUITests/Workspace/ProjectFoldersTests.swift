#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// Projects (Session 4) on Session 5's folders (docs/access-protocol.md): a project holds several
// folders, each can be Read Only (only ever tightening), adding needs the owner once, and every
// refusal says what happened, naming the project that already holds a folder.

@MainActor
private final class FoldersBackend: AccessModesTransport {
    var folders: [String: [(path: String, readOnly: Bool)]] = [:]
    /// A workspace's own mode; one the backend has neither a mode nor folders for is unknown.
    var modes: [String: String] = [:]
    var refuse: (reason: String, problem: String, holder: String?)?
    private(set) var calls: [String] = []
    /// The last params each method was sent, flattened.
    private(set) var sent: [String: [String: String]] = [:]

    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        let id = params["workspace_id"]?.value as? String ?? ""
        let path = params["folder"]?.value as? String ?? ""
        calls.append("\(method) \(path)")
        sent[method] = params.mapValues { "\($0.value)" }
        if method != "access.list", let refuse {
            var data: [String: AnyCodable] = ["folder_problem": AnyCodable(refuse.problem)]
            if let holder = refuse.holder { data["workspace_id"] = AnyCodable(holder) }
            throw IPCRequestError.refused(reason: refuse.reason, message: refuse.problem, data: data)
        }
        switch method {
        case "access.add_folder": folders[id, default: []].append((path, params["read_only"]?.value as? Bool ?? false))
        case "access.remove_folder": folders[id]?.removeAll { $0.path == path }
        case "access.set_folder":
            if let index = folders[id]?.firstIndex(where: { $0.path == path }) {
                folders[id]?[index].readOnly = params["read_only"]?.value as? Bool ?? false
            }
        case "access.set":
            modes[id] = params["mode"]?.value as? String ?? "edit"
            if !path.isEmpty, !(folders[id] ?? []).contains(where: { $0.path == path }) {
                folders[id, default: []].append((path, false))
            }
        case "access.list":
            return json(["modes": Set(folders.keys).union(modes.keys).map { view($0) }])
        default: break
        }
        return json(view(id))
    }

    private func view(_ id: String) -> [String: Any] {
        let mode = modes[id] ?? "edit"
        let list = (folders[id] ?? []).map {
            ["path": $0.path, "read_only": $0.readOnly, "mode": $0.readOnly || mode == "read_only" ? "read_only" : "edit"]
        }
        return ["workspace_id": id, "mode": mode, "last_non_full_mode": mode == "full" ? "edit" : mode,
                "enforced": folders[id] != nil || modes[id] != nil,
                "folder": list.first?["path"] as Any? ?? NSNull(), "folders": list]
    }

    private func json(_ object: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}

@MainActor
private final class FoldersAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private final class Harness {
    let backend = FoldersBackend()
    let approval = OneShotOwnerApproval()
    var prompts = 0
    var declines = false
    var granted: [String] = []
    var grantFails: WorkspaceFolderGrantFailure?
    let env: WorkspaceEnvironment

    /// `bound`: the backend already enforces "ledger-app" (with no folders of its own yet).
    static func make(bound: Bool = true) async -> Harness {
        let h = Harness()
        if bound { h.backend.modes["ledger-app"] = "edit" }
        try? await h.env.access?.refresh()
        return h
    }

    private init() {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: FoldersAuth())
        _ = workspaces.addFolder("/Users/me/ledger-app")
        var me: Harness?
        let access = AccessModesModel(transport: backend, ownerAuth: {
            guard let me, !me.approval.consume() else { return }
            me.prompts += 1
            if me.declines { throw WorkspaceAccessDeclined() }
        })
        env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                   grantFolder: { path in
                                       guard let me else { return }
                                       if let failure = me.grantFails { throw failure }
                                       me.prompts += 1
                                       me.granted.append(path)
                                   }, access: access, folderApproval: approval)
        me = self
    }
}

@Suite("Project folders")
@MainActor
struct ProjectFoldersTests {
    @Test func addingAFolderGrantsItAndAsksTheOwnerOnce() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/ledger-app/docs")
        #expect(h.granted == ["/Users/me/ledger-app/docs"])
        #expect(h.backend.calls.contains("access.add_folder /Users/me/ledger-app/docs"))
        #expect(h.prompts == 1)                                          // the grant's Touch ID covers the add
        #expect(h.env.projectFolders("ledger-app").map(\.path) == ["/Users/me/ledger-app/docs"])
    }

    // The single Touch ID is bound to the exact intent (integrator's condition): the same canonical
    // folder and project, the first add_folder only, never anything else.

    @Test func theApprovalCoversOnlyTheSameFolderAndProjectOnce() {
        let approval = OneShotOwnerApproval(window: .seconds(30))
        #expect(!approval.consume())                                     // nothing armed
        approval.arm(path: "/Users/me/site", project: "ledger-app")
        approval.begin(path: "/Users/me/site", project: "ledger-app")
        #expect(approval.consume())
        #expect(!approval.consume())                                     // used once, then refused
        approval.end()
    }

    @Test func aDifferentFolderOrProjectAsksAgain() {
        let approval = OneShotOwnerApproval()
        approval.arm(path: "/Users/me/site", project: "ledger-app")
        approval.begin(path: "/Users/me/other", project: "ledger-app")
        #expect(!approval.consume())
        approval.end()
        approval.arm(path: "/Users/me/site", project: "ledger-app")
        approval.begin(path: "/Users/me/site", project: "thesis")
        #expect(!approval.consume())
        approval.end()
        approval.begin(path: "/Users/me/site", project: "ledger-app")
        #expect(!approval.consume())                                     // the mismatch used it up
    }

    @Test func theSameFolderSpelledDifferentlyIsTheSameIntent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("approval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Re\u{0301}sume\u{0301}")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let approval = OneShotOwnerApproval()
        approval.arm(path: link.path, project: "ledger-app")
        approval.begin(path: root.appendingPathComponent("R\u{00E9}sum\u{00E9}").path + "/", project: "ledger-app")
        #expect(approval.consume())
    }

    @Test func anExpiredApprovalAsksAgain() {
        let approval = OneShotOwnerApproval(window: .zero)
        approval.arm(path: "/Users/me/site", project: "ledger-app")
        approval.begin(path: "/Users/me/site", project: "ledger-app")
        #expect(!approval.consume())
    }

    @Test func theApprovalNeverCoversClearingReadOnlyOrAnotherLoosening() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", true)
        // A grant arms the approval for one exact add; clearing Read Only right after still asks.
        h.approval.arm(path: "/Users/me/site", project: "ledger-app")
        let before = h.prompts
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", false)
        #expect(h.prompts == before + 1)
        // And the attempt used it up: it can't cover a later add either.
        h.approval.begin(path: "/Users/me/site", project: "ledger-app")
        #expect(!h.approval.consume())
        h.approval.end()
    }

    @Test func aFailedAddStillUsesTheApprovalUp() async {
        let h = await Harness.make()
        h.backend.refuse = ("cap", "too_many_folders", nil)
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.prompts == 1)                                          // the grant only
        h.approval.begin(path: "/Users/me/site", project: "ledger-app")
        #expect(!h.approval.consume())
        h.approval.end()
    }

    @Test func readOnlyTightensAtOnceAndClearingItAsksTheOwner() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        let before = h.prompts
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", true)
        #expect(h.prompts == before)
        #expect(h.env.projectFolders("ledger-app").first?.readOnly == true)
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", false)
        #expect(h.prompts == before + 1)
        #expect(h.env.projectFolders("ledger-app").first?.readOnly == false)
    }

    @Test func removingAFolderIsInstantAndTheProjectCanHaveNone() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        let before = h.prompts
        await h.env.removeProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.prompts == before)                                     // an editable folder: no prompt
        #expect(h.backend.sent["access.remove_folder"]?["owner_authenticated"] == nil)
        #expect(h.env.projectFolders("ledger-app").isEmpty)
        #expect(h.env.toast == "Removed /Users/me/site from the project.")
    }

    // Removing a folder from a project leaves it granted app-wide (the grant isn't revoked), so
    // removing a Read Only folder lifts the project's tightening and General could then change
    // it. That loosens, so the owner confirms it; removing an editable one only narrows the project.
    @Test func removingAReadOnlyFolderAsksTheOwnerOnce() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", true)
        let before = h.prompts
        await h.env.removeProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.prompts == before + 1)
        #expect(h.backend.sent["access.remove_folder"]?["owner_authenticated"] == "true")
        #expect(h.env.projectFolders("ledger-app").isEmpty)
        #expect(h.env.toast == "Removed /Users/me/site from the project.")
    }

    @Test func aCancelledRemovalKeepsTheFolderAndSaysSo() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", true)
        h.declines = true
        await h.env.removeProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(!h.backend.calls.contains("access.remove_folder /Users/me/site"))
        #expect(h.env.projectFolders("ledger-app").map(\.path) == ["/Users/me/site"])
        #expect(h.env.toast == "Not removed. Approval was cancelled.")
    }

    @Test func aCancelledClearOfReadOnlyKeepsItAndSaysSo() async {
        let h = await Harness.make()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", true)
        h.declines = true
        await h.env.setProjectFolderReadOnly("ledger-app", path: "/Users/me/site", false)
        #expect(h.env.projectFolders("ledger-app").first?.readOnly == true)
        #expect(h.env.toast == "Nothing changed. Approval was cancelled.")
    }

    // MARK: A new project (addWorkspace)

    @Test func addingAWorkspaceAsksTheOwnerOnce() async throws {
        let h = await Harness.make()
        let added = await h.env.addWorkspace(folder: "/Users/me/thesis")
        let id = try #require(added?.id)
        // The grant's Touch ID also covers binding that exact folder to this new project.
        #expect(h.prompts == 1)
        #expect(h.backend.sent["access.set"] == ["workspace_id": id, "mode": "edit", "folder": "/Users/me/thesis",
                                                 "owner_authenticated": "true"])
        #expect(h.env.accessEnforced(id))
        #expect(h.env.projectFolders(id).map(\.path) == ["/Users/me/thesis"])
        h.approval.begin(path: "/Users/me/thesis", project: id)
        #expect(!h.approval.consume())                                   // used up
        h.approval.end()
    }

    @Test func aNewWorkspaceOnAnIdTheBackendHoldsReadOnlyStillAsksToLoosen() async throws {
        let h = await Harness.make()
        h.backend.modes["thesis"] = "read_only"
        try await h.env.access?.refresh()
        let added = await h.env.addWorkspace(folder: "/Users/me/thesis")
        #expect(added?.id == "thesis")
        #expect(h.prompts == 2)                                          // the grant, then the loosening
    }

    // An id the backend has no entry for starts from General's mode (Session 5 slice B), so binding
    // a new project at Edit while General is Read Only loosens: the grant's approval can't cover it.
    @Test func aNewWorkspaceWhileGeneralIsReadOnlyStillAsksToLoosen() async {
        let h = await Harness.make()
        h.backend.modes[AgentWorkspace.general] = "read_only"
        try? await h.env.access?.refresh()
        let added = await h.env.addWorkspace(folder: "/Users/me/thesis")
        #expect(added?.id == "thesis")
        #expect(h.prompts == 2)                                          // the grant, then Edit above Read Only
    }

    @Test func aNewWorkspaceWhileGeneralIsFullAsksOnce() async {
        let h = await Harness.make()
        h.backend.modes[AgentWorkspace.general] = "full"
        try? await h.env.access?.refresh()
        _ = await h.env.addWorkspace(folder: "/Users/me/thesis")
        #expect(h.prompts == 1)                                          // unbound runs under Edit, never Full
    }

    @Test func aRefusedBindingAddsNoWorkspaceAndSaysWhy() async {
        let h = await Harness.make()
        h.backend.refuse = ("locked", "folder_in_use", "ledger-app")
        let added = await h.env.addWorkspace(folder: "/Users/me/ledger-app/docs")
        #expect(added == nil)
        #expect(h.env.workspaces.workspaces.map(\.id).sorted() == [Workspace.generalID, "ledger-app"].sorted())
        #expect(h.env.toast == "That folder is already in \u{201C}ledger-app\u{201D}. A folder belongs to one project.")
    }

    @Test func aCancelledBindingAddsNoWorkspace() async {
        let h = await Harness.make()
        h.backend.modes["thesis"] = "read_only"
        try? await h.env.access?.refresh()
        h.declines = true
        let added = await h.env.addWorkspace(folder: "/Users/me/thesis")
        #expect(added == nil)
        #expect(h.env.workspaces.workspace("thesis") == nil)
        #expect(h.env.toast == "Not added. Approval was cancelled.")
    }

    // MARK: A project the backend doesn't enforce yet (registered on the owner's first act)

    @Test func anUnboundProjectListsItsOwnFolder() async {
        let h = await Harness.make(bound: false)
        #expect(!h.env.accessEnforced("ledger-app"))
        #expect(h.env.projectFolders("ledger-app").map(\.path) == ["/Users/me/ledger-app"])
    }

    @Test func anUnboundProjectsChatsNeverGetMoreThanGeneral() async {
        let h = await Harness.make(bound: false)
        let chats = ChatProjects()
        h.env.bindChatProjects(chats)
        var chat = SessionListItem(sessionId: "s1", title: "Plan", memoryMode: .on, updatedAt: 1, status: "active")
        chat.projectID = "ledger-app"
        chats.update([chat])
        h.env.navigation.destination = .chat("s1")
        #expect(chats.workspace(for: "s1") == AgentWorkspace.general)
        #expect(h.env.currentWorkspaceID == Workspace.generalID)
        await h.env.enforceProject("ledger-app")
        #expect(h.env.accessEnforced("ledger-app"))
        #expect(chats.workspace(for: "s1") == "ledger-app")
        #expect(h.env.currentWorkspaceID == "ledger-app")
    }

    @Test func addingAFolderToAnUnboundProjectBindsItsOwnFolderFirst() async {
        let h = await Harness.make(bound: false)
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.prompts == 2)                                          // binding its folder, then the grant
        #expect(h.backend.sent["access.set"]?["folder"] == "/Users/me/ledger-app")
        #expect(h.env.projectFolders("ledger-app").map(\.path) == ["/Users/me/ledger-app", "/Users/me/site"])
    }

    @Test func aCancelledBindingOfAnUnboundProjectGrantsNothing() async {
        let h = await Harness.make(bound: false)
        h.declines = true
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.granted.isEmpty)
        #expect(!h.env.accessEnforced("ledger-app"))
        #expect(h.env.toast == "Not added. Approval was cancelled.")
    }

    @Test(arguments: [
        ("locked", "folder_in_use", "thesis", "That folder is already in \u{201C}Thesis\u{201D}. A folder belongs to one project."),
        ("cap", "too_many_folders", nil, "A project holds up to 16 folders."),
        ("invalid_params", "folder_exists", nil, "That folder is already in this project."),
        ("blocked_path", "folder_blocked", nil, WorkspaceFolderGrantFailure.blocked.message),
        ("outside_ceiling", "folder_not_granted", nil, "Not added. Grant the folder first, then try again."),
    ] as [(String, String, String?, String)])
    func everyRefusalSaysWhatHappened(reason: String, problem: String, holder: String?, message: String) async {
        let h = await Harness.make()
        _ = h.env.workspaces.addFolder("/Users/me/Thesis")
        h.backend.refuse = (reason, problem, holder)
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/x")
        #expect(h.env.toast == message)
        #expect(h.env.projectFolders("ledger-app").isEmpty)
    }

    @Test func aBlockedFolderIsRefusedBeforeAnyApproval() async {
        let h = await Harness.make()
        h.grantFails = .blocked
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/Library/Caches")
        #expect(h.env.toast == WorkspaceFolderGrantFailure.blocked.message)
        #expect(!h.backend.calls.contains { $0.hasPrefix("access.add_folder") })
    }

    @Test func theAccessTextStatesTheMacShellReadGap() {
        #expect(ProjectFolderCopy.readGap == "Until the VM shell replaces it, the Mac shell can still read other granted folders.")
    }
}
#endif
