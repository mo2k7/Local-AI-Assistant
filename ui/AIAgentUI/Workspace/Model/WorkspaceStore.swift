//
//  WorkspaceStore.swift
//  AIAgentUI
//
//  Session 4. A workspace is a name plus one granted project folder; the built-in General
//  workspace has no folder and holds everyday assistant work. Each workspace has its own
//  access mode (owner decision 2026-10-26): tightening is instant, loosening asks for owner
//  authentication first, and Full Access never survives a relaunch.
//
//  The mode here is the app's record of the owner's choice. Enforcement belongs to the
//  backend (`access.*`, Session 5); until that lands the toolbar says it isn't enforced yet.
//

import Foundation
import Observation

enum WorkspaceAccessMode: String, Codable, CaseIterable, Sendable {
    case readOnly = "read_only"
    case edit
    case full

    var title: String {
        switch self {
        case .readOnly: return "Read Only"
        case .edit: return "Edit Approved Files"
        case .full: return "Full Access"
        }
    }

    var symbol: String {
        switch self {
        case .readOnly: return "eye"
        case .edit: return "pencil"
        case .full: return "bolt"
        }
    }

    var rank: Int {
        switch self {
        case .readOnly: return 0
        case .edit: return 1
        case .full: return 2
        }
    }

    func isLoosening(to other: WorkspaceAccessMode) -> Bool { other.rank > rank }
}

struct Workspace: Identifiable, Codable, Hashable, Sendable {
    static let generalID = "general"

    let id: String
    var name: String
    var folderPath: String?
    var mode: WorkspaceAccessMode
    /// The mode Full Access falls back to on relaunch.
    var lastNonFullMode: WorkspaceAccessMode

    static let general = Workspace(id: generalID, name: "General", folderPath: nil,
                                   mode: .readOnly, lastNonFullMode: .readOnly)
}

protocol WorkspacePersisting: AnyObject {
    func load() -> [Workspace]
    func save(_ workspaces: [Workspace])
}

final class InMemoryWorkspacePersistence: WorkspacePersisting {
    private var stored: [Workspace] = []
    func load() -> [Workspace] { stored }
    func save(_ workspaces: [Workspace]) { stored = workspaces }
}

/// JSON in the app's support folder, written atomically.
final class FileWorkspacePersistence: WorkspacePersisting {
    private let url: URL

    init(url: URL) { self.url = url }

    func load() -> [Workspace] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Workspace].self, from: data)) ?? []
    }

    func save(_ workspaces: [Workspace]) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(workspaces).write(to: url, options: .atomic)
        } catch {
            // A failed save keeps the in-memory list; the next change tries again.
        }
    }
}

@MainActor
protocol OwnerAuthorizing: AnyObject {
    func authorize(reason: String) async -> Bool
}

@MainActor
@Observable
final class WorkspaceStore {
    static let authReason = "Allow more access for this workspace"

    private(set) var workspaces: [Workspace]
    var selectedID: String = Workspace.generalID

    @ObservationIgnored private let persistence: WorkspacePersisting
    @ObservationIgnored private let auth: OwnerAuthorizing

    init(persistence: WorkspacePersisting, auth: OwnerAuthorizing) {
        self.persistence = persistence
        self.auth = auth
        // Full Access never survives a relaunch: it comes back as the last mode below it.
        let stored = persistence.load().map { workspace -> Workspace in
            var restored = workspace
            if restored.mode == .full { restored.mode = restored.lastNonFullMode }
            return restored
        }
        var general = Workspace.general
        if let saved = stored.first(where: { $0.id == Workspace.generalID }) {
            general.mode = saved.mode
            general.lastNonFullMode = saved.lastNonFullMode
        }
        workspaces = [general] + stored.filter { $0.id != Workspace.generalID }
    }

    func workspace(_ id: String) -> Workspace? { workspaces.first { $0.id == id } }

    /// Adds a project workspace for a folder the owner picked (and granted). Starts at Edit.
    @discardableResult
    func addFolder(_ path: String, name preferred: String? = nil) -> Workspace {
        let id = Self.slug(forFolder: path, taken: Set(workspaces.map(\.id)))
        let name = preferred ?? URL(fileURLWithPath: path).lastPathComponent
        let workspace = Workspace(id: id, name: name.isEmpty ? id : name, folderPath: path,
                                  mode: .edit, lastNonFullMode: .edit)
        workspaces.append(workspace)
        persistence.save(workspaces)
        return workspace
    }

    /// Returns false when the owner declined authentication (nothing changes).
    func setMode(_ mode: WorkspaceAccessMode, for id: String) async -> Bool {
        guard let current = workspace(id) else { return false }
        if current.mode == mode { return true }
        if current.mode.isLoosening(to: mode) {
            guard await auth.authorize(reason: Self.authReason) else { return false }
        }
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return false }
        workspaces[index].mode = mode
        if mode != .full { workspaces[index].lastNonFullMode = mode }
        persistence.save(workspaces)
        return true
    }

    /// Takes back a workspace that was never set up (its folder couldn't be bound). Never General.
    func remove(_ id: String) {
        guard id != Workspace.generalID, let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces.remove(at: index)
        persistence.save(workspaces)
    }

    /// The backend's mode for a workspace (Session 5 enforces it; the owner already confirmed
    /// any loosening there): shown and kept here, never asked again.
    func mirror(_ mode: WorkspaceAccessMode, for id: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }), workspaces[index].mode != mode else { return }
        workspaces[index].mode = mode
        if mode != .full { workspaces[index].lastNonFullMode = mode }
        persistence.save(workspaces)
    }

    /// 1–64 of `a-z 0-9 . _ -` from the folder name, `-2`, `-3`… when taken.
    static func slug(forFolder path: String, taken: Set<String>) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        var slug = ""
        for scalar in name.unicodeScalars {
            let allowed = ("a"..."z").contains(Character(scalar)) || ("0"..."9").contains(Character(scalar))
                || scalar == "." || scalar == "_"
            slug.append(allowed ? Character(scalar) : "-")
        }
        while slug.contains("--") { slug = slug.replacingOccurrences(of: "--", with: "-") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if slug.isEmpty { slug = "workspace" }
        slug = String(slug.prefix(64))
        guard taken.contains(slug) else { return slug }
        var n = 2
        while true {
            let suffix = "-\(n)"
            let candidate = String(slug.prefix(64 - suffix.count)) + suffix
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }
}
