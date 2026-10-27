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
    var refuse: (reason: String, problem: String, holder: String?)?
    private(set) var calls: [String] = []

    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        let id = params["workspace_id"]?.value as? String ?? ""
        let path = params["folder"]?.value as? String ?? ""
        calls.append("\(method) \(path)")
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
        case "access.list":
            return json(["modes": folders.keys.map { view($0) }])
        default: break
        }
        return json(view(id))
    }

    private func view(_ id: String) -> [String: Any] {
        let list = (folders[id] ?? []).map { ["path": $0.path, "read_only": $0.readOnly, "mode": $0.readOnly ? "read_only" : "edit"] }
        return ["workspace_id": id, "mode": "edit", "last_non_full_mode": "edit", "enforced": true,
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
    var granted: [String] = []
    var grantFails: WorkspaceFolderGrantFailure?
    let env: WorkspaceEnvironment

    init() {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: FoldersAuth())
        _ = workspaces.addFolder("/Users/me/ledger-app")
        var me: Harness?
        let access = AccessModesModel(transport: backend, ownerAuth: {
            guard let me, !me.approval.consume() else { return }
            me.prompts += 1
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
        let h = Harness()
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
        let h = Harness()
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
        let h = Harness()
        h.backend.refuse = ("cap", "too_many_folders", nil)
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.prompts == 1)                                          // the grant only
        h.approval.begin(path: "/Users/me/site", project: "ledger-app")
        #expect(!h.approval.consume())
        h.approval.end()
    }

    @Test func readOnlyTightensAtOnceAndClearingItAsksTheOwner() async {
        let h = Harness()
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
        let h = Harness()
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/site")
        let before = h.prompts
        await h.env.removeProjectFolder("ledger-app", path: "/Users/me/site")
        #expect(h.prompts == before)
        #expect(h.env.projectFolders("ledger-app").isEmpty)
        #expect(h.env.toast == "Removed ~/site from the project." || h.env.toast?.hasPrefix("Removed ") == true)
    }

    @Test(arguments: [
        ("locked", "folder_in_use", "thesis", "That folder is already in \u{201C}Thesis\u{201D}. A folder belongs to one project."),
        ("cap", "too_many_folders", nil, "A project holds up to 16 folders."),
        ("invalid_params", "folder_exists", nil, "That folder is already in this project."),
        ("blocked_path", "folder_blocked", nil, WorkspaceFolderGrantFailure.blocked.message),
        ("outside_ceiling", "folder_not_granted", nil, "Not added. Grant the folder first, then try again."),
    ] as [(String, String, String?, String)])
    func everyRefusalSaysWhatHappened(reason: String, problem: String, holder: String?, message: String) async {
        let h = Harness()
        _ = h.env.workspaces.addFolder("/Users/me/Thesis")
        h.backend.refuse = (reason, problem, holder)
        await h.env.addProjectFolder("ledger-app", path: "/Users/me/x")
        #expect(h.env.toast == message)
        #expect(h.env.projectFolders("ledger-app").isEmpty)
    }

    @Test func aBlockedFolderIsRefusedBeforeAnyApproval() async {
        let h = Harness()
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
