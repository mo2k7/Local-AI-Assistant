#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 4 binds Session 5's access modes (`access.*`, enforced by the backend for every
// run bound to its workspace) to the toolbar pill and WorkspaceStore, and its landings
// (`shell.landed` with the run's prompt request id) to the run inspector.

/// Plays the backend's `access.*` (adapters/access/ipc.py): list, set (a view back).
@MainActor
private final class FakeAccessBackend: AccessModesTransport {
    var known: [String: (mode: String, folder: String?)] = [:]
    var refuseWith: String?
    private(set) var sets: [[String: String]] = []

    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        switch method {
        case "access.list":
            let views = known.sorted { $0.key < $1.key }.map { view($0.key, $0.value.mode, $0.value.folder) }
            return json(["modes": views])
        case "access.set":
            var flat: [String: String] = [:]
            for (key, value) in params { flat[key] = "\(value.value)" }
            sets.append(flat)
            if let refuseWith { throw IPCRequestError.refused(reason: "outside_ceiling", message: refuseWith) }
            let id = flat["workspace_id"] ?? ""
            known[id] = (flat["mode"] ?? "edit", flat["folder"])
            return json(view(id, known[id]!.mode, known[id]!.folder))
        default:
            throw IPCRequestError.refused(reason: "not_found", message: method)
        }
    }

    private func view(_ id: String, _ mode: String, _ folder: String?) -> [String: Any] {
        var view: [String: Any] = ["workspace_id": id, "mode": mode, "last_non_full_mode": mode == "full" ? "edit" : mode,
                                   "enforced": true]
        if let folder { view["folder"] = folder }
        return view
    }

    private func json(_ object: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}

@MainActor
private final class AccessAuth: OwnerAuthorizing {
    var allow = true
    func authorize(reason: String) async -> Bool { allow }
}

@MainActor
private final class Harness {
    let backend = FakeAccessBackend()
    let localAuth = AccessAuth()
    var ownerAuthCalls = 0
    var ownerAllows = true
    let env: WorkspaceEnvironment
    let ledgerID: String

    init(knownLedgerMode: String? = nil) {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: localAuth)
        ledgerID = workspaces.addFolder("/Users/me/ledger-app").id
        if let knownLedgerMode { backend.known[ledgerID] = (knownLedgerMode, "/Users/me/ledger-app") }
        var harness: Harness?
        let access = AccessModesModel(transport: backend, ownerAuth: {
            harness?.ownerAuthCalls += 1
            guard harness?.ownerAllows == true else { throw WorkspaceAccessDeclined() }
        })
        env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                   grantFolder: { _ in }, access: access)
        harness = self
        env.navigation.destination = .board(ledgerID)
    }
}

@Suite("Session 5 bindings: access modes, landings")
@MainActor
struct AccessBindingTests {
    @Test func theBackendsModeShowsInThePillAndTheStore() async {
        let h = Harness(knownLedgerMode: "read_only")
        await h.env.connect()
        #expect(h.env.accessMode(h.ledgerID) == .readOnly)
        #expect(h.env.accessEnforced(h.ledgerID))
        #expect(h.env.workspaces.workspace(h.ledgerID)?.mode == .readOnly)
        #expect(h.backend.sets.isEmpty)
    }

    // Binding a folder the backend doesn't have loosens (its runs may then change it), so the
    // backend takes it only with the owner's confirmation (Session 5 slice A). Launch never asks:
    // an unknown project stays unbound, so today's cards apply (it fails closed), until the
    // owner's first act on it binds it with one confirmation.
    @Test func launchNeverAsksAndAnUnknownProjectStaysUnbound() async {
        let h = Harness()
        await h.env.connect()
        #expect(h.backend.sets.isEmpty)
        #expect(h.ownerAuthCalls == 0)
        #expect(!h.env.accessEnforced(h.ledgerID))
        #expect(h.env.projectFolders(h.ledgerID).map(\.path) == ["/Users/me/ledger-app"])
    }

    @Test func enforcingAProjectBindsItsFolderAndModeWithOneConfirmation() async {
        let h = Harness()
        await h.env.connect()
        await h.env.enforceProject(h.ledgerID)
        #expect(h.backend.sets == [["workspace_id": h.ledgerID, "mode": "edit", "folder": "/Users/me/ledger-app",
                                    "owner_authenticated": "true"]])
        #expect(h.ownerAuthCalls == 1)
        #expect(h.env.accessEnforced(h.ledgerID))
    }

    @Test func theOwnersFirstModeChoiceBindsTheProjectWithOneConfirmation() async {
        let h = Harness()
        await h.env.connect()
        await h.env.setMode(.readOnly)
        #expect(h.ownerAuthCalls == 1)
        #expect(h.backend.sets == [["workspace_id": h.ledgerID, "mode": "read_only", "folder": "/Users/me/ledger-app",
                                    "owner_authenticated": "true"]])
        #expect(h.env.accessEnforced(h.ledgerID))
        #expect(h.env.accessMode(h.ledgerID) == .readOnly)
    }

    @Test func aDeclinedRegistrationLeavesTheProjectUnbound() async {
        let h = Harness()
        h.ownerAllows = false
        await h.env.connect()
        await h.env.enforceProject(h.ledgerID)
        #expect(h.backend.sets.isEmpty)
        #expect(!h.env.accessEnforced(h.ledgerID))
        #expect(h.env.toast == "Nothing changed. Touch ID didn\u{2019}t go through.")
    }

    @Test func aViewFromBeforeSeveralFoldersKeepsItsFolderKnown() async {
        // The one-folder view: re-sending its folder is not a new folder, so tightening
        // asks nothing.
        let h = Harness(knownLedgerMode: "edit")
        await h.env.connect()
        #expect(h.env.access?.entry(h.ledgerID).folders.map(\.path) == ["/Users/me/ledger-app"])
        await h.env.setMode(.readOnly)
        #expect(h.ownerAuthCalls == 0)
    }

    @Test func generalFollowsTheBackendBecauseTheChatSharesIt() async {
        let h = Harness(knownLedgerMode: "edit")
        #expect(h.env.workspaces.workspace(Workspace.generalID)?.mode == .readOnly)
        await h.env.connect()
        #expect(!h.backend.sets.contains { $0["workspace_id"] == Workspace.generalID })
        #expect(h.env.accessMode(Workspace.generalID) == .edit)
        #expect(h.env.workspaces.workspace(Workspace.generalID)?.mode == .edit)
    }

    @Test func looseningAsksForTouchIDOnceAndTighteningNever() async {
        let h = Harness(knownLedgerMode: "edit")
        await h.env.connect()
        await h.env.setMode(.full)
        #expect(h.ownerAuthCalls == 1)
        #expect(h.backend.sets.last?["mode"] == "full")
        #expect(h.backend.sets.last?["owner_authenticated"] == "true")
        #expect(h.env.accessMode(h.ledgerID) == .full)
        #expect(h.env.workspaces.workspace(h.ledgerID)?.mode == .full)
        await h.env.setMode(.readOnly)
        #expect(h.ownerAuthCalls == 1)
        #expect(h.backend.sets.last?["mode"] == "read_only")
        #expect(h.backend.sets.last?["owner_authenticated"] == nil)
        #expect(h.env.workspaces.workspace(h.ledgerID)?.mode == .readOnly)
    }

    @Test func aDeclinedTouchIDChangesNothing() async {
        let h = Harness(knownLedgerMode: "edit")
        await h.env.connect()
        h.ownerAllows = false
        await h.env.setMode(.full)
        #expect(h.backend.sets.isEmpty)
        #expect(h.env.accessMode(h.ledgerID) == .edit)
        #expect(h.env.workspaces.workspace(h.ledgerID)?.mode == .edit)
        #expect(h.env.toast == "Nothing changed. Touch ID didn’t go through.")
    }

    @Test func aRefusalChangesNothingAndSaysWhy() async {
        let h = Harness(knownLedgerMode: "edit")
        await h.env.connect()
        h.backend.refuseWith = "folder must be a granted folder (grant it first)"
        await h.env.setMode(.readOnly)
        #expect(h.env.accessMode(h.ledgerID) == .edit)
        #expect(h.env.workspaces.workspace(h.ledgerID)?.mode == .edit)
        #expect(h.env.toast == "Nothing changed. folder must be a granted folder (grant it first)")
    }

    @Test func aChangeMadeElsewhereReachesThePillAndTheStore() async {
        let h = Harness(knownLedgerMode: "edit")
        await h.env.connect()
        WorkspaceAccessEvents.sink = { [weak env = h.env] payload in env?.receiveAccess(payload) }
        defer { WorkspaceAccessEvents.sink = nil }
        WorkspaceAccessEvents.observe(IPCSystemEvent(domain: "access", action: "changed",
                                                     payload: ["workspace_id": h.ledgerID, "mode": "read_only"], seq: 4))
        WorkspaceAccessEvents.observe(IPCSystemEvent(domain: "shell", action: "changed",
                                                     payload: ["workspace_id": h.ledgerID, "mode": "full"], seq: 5))
        #expect(h.env.accessMode(h.ledgerID) == .readOnly)
        #expect(h.env.workspaces.workspace(h.ledgerID)?.mode == .readOnly)
    }

    @Test func addingAWorkspaceRegistersItsGrantedFolder() async {
        let h = Harness(knownLedgerMode: "edit")
        await h.env.connect()
        let added = await h.env.addWorkspace(folder: "/Users/me/thesis")
        let id = try! #require(added?.id)
        // Binding a new folder loosens, so the owner confirms it (Session 5's security review).
        #expect(h.backend.sets.last == ["workspace_id": id, "mode": "edit", "folder": "/Users/me/thesis",
                                        "owner_authenticated": "true"])
        #expect(h.env.accessEnforced(id))
    }

    @Test func withoutTheAccessEngineThePillKeepsTheLocalMode() async {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AccessAuth())
        let id = workspaces.addFolder("/Users/me/ledger-app").id
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces, grantFolder: { _ in })
        env.navigation.destination = .board(id)
        await env.setMode(.readOnly)
        #expect(env.accessMode(id) == .readOnly)
        #expect(!env.accessEnforced(id))
    }

    // MARK: Landings

    private static let run = "run-" + String(repeating: "c", count: 32)

    private static func landing(_ shellRun: String, request: String, undo: String = "land-1") -> LandingEvent {
        LandingEvent.parse(["run_id": shellRun, "request_id": request, "session_id": "s-1", "workspace_id": "ledger-app",
                            "summary": "Edited 1 file", "landed": [["root": "/Users/me/ledger-app", "relative": "README.md",
                                                                   "action": "modified", "undo_token": undo]],
                            "conflicts": [["root": "/Users/me/ledger-app", "relative": "notes.md",
                                           "clone": "/tmp/clone/notes.md"]]])!
    }

    @Test func aRunsLandingsAreFoundByItsPromptRequestID() {
        let store = LandingStore()
        store.record(Self.landing("shell-1", request: Self.run))
        store.record(Self.landing("shell-2", request: Self.run + ".2"))
        store.record(Self.landing("shell-3", request: "run-" + String(repeating: "d", count: 32)))
        store.record(Self.landing("shell-4", request: ""))
        #expect(RunLandingsSection.landings(for: Self.run, in: store).map(\.runID) == ["shell-1", "shell-2"])
    }

    @Test func theInspectorShowsARunsLandingsInBothThemes() throws {
        let store = LandingStore()
        store.record(Self.landing("shell-1", request: Self.run))
        let view = RunLandingsSection(runID: Self.run, store: store).frame(width: 420)
        let shots = WorkspaceRender.allModes(view, name: "run-landings")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
