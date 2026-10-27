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

struct AccessModeEntry: Equatable, Sendable {
    let workspaceID: String
    var mode: AgentAccessMode
    var lastNonFull: AgentAccessMode
    /// False until the owner first chooses a mode: nothing is enforced yet ("Not enforced yet").
    var enforced: Bool
    var folder: String?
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

    /// `access.set`: loosening asks the owner first (throws if they don't confirm).
    func set(_ mode: AgentAccessMode, workspaceID: String, folder: String?) async throws {
        var params: [String: AnyCodable] = ["workspace_id": AnyCodable(workspaceID), "mode": AnyCodable(mode.rawValue)]
        if let folder { params["folder"] = AnyCodable(folder) }
        if Self.isLoosening(entry(workspaceID).mode, mode) {
            try await ownerAuth()
            params["owner_authenticated"] = AnyCodable(true)
        }
        let reply = try await transport.sendAccessRPC(method: "access.set", params: params)
        guard let object = Self.json(reply), let updated = Self.entry(from: object) else {
            throw Failure.badReply
        }
        modes[updated.workspaceID] = updated
    }

    /// The `access.changed` broadcast {workspace_id, mode}: another window or launch changed it.
    func apply(changed payload: [String: Any]) {
        guard let workspace = payload["workspace_id"] as? String, !workspace.isEmpty,
              let raw = payload["mode"] as? String, let mode = AgentAccessMode(rawValue: raw) else { return }
        var current = entry(workspace)
        current.mode = mode
        if mode != .full { current.lastNonFull = mode }
        current.enforced = true
        modes[workspace] = current
    }

    static func entry(from view: [String: Any]) -> AccessModeEntry? {
        guard let workspace = view["workspace_id"] as? String, !workspace.isEmpty,
              let raw = view["mode"] as? String, let mode = AgentAccessMode(rawValue: raw) else { return nil }
        let last = (view["last_non_full_mode"] as? String).flatMap(AgentAccessMode.init(rawValue:)) ?? .edit
        return AccessModeEntry(workspaceID: workspace, mode: mode, lastNonFull: last,
                               enforced: view["enforced"] as? Bool ?? false, folder: view["folder"] as? String)
    }

    static func json(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}
