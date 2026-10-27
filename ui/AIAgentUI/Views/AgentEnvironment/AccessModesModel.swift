import Foundation
import Observation

/// The owner's access mode for one workspace (agent environment, Phase E; backend
/// `access.*`, docs/superpowers/specs/2026-10-26-agent-environment-design.md).
enum AgentAccessMode: String, CaseIterable, Sendable {
    case readOnly = "read_only", edit, full

    /// Toward Full is loosening (owner auth); toward Read Only is tightening (instant).
    var rank: Int {
        switch self {
        case .readOnly: return 0
        case .edit: return 1
        case .full: return 2
        }
    }

    var title: String {
        switch self {
        case .readOnly: return "Read Only"
        case .edit: return "Edit"
        case .full: return "Full Access"
        }
    }
}

/// Workspace ids the app knows. The chat belongs to `general` (as runs do by default);
/// project workspaces carry their own ids.
enum AgentWorkspace {
    static let general = "general"
}

/// One of a workspace's folders: its own Read Only only ever tightens the workspace's mode.
struct AccessFolder: Equatable, Sendable {
    let path: String
    var readOnly: Bool
    /// The effective mode here: the workspace's, or Read Only when the folder is.
    var mode: AgentAccessMode
}

struct AccessModeEntry: Equatable, Sendable {
    let workspaceID: String
    var mode: AgentAccessMode
    var lastNonFull: AgentAccessMode
    /// False until the owner first chooses a mode: nothing is enforced yet ("Not enforced yet").
    var enforced: Bool
    /// The first folder (the primary), for callers that predate several folders.
    var folder: String?
    /// Every folder, in the order they were added.
    var folders: [AccessFolder] = []
}

/// Sends the `access.*` RPCs (IPCClient in the app; a fake in tests).
@MainActor
protocol AccessModesTransport: AnyObject {
    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String
}

extension IPCClient: AccessModesTransport {
    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        try await sendAgentEnvironmentRPC(method: method, params: params)
    }
}

/// Every workspace's mode, kept in step with the backend. Loosening asks the owner first
/// (`ownerAuth`: Touch ID or the login password) and only then sends
/// `owner_authenticated: true`; tightening never asks. The workspace pill (Session 4's
/// WorkspaceToolbar) binds to this.
@MainActor
@Observable
final class AccessModesModel {
    enum Failure: Error, Equatable {
        case badReply, refused(String)
    }

    private(set) var modes: [String: AccessModeEntry] = [:]
    private let transport: AccessModesTransport
    private let ownerAuth: @MainActor () async throws -> Void

    init(transport: AccessModesTransport, ownerAuth: @escaping @MainActor () async throws -> Void) {
        self.transport = transport
        self.ownerAuth = ownerAuth
        modes[AgentWorkspace.general] = AccessModeEntry(workspaceID: AgentWorkspace.general, mode: .edit,
                                                        lastNonFull: .edit, enforced: false)
    }

    static func isLoosening(_ from: AgentAccessMode, _ to: AgentAccessMode) -> Bool { to.rank > from.rank }

    /// The mode a workspace has now (its default until the backend says otherwise).
    func entry(_ workspaceID: String) -> AccessModeEntry {
        modes[workspaceID] ?? AccessModeEntry(workspaceID: workspaceID, mode: .edit, lastNonFull: .edit,
                                              enforced: false)
    }

    /// `access.list`.
    func refresh() async throws {
        let reply = try await transport.sendAccessRPC(method: "access.list", params: [:])
        guard let object = Self.json(reply), let list = object["modes"] as? [[String: Any]] else {
            throw Failure.badReply
        }
        var next: [String: AccessModeEntry] = [:]
        for view in list {
            if let entry = Self.entry(from: view) { next[entry.workspaceID] = entry }
        }
        if next["general"] == nil { next["general"] = entry("general") }
        modes = next
    }

    /// `access.set`: loosening asks the owner first (throws if they don't confirm), and so
    /// does binding a folder the workspace doesn't have yet (adding a folder loosens).
    func set(_ mode: AgentAccessMode, workspaceID: String, folder: String?) async throws {
        var params: [String: AnyCodable] = ["workspace_id": AnyCodable(workspaceID), "mode": AnyCodable(mode.rawValue)]
        if let folder { params["folder"] = AnyCodable(folder) }
        let newFolder = folder.map { path in !entry(workspaceID).folders.contains { $0.path == path } } ?? false
        if Self.isLoosening(entry(workspaceID).mode, mode) || newFolder {
            try await ownerAuth()
            params["owner_authenticated"] = AnyCodable(true)
        }
        let reply = try await transport.sendAccessRPC(method: "access.set", params: params)
        guard let object = Self.json(reply), let updated = Self.entry(from: object) else {
            throw Failure.badReply
        }
        modes[updated.workspaceID] = updated
    }

    /// `access.add_folder`: adding a folder always loosens, so the owner confirms first.
    func addFolder(_ path: String, to workspaceID: String, readOnly: Bool = false) async throws {
        try await ownerAuth()
        try await send("access.add_folder", ["workspace_id": AnyCodable(workspaceID), "folder": AnyCodable(path),
                                             "read_only": AnyCodable(readOnly), "owner_authenticated": AnyCodable(true)])
    }

    /// `access.remove_folder`: instant for an editable folder; a Read Only one (its own flag or
    /// a Read Only workspace) asks the owner first, since removing it lifts that protection.
    func removeFolder(_ path: String, from workspaceID: String) async throws {
        var params: [String: AnyCodable] = ["workspace_id": AnyCodable(workspaceID), "folder": AnyCodable(path)]
        if entry(workspaceID).folders.first(where: { $0.path == path })?.mode == .readOnly {
            try await ownerAuth()
            params["owner_authenticated"] = AnyCodable(true)
        }
        try await send("access.remove_folder", params)
    }

    /// `access.set_folder`: marking a folder Read Only is instant; clearing it asks the owner first.
    func setFolderReadOnly(_ path: String, in workspaceID: String, _ readOnly: Bool) async throws {
        var params: [String: AnyCodable] = ["workspace_id": AnyCodable(workspaceID), "folder": AnyCodable(path),
                                            "read_only": AnyCodable(readOnly)]
        let wasReadOnly = entry(workspaceID).folders.first { $0.path == path }?.readOnly ?? true
        if wasReadOnly && !readOnly {
            try await ownerAuth()
            params["owner_authenticated"] = AnyCodable(true)
        }
        try await send("access.set_folder", params)
    }

    private func send(_ method: String, _ params: [String: AnyCodable]) async throws {
        let reply = try await transport.sendAccessRPC(method: method, params: params)
        guard let object = Self.json(reply), let updated = Self.entry(from: object) else {
            throw Failure.badReply
        }
        modes[updated.workspaceID] = updated
    }

    /// The `access.changed` broadcast {workspace_id, mode, folders}: another window or launch
    /// changed it.
    func apply(changed payload: [String: Any]) {
        guard let workspace = payload["workspace_id"] as? String, !workspace.isEmpty,
              let raw = payload["mode"] as? String, let mode = AgentAccessMode(rawValue: raw) else { return }
        var current = entry(workspace)
        current.mode = mode
        if mode != .full { current.lastNonFull = mode }
        current.enforced = true
        if let folders = payload["folders"] as? [[String: Any]] {
            current.folders = Self.folders(from: folders)
            current.folder = current.folders.first?.path
        }
        modes[workspace] = current
    }

    static func entry(from view: [String: Any]) -> AccessModeEntry? {
        guard let workspace = view["workspace_id"] as? String, !workspace.isEmpty,
              let raw = view["mode"] as? String, let mode = AgentAccessMode(rawValue: raw) else { return nil }
        let last = (view["last_non_full_mode"] as? String).flatMap(AgentAccessMode.init(rawValue:)) ?? .edit
        var folders = folders(from: view["folders"] as? [[String: Any]] ?? [])
        if view["folders"] == nil, let only = view["folder"] as? String, only.hasPrefix("/") {
            // A view from before several folders: its one folder, editable as the workspace.
            folders = [AccessFolder(path: only, readOnly: false, mode: mode)]
        }
        return AccessModeEntry(workspaceID: workspace, mode: mode, lastNonFull: last,
                               enforced: view["enforced"] as? Bool ?? false,
                               folder: folders.first?.path ?? view["folder"] as? String, folders: folders)
    }

    /// Folders from a view; an entry missing a field is skipped, never guessed.
    static func folders(from list: [[String: Any]]) -> [AccessFolder] {
        list.compactMap { item in
            guard let path = item["path"] as? String, path.hasPrefix("/"), let readOnly = item["read_only"] as? Bool,
                  let mode = (item["mode"] as? String).flatMap(AgentAccessMode.init(rawValue:)) else { return nil }
            return AccessFolder(path: path, readOnly: readOnly, mode: mode)
        }
    }

    static func json(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}
