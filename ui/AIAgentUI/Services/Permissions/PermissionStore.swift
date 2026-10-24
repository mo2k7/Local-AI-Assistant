//
//  PermissionStore.swift
//  AIAgentUI
//
//  View model for Settings › Tool Permissions, Without Asking and Folders. It is NOT a
//  source of truth (CONFLICTS C4): every read and write goes through `PermissionBackend`,
//  and nothing is persisted on the Mac (no UserDefaults, no Application Support files).
//
//  The rules it checks before calling the backend — high-risk is never Allow, loosening
//  needs owner auth (Touch ID or the login password), tightening is instant — are early
//  feedback for the UI only. The backend is the real enforcement (C14) and receives
//  `ownerAuthenticated` so it can refuse on its own.
//

import Foundation
import Observation

@MainActor
@Observable
final class PermissionStore {
    enum SectionState: Equatable, Sendable {
        case idle
        case loading
        case loaded
        /// No IPC for this yet (or the running backend predates it). Show this, not data.
        case unavailable(String)
        case failed(String)
    }

    let catalog: [ToolAction]

    /// Levels the backend reported. Empty while unavailable: the UI must not show the
    /// design defaults as if they were the backend's levels.
    private(set) var levels: [ToolAction.ID: PermissionLevel] = [:]
    private(set) var rules: [AlwaysAllowRule] = []
    private(set) var folders: [FolderAccess] = []

    private(set) var levelsState: SectionState = .idle
    private(set) var rulesState: SectionState = .idle
    private(set) var foldersState: SectionState = .idle

    private let backend: any PermissionBackend
    private let homeDirectory: URL

    init(backend: any PermissionBackend,
         catalog: [ToolAction] = ToolActionCatalog.all,
         homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.backend = backend
        self.catalog = catalog
        self.homeDirectory = homeDirectory
    }

    // MARK: Loading

    func refresh() async {
        await reloadLevels()
        await reloadRules()
        await reloadFolders()
    }

    func reloadLevels() async {
        levelsState = .loading
        do {
            levels = try await backend.loadLevels()
            levelsState = .loaded
        } catch {
            levels = [:]
            levelsState = Self.sectionState(for: error)
        }
    }

    func reloadRules() async {
        rulesState = .loading
        do {
            rules = try await backend.loadRules()
            rulesState = .loaded
        } catch {
            rules = []
            rulesState = Self.sectionState(for: error)
        }
    }

    func reloadFolders() async {
        foldersState = .loading
        do {
            folders = try await backend.loadFolders()
            foldersState = .loaded
        } catch {
            folders = []
            foldersState = Self.sectionState(for: error)
        }
    }

    // MARK: Levels

    /// The backend's level for `action`, or nil when it hasn't reported one.
    func level(for action: ToolAction.ID) -> PermissionLevel? { levels[action] }

    /// True when the backend's level differs from the design default (shows Reset).
    func isChanged(_ action: ToolAction) -> Bool {
        guard let level = levels[action.id] else { return false }
        return level != action.defaultLevel
    }

    /// Early-feedback check, no side effects. Throws `.highRiskCannotBeAllow` or
    /// `.needsTouchID` (loosening without owner auth). The backend checks again.
    func validate(_ level: PermissionLevel, for actionID: ToolAction.ID, ownerAuthenticated: Bool) throws {
        guard let action = catalog.first(where: { $0.id == actionID }) else {
            throw PermissionError.unknownAction(actionID)
        }
        if action.isHighRisk && level == .allow {
            throw PermissionError.highRiskCannotBeAllow(actionID)
        }
        let current = levels[actionID] ?? action.defaultLevel
        if level.isLooser(than: current) && !ownerAuthenticated {
            throw PermissionError.needsTouchID(actionID)
        }
    }

    /// Pass `ownerAuthenticated: true` only after Touch ID / the login password succeeded
    /// for this change (the Touch ID sheet). Tightening needs no auth.
    func setLevel(_ level: PermissionLevel, for actionID: ToolAction.ID, ownerAuthenticated: Bool = false) async throws {
        try validate(level, for: actionID, ownerAuthenticated: ownerAuthenticated)
        if levels[actionID] == level { return }
        do {
            try await backend.setLevel(level, for: actionID, ownerAuthenticated: ownerAuthenticated)
        } catch {
            throw LivePermissionBackend.permissionError(for: error)
        }
        levels[actionID] = level
    }

    /// Back to the design defaults for every action of `tool`. Any action whose default
    /// is looser than its current level needs owner auth.
    func reset(_ tool: Tool, ownerAuthenticated: Bool = false) async throws {
        let actions = catalog.filter { $0.tool == tool }
        for action in actions {
            try validate(action.defaultLevel, for: action.id, ownerAuthenticated: ownerAuthenticated)
        }
        for action in actions where levels[action.id] != action.defaultLevel {
            try await setLevel(action.defaultLevel, for: action.id, ownerAuthenticated: ownerAuthenticated)
        }
    }

    // MARK: Always Allow rules

    /// Rules are only ever added by approving a card with Always Allow (the backend
    /// records them). The app can remove one or (later) change its expiry.
    func removeRule(_ rule: AlwaysAllowRule) async throws {
        do {
            try await backend.removeRule(rule)
        } catch {
            throw LivePermissionBackend.permissionError(for: error)
        }
        await reloadRules()
    }

    func setRemoveIfUnused(_ expiry: UnusedExpiry, for rule: AlwaysAllowRule) async throws {
        do {
            try await backend.setRemoveIfUnused(expiry, for: rule)
        } catch {
            throw LivePermissionBackend.permissionError(for: error)
        }
        await reloadRules()
    }

    // MARK: Folders

    /// Read Only → Read and Change loosens, so it needs owner auth; the reverse is instant.
    func setFolderMode(_ mode: FolderAccess.Mode, for path: String, ownerAuthenticated: Bool = false) async throws {
        let current = folders.first { $0.path == path }?.mode
        if mode == .readWrite && current != .readWrite && !ownerAuthenticated {
            throw PermissionError.needsTouchID("folders")
        }
        do {
            try await backend.setFolderMode(mode, for: path, ownerAuthenticated: ownerAuthenticated)
        } catch {
            throw LivePermissionBackend.permissionError(for: error)
        }
        await reloadFolders()
    }

    /// Granting a folder loosens access, so it needs owner auth. Always Blocked paths are
    /// refused here as early feedback; the backend's path checks are the enforcement.
    func addFolder(_ path: String, mode: FolderAccess.Mode, ownerAuthenticated: Bool = false) async throws {
        if isBlocked(path: path) {
            throw PermissionError.backend("\(path) is always blocked.")
        }
        if !ownerAuthenticated { throw PermissionError.needsTouchID("folders") }
        do {
            try await backend.addFolder(path, mode: mode, ownerAuthenticated: ownerAuthenticated)
        } catch {
            throw LivePermissionBackend.permissionError(for: error)
        }
        await reloadFolders()
    }

    /// Removing a folder tightens access: no auth.
    func removeFolder(_ path: String) async throws {
        do {
            try await backend.removeFolder(path)
        } catch {
            throw LivePermissionBackend.permissionError(for: error)
        }
        await reloadFolders()
    }

    // MARK: Always Blocked (display and early feedback only — C10)

    /// True for anything in ~/Library, ~/.ssh or any Keychains folder. This only drives
    /// what the UI shows; `allowed_roots` and `_path_security.py` are the enforcement.
    func isBlocked(_ url: URL) -> Bool {
        Self.isBlocked(url, home: homeDirectory)
    }

    /// Same check for a display path ("~/Library/Caches").
    func isBlocked(path: String) -> Bool {
        Self.isBlocked(Self.url(forDisplayPath: path, home: homeDirectory), home: homeDirectory)
    }

    nonisolated static func isBlocked(_ url: URL, home: URL) -> Bool {
        let candidates = [url.standardizedFileURL, url.standardizedFileURL.resolvingSymlinksInPath()]
        let homes = [home.standardizedFileURL, home.standardizedFileURL.resolvingSymlinksInPath()]
        for candidate in candidates {
            let path = candidate.path.lowercased()
            if candidate.pathComponents.contains(where: { $0.caseInsensitiveCompare("Keychains") == .orderedSame }) {
                return true
            }
            for homeURL in homes {
                let homePath = homeURL.path.lowercased()
                for blocked in ["/library", "/.ssh"] {
                    let prefix = homePath + blocked
                    if path == prefix || path.hasPrefix(prefix + "/") { return true }
                }
            }
        }
        return false
    }

    nonisolated static func url(forDisplayPath path: String, home: URL) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: path)
    }

    // MARK: Errors

    private static func sectionState(for error: Error) -> SectionState {
        switch LivePermissionBackend.permissionError(for: error) {
        case .unavailable(let message): return .unavailable(message)
        case .backend(let message): return .failed(message)
        case .needsTouchID, .highRiskCannotBeAllow, .unknownAction: return .failed(error.localizedDescription)
        }
    }
}
