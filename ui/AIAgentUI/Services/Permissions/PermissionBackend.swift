//
//  PermissionBackend.swift
//  AIAgentUI
//
//  Where `PermissionStore` reads and writes. The backend is the only source of truth
//  for grants, levels and folders (CONFLICTS C4, C10, C14); nothing here persists
//  anything on the Mac.
//
//  Live today:  Always Allow rules = the shell allow store (`shell.allow_list`,
//               `shell.allow_remove`), exact command strings only.
//  Not yet:     per-action levels (BACKEND.md R2), rule metadata / expiry (R3) and
//               folders (R10). Those methods are `STUB(T01)` and throw `.unavailable`.
//

import CryptoKit
import Foundation

/// Why a permission call didn't happen.
enum PermissionError: Error, Equatable, Sendable {
    /// Loosening needs Touch ID or the login password first. The app's check is early
    /// feedback only: the backend enforces it (it gets `owner_authenticated`).
    case needsTouchID(ToolAction.ID)
    /// High-risk actions can be Ask First or Never, never Allow (shared rules).
    case highRiskCannotBeAllow(ToolAction.ID)
    /// Unknown action id.
    case unknownAction(ToolAction.ID)
    /// The backend has no IPC for this yet; the UI shows an honest unavailable state.
    case unavailable(String)
    /// The backend refused or the call failed.
    case backend(String)
}

@MainActor
protocol PermissionBackend: AnyObject {
    /// Levels the backend reports, keyed by `ToolAction.id`.
    func loadLevels() async throws -> [ToolAction.ID: PermissionLevel]
    /// The backend enforces the floor (high-risk never Allow, loosening needs owner auth).
    func setLevel(_ level: PermissionLevel, for action: ToolAction.ID, ownerAuthenticated: Bool) async throws

    func loadRules() async throws -> [AlwaysAllowRule]
    func removeRule(_ rule: AlwaysAllowRule) async throws
    func setRemoveIfUnused(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule) async throws

    func loadFolders() async throws -> [FolderAccess]
    func setFolderMode(_ mode: FolderAccess.Mode, for path: String, ownerAuthenticated: Bool) async throws
    func addFolder(_ path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool) async throws
    func removeFolder(_ path: String) async throws
}

// MARK: - Live

/// Talks to the real backend through the IPC that exists today.
@MainActor
final class LivePermissionBackend: PermissionBackend {
    static let unavailableMessage = "This setting isn’t available from the app yet."

    private let shell: any ShellAllowListing

    init(shell: any ShellAllowListing) {
        self.shell = shell
    }

    // STUB(T01): no per-action levels IPC (BACKEND.md R2 `permissions.list`).
    func loadLevels() async throws -> [ToolAction.ID: PermissionLevel] {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    // STUB(T01): no per-action levels IPC (BACKEND.md R2 `permissions.set`).
    func setLevel(_ level: PermissionLevel, for action: ToolAction.ID, ownerAuthenticated: Bool) async throws {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    func loadRules() async throws -> [AlwaysAllowRule] {
        do {
            return try await shell.shellAllowList().map(Self.rule(forShellCommand:))
        } catch {
            throw Self.permissionError(for: error)
        }
    }

    func removeRule(_ rule: AlwaysAllowRule) async throws {
        guard rule.tool == .shell else {
            // STUB(T01): only shell rules exist in the backend today (BACKEND.md R3).
            throw PermissionError.unavailable(Self.unavailableMessage)
        }
        do {
            try await shell.shellAllowRemove(rule.target)
        } catch {
            throw Self.permissionError(for: error)
        }
    }

    // STUB(T01): the allow store has no expiry (BACKEND.md R3 `shell.allow_update`).
    func setRemoveIfUnused(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule) async throws {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    // STUB(T01): folders come from env `allowed_roots` at startup only (BACKEND.md R10 `folders.list`).
    func loadFolders() async throws -> [FolderAccess] {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    // STUB(T01): no folder IPC (BACKEND.md R10; a mode change would be `folders.add` with the new mode).
    func setFolderMode(_ mode: FolderAccess.Mode, for path: String, ownerAuthenticated: Bool) async throws {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    // STUB(T01): no folder IPC (BACKEND.md R10 `folders.add`).
    func addFolder(_ path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool) async throws {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    // STUB(T01): no folder IPC (BACKEND.md R10 `folders.remove`).
    func removeFolder(_ path: String) async throws {
        throw PermissionError.unavailable(Self.unavailableMessage)
    }

    // MARK: Mapping

    /// One exact allowed command. The store has no origin, use count, last use or expiry
    /// (R3), so those read as honest defaults; it matches the command in any folder.
    static func rule(forShellCommand command: String) -> AlwaysAllowRule {
        AlwaysAllowRule(
            id: stableID(for: "shell|" + command),
            tool: .shell,
            verb: "Run",
            target: command,
            scope: "in any folder",
            origin: "Approved from a card",
            uses: 0,
            lastUsed: nil,
            removeIfUnused: .never
        )
    }

    /// Same command → same id across reloads (SwiftUI identity, the Settings pulse).
    static func stableID(for text: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(text.utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version 5-style
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// "method not found" means the running backend predates the handler: unavailable.
    static func permissionError(for error: Error) -> PermissionError {
        if let error = error as? PermissionError { return error }
        if case IPCRequestError.backend(let message, let code) = error,
           code == -32601 || message.localizedCaseInsensitiveContains("method not found") {
            return .unavailable(unavailableMessage)
        }
        return .backend(error.localizedDescription)
    }
}

// MARK: - In-memory (Previews and tests)

#if DEBUG
/// In-memory backend for Previews and tests. It applies the same floor the real backend
/// enforces, so tests can exercise both layers. Never used by production code paths.
@MainActor
final class InMemoryPermissionBackend: PermissionBackend {
    var levels: [ToolAction.ID: PermissionLevel]
    var rules: [AlwaysAllowRule]
    var folders: [FolderAccess]
    /// Set to make every call fail with this error.
    var failure: PermissionError?
    private(set) var calls: [String] = []

    init(levels: [ToolAction.ID: PermissionLevel] = [:],
         rules: [AlwaysAllowRule] = [],
         folders: [FolderAccess] = []) {
        self.levels = levels
        self.rules = rules
        self.folders = folders
    }

    private func check(_ call: String) throws {
        calls.append(call)
        if let failure { throw failure }
    }

    func loadLevels() async throws -> [ToolAction.ID: PermissionLevel] {
        try check("loadLevels")
        return levels
    }

    func setLevel(_ level: PermissionLevel, for action: ToolAction.ID, ownerAuthenticated: Bool) async throws {
        try check("setLevel \(action) \(level.rawValue) auth=\(ownerAuthenticated)")
        guard let meta = ToolActionCatalog.action(id: action) else { throw PermissionError.unknownAction(action) }
        if meta.isHighRisk && level == .allow { throw PermissionError.highRiskCannotBeAllow(action) }
        let current = levels[action] ?? meta.defaultLevel
        if level.isLooser(than: current) && !ownerAuthenticated { throw PermissionError.needsTouchID(action) }
        levels[action] = level
    }

    func loadRules() async throws -> [AlwaysAllowRule] {
        try check("loadRules")
        return rules
    }

    func removeRule(_ rule: AlwaysAllowRule) async throws {
        try check("removeRule \(rule.target)")
        rules.removeAll { $0.id == rule.id }
    }

    func setRemoveIfUnused(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule) async throws {
        try check("setRemoveIfUnused \(rule.target) \(expiry.rawValue)")
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index].removeIfUnused = expiry }
    }

    func loadFolders() async throws -> [FolderAccess] {
        try check("loadFolders")
        return folders
    }

    func setFolderMode(_ mode: FolderAccess.Mode, for path: String, ownerAuthenticated: Bool) async throws {
        try check("setFolderMode \(path) \(mode.rawValue) auth=\(ownerAuthenticated)")
        guard let index = folders.firstIndex(where: { $0.path == path }) else { return }
        if mode == .readWrite && folders[index].mode == .readOnly && !ownerAuthenticated {
            throw PermissionError.needsTouchID("folders")
        }
        folders[index].mode = mode
    }

    func addFolder(_ path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool) async throws {
        try check("addFolder \(path) \(mode.rawValue) auth=\(ownerAuthenticated)")
        if !ownerAuthenticated { throw PermissionError.needsTouchID("folders") }
        folders.removeAll { $0.path == path }
        folders.append(FolderAccess(path: path, mode: mode))
    }

    func removeFolder(_ path: String) async throws {
        try check("removeFolder \(path)")
        folders.removeAll { $0.path == path }
    }
}
#endif
