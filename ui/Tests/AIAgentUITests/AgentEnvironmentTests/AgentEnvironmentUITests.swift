import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeTransport: AccessModesTransport, LandingTransport {
    var sent: [(method: String, params: [String: AnyCodable])] = []
    var replies: [String: String] = [:]

    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        sent.append((method, params))
        return replies[method] ?? "{}"
    }

    func sendLandingRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        sent.append((method, params))
        return "{}"
    }
}

@Test @MainActor
func accessModesRefreshAndLooseningAsksTheOwnerFirst() async throws {
    let transport = FakeTransport()
    var asked = 0
    let model = AccessModesModel(transport: transport, ownerAuth: { asked += 1 })
    #expect(model.entry("general").mode == .edit && !model.entry("general").enforced)
    transport.replies["access.list"] = #"{"modes": [{"workspace_id": "general", "mode": "edit", "last_non_full_mode": "edit", "enforced": false, "folder": null}, {"workspace_id": "site", "mode": "read_only", "last_non_full_mode": "read_only", "enforced": true, "folder": "/Users/o/site"}]}"#
    try await model.refresh()
    // A one-folder view (before several folders): that folder, with the workspace's mode.
    #expect(model.modes["site"] == AccessModeEntry(workspaceID: "site", mode: .readOnly, lastNonFull: .readOnly,
                                                   enforced: true, folder: "/Users/o/site",
                                                   folders: [AccessFolder(path: "/Users/o/site", readOnly: false,
                                                                          mode: .readOnly)]))
    #expect(model.modes["general"]?.folders == [])
    transport.replies["access.set"] = #"{"workspace_id": "site", "mode": "full", "last_non_full_mode": "read_only", "enforced": true, "folder": "/Users/o/site"}"#
    try await model.set(.full, workspaceID: "site", folder: nil)
    #expect(asked == 1 && transport.sent.last?.params["owner_authenticated"] != nil)  // loosening
    transport.replies["access.set"] = #"{"workspace_id": "site", "mode": "edit", "last_non_full_mode": "edit", "enforced": true, "folder": "/Users/o/site"}"#
    try await model.set(.edit, workspaceID: "site", folder: nil)
    #expect(asked == 1 && transport.sent.last?.params["owner_authenticated"] == nil)  // tightening: instant
    #expect(model.entry("site").mode == .edit)
}

@Test @MainActor
func noOwnerConfirmationNoLoosening() async {
    let transport = FakeTransport()
    struct Cancelled: Error {}
    let model = AccessModesModel(transport: transport, ownerAuth: { throw Cancelled() })
    await #expect(throws: Cancelled.self) { try await model.set(.full, workspaceID: "general", folder: nil) }
    #expect(transport.sent.isEmpty)  // nothing reached the backend
}

@Test @MainActor
func accessChangedBroadcastsApply() {
    let model = AccessModesModel(transport: FakeTransport(), ownerAuth: {})
    model.apply(changed: ["workspace_id": "site", "mode": "full"])
    #expect(model.entry("site").mode == .full && model.entry("site").enforced)
    #expect(model.entry("site").lastNonFull == .edit)
    model.apply(changed: ["workspace_id": "site", "mode": "read_only"])
    #expect(model.entry("site").lastNonFull == .readOnly)
    model.apply(changed: ["workspace_id": "", "mode": "full"])  // ignored
    model.apply(changed: ["workspace_id": "x", "mode": "root"])  // ignored
    #expect(model.modes["x"] == nil)
    #expect(AccessModesModel.isLoosening(.readOnly, .edit) && !AccessModesModel.isLoosening(.full, .edit))
}

nonisolated(unsafe) private let landedPayload: [String: Any] = [
    "run_id": "run-1", "session_id": "chat-1", "workspace_id": "req-1", "summary": "Changes to your folders: 2 landed",
    "landed": [["root": "/Users/o/p", "relative": "a.txt", "action": "replaced", "undo_token": "land-1"],
               ["root": "/Users/o/p", "relative": "b.txt", "action": "created", "undo_token": "land-2"]],
    "refused": [["root": "/Users/o/p", "relative": ".git/hooks/pre-commit", "reason": "a live git hook"]],
    "conflicts": [["root": "/Users/o/p", "relative": "c.txt", "clone": "/tmp/ws/0"]],
    "more": false,
]

@Test @MainActor
func landingEventsParseAndTheRowSaysWhatLanded() throws {
    let event = try #require(LandingEvent.parse(landedPayload))
    #expect(event.headline == "2 changes landed · 1 conflict · 1 not landed")
    #expect(event.undoTokens == ["land-1", "land-2"])
    #expect(LandingEvent.parse(["run_id": "x"]) == nil)
    var bad = landedPayload
    bad["landed"] = [["root": "/r", "relative": "a", "action": "created", "undo_token": "rm -rf"]]
    #expect(try #require(LandingEvent.parse(bad)).undoTokens.isEmpty)  // only land- tokens
}

@Test @MainActor
func undoReversesNewestFirstAndConflictsResolve() async throws {
    let transport = FakeTransport()
    let store = LandingStore(transport: transport)
    store.observe(IPCSystemEvent(domain: "shell", action: "landed", payload: landedPayload, seq: nil))
    store.observe(IPCSystemEvent(domain: "shell", action: "run", payload: landedPayload, seq: nil))  // not a landing
    let landing = try #require(store.landings(for: "chat-1").first)
    #expect(store.landings(for: "chat-1").count == 1)
    try await store.undo(landing)
    #expect(transport.sent.map(\.method) == ["shell.landing_undo", "shell.landing_undo"])
    #expect(transport.sent.map { $0.params["token"]?.value as? String } == ["land-2", "land-1"])
    #expect(store.landings(for: "chat-1").first?.landed.isEmpty == true)
    try await store.resolve(landing.conflicts[0], in: landing, keepYours: true)
    let resolve = try #require(transport.sent.last)
    #expect(resolve.method == "shell.conflict_resolve" && resolve.params["keep"]?.value as? String == "yours")
    #expect(resolve.params["clone"]?.value as? String == "/tmp/ws/0")
    #expect(store.landings(for: "chat-1").first?.conflicts.isEmpty == true)
}

#if os(macOS)
@Test
func environmentSnapshotNamesBecomeDates() throws {
    let date = try #require(AgentVMRunner.snapshotDate("env-2026-10-27T01-02-03Z.img"))
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    #expect(utc.component(.hour, from: date) == 1 && utc.component(.second, from: date) == 3)
    #expect(AgentVMRunner.snapshotDate("env-2026-10-27T01-02-03Z-2.img") != nil)
    #expect(AgentVMRunner.snapshotDate("notes.txt") == nil)
}

@Test @MainActor
func helperStatesExplainWhatToDo() {
    #expect(AgentEnvironmentModel.state(.needsApproval).detail.contains("Login Items"))
    #expect(AgentEnvironmentModel.state(.on).title == "On")
    #expect(AgentEnvironmentModel.state(.unavailable("x")).detail.contains("x"))
    #expect(SettingsPane.sidebarGroups.flatMap(\.panes).contains(.agentEnvironment))
}
#endif

/// E2: the chat names its workspace on every prompt so the owner's mode there applies to the
/// tools it calls; a prompt built without one stays unbound (today's cards).
@Test
func chatPromptsNameTheirWorkspace() throws {
    let json = try #require(PromptRequest(text: "x", model: "m", workspaceId: AgentWorkspace.general).toJSONString())
    #expect(json.contains("\"workspace_id\":\"general\""))
    let plain = try #require(PromptRequest(text: "x", model: "m").toJSONString())
    #expect(!plain.contains("workspace_id"))
}

/// A run's landings are found by the prompt's request id ("<run id>" or "<run id>.<n>"),
/// since a run has no chat session on the wire.
@Test @MainActor
func landingsAreFoundByTheRunsRequestID() throws {
    let store = LandingStore(transport: FakeTransport())
    func event(_ run: String, session: String, request: String) -> IPCSystemEvent {
        IPCSystemEvent(domain: "shell", action: "landed", payload: [
            "run_id": run, "session_id": session, "request_id": request, "workspace_id": "general",
            "summary": "1 landed", "landed": [["root": "/r", "relative": "a.txt", "action": "created",
                                               "undo_token": "land-1"]],
        ], seq: nil)
    }
    store.observe(event("shell-1", session: "s1", request: "run-abc"))
    store.observe(event("shell-2", session: "s2", request: "run-abc.2"))
    store.observe(event("shell-3", session: "s2", request: "chat-req"))
    let parsed = try #require(store.landings(for: "s1").first)
    #expect(parsed.requestID == "run-abc")
    let forRun = store.landings { $0.requestID == "run-abc" || $0.requestID.hasPrefix("run-abc.") }
    #expect(forRun.map(\.runID) == ["shell-1", "shell-2"])
}

// MARK: - Workspaces with several folders

private let twoFolders = #"{"workspace_id": "site", "mode": "edit", "last_non_full_mode": "edit", "enforced": true, "folder": "/Users/o/site", "folders": [{"path": "/Users/o/site", "read_only": false, "mode": "edit"}, {"path": "/Users/o/reference", "read_only": true, "mode": "read_only"}]}"#

@Test @MainActor
func aWorkspacesFoldersAreReadInOrderWithTheirEffectiveModes() throws {
    let entry = try #require(AccessModesModel.entry(from: AccessModesModel.json(twoFolders)!))
    #expect(entry.folders == [AccessFolder(path: "/Users/o/site", readOnly: false, mode: .edit),
                              AccessFolder(path: "/Users/o/reference", readOnly: true, mode: .readOnly)])
    #expect(entry.folder == "/Users/o/site")
}

@Test @MainActor
func addingAFolderAsksTheOwnerFirstAndSendsExactlyIt() async throws {
    let transport = FakeTransport()
    transport.replies["access.add_folder"] = twoFolders
    var asked = 0
    let model = AccessModesModel(transport: transport, ownerAuth: { asked += 1 })
    try await model.addFolder("/Users/o/reference", to: "site", readOnly: true)
    #expect(asked == 1)
    let call = try #require(transport.sent.last)
    #expect(call.method == "access.add_folder")
    #expect(call.params["workspace_id"]?.value as? String == "site")
    #expect(call.params["folder"]?.value as? String == "/Users/o/reference")
    #expect(call.params["read_only"]?.value as? Bool == true)
    #expect(call.params["owner_authenticated"]?.value as? Bool == true)
    #expect(model.entry("site").folders.count == 2)
}

@Test @MainActor
func aDeclinedTouchIDAddsNothing() async {
    let transport = FakeTransport()
    struct Declined: Error {}
    let model = AccessModesModel(transport: transport, ownerAuth: { throw Declined() })
    await #expect(throws: Declined.self) { try await model.addFolder("/Users/o/x", to: "site") }
    #expect(transport.sent.isEmpty)
}

@Test @MainActor
func removingOrMarkingReadOnlyIsInstantClearingReadOnlyAsks() async throws {
    let transport = FakeTransport()
    transport.replies["access.list"] = #"{"modes": [\#(twoFolders)]}"#
    transport.replies["access.remove_folder"] = twoFolders
    transport.replies["access.set_folder"] = twoFolders
    var asked = 0
    let model = AccessModesModel(transport: transport, ownerAuth: { asked += 1 })
    try await model.refresh()
    try await model.removeFolder("/Users/o/site", from: "site")
    try await model.setFolderReadOnly("/Users/o/site", in: "site", true)
    #expect(asked == 0)
    #expect(transport.sent.map(\.method) == ["access.list", "access.remove_folder", "access.set_folder"])
    #expect(transport.sent.last?.params["owner_authenticated"] == nil)
    try await model.setFolderReadOnly("/Users/o/reference", in: "site", false)  // reference is Read Only
    #expect(asked == 1)
    #expect(transport.sent.last?.params["read_only"]?.value as? Bool == false)
    #expect(transport.sent.last?.params["owner_authenticated"]?.value as? Bool == true)
}

@Test @MainActor
func aChangedBroadcastCarriesTheFolders() {
    let model = AccessModesModel(transport: FakeTransport(), ownerAuth: {})
    model.apply(changed: ["workspace_id": "site", "mode": "edit",
                          "folders": [["path": "/Users/o/site", "read_only": true, "mode": "read_only"]]])
    #expect(model.entry("site").folders == [AccessFolder(path: "/Users/o/site", readOnly: true, mode: .readOnly)])
}

/// Binding a new folder through access.set loosens like addFolder: the owner confirms first
/// (the backend refuses it otherwise). An already-bound folder asks nothing.
@Test @MainActor
func setWithANewFolderAsksTheOwnerFirst() async throws {
    let transport = FakeTransport()
    transport.replies["access.set"] = twoFolders
    var asked = 0
    let model = AccessModesModel(transport: transport, ownerAuth: { asked += 1 })
    try await model.set(.edit, workspaceID: "site", folder: "/Users/o/site")
    #expect(asked == 1)
    #expect(transport.sent.last?.params["owner_authenticated"]?.value as? Bool == true)
    try await model.set(.edit, workspaceID: "site", folder: "/Users/o/site")  // now bound
    #expect(asked == 1)
    #expect(transport.sent.last?.params["owner_authenticated"] == nil)
}

/// Removing a folder whose effective mode is Read Only lifts its protection, so the owner
/// confirms first; removing an editable one stays instant.
@Test @MainActor
func removingAReadOnlyFolderAsksTheOwnerFirst() async throws {
    let transport = FakeTransport()
    transport.replies["access.list"] = #"{"modes": [\#(twoFolders)]}"#
    transport.replies["access.remove_folder"] = twoFolders
    var asked = 0
    let model = AccessModesModel(transport: transport, ownerAuth: { asked += 1 })
    try await model.refresh()
    try await model.removeFolder("/Users/o/reference", from: "site")  // Read Only
    #expect(asked == 1)
    #expect(transport.sent.last?.params["owner_authenticated"]?.value as? Bool == true)
}
