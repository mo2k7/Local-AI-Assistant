//
//  PermissionModels.swift
//  AIAgentUI
//
//  Redesign contract (contracts/models.md § Risk and permissions). Value types only.
//  The backend owns every grant, level and folder (CONFLICTS C4, C10, C14); these
//  types describe what the UI shows, never what is enforced.
//

import Foundation

// MARK: - Risk and permissions

/// Approval risk tier: blue / orange / red. Never shown by color alone (shared rule 2).
enum Risk: String, Codable, Hashable, Sendable, CaseIterable {
    case low, medium, high
}

/// "AI Agent can … / asks before it … / can’t …"
enum PermissionLevel: String, Codable, Hashable, Sendable, CaseIterable {
    case allow, askFirst, never

    /// Looser levels rank higher: never < askFirst < allow.
    var looseness: Int {
        switch self {
        case .never: return 0
        case .askFirst: return 1
        case .allow: return 2
        }
    }

    /// True when moving from `current` to `self` grants more than before.
    func isLooser(than current: PermissionLevel) -> Bool { looseness > current.looseness }
}

enum Tool: String, CaseIterable, Codable, Hashable, Sendable {
    case files, shell, computerUse, notes, web, system
}

struct ToolAction: Identifiable, Hashable, Codable, Sendable {
    let id: String            // "files.trash", "shell.sudo" … (reference/Settings.logic.md static T)
    let tool: Tool
    let label: String         // "Move to Trash"
    let detail: String        // "Put Back from the receipt or the Trash"
    let defaultLevel: PermissionLevel
    let isHighRisk: Bool      // high ⇒ never .allow; loosening needs owner auth
}

struct AlwaysAllowRule: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let tool: Tool
    var verb: String          // "Run", "Move PDFs into"
    var target: String        // "git status --short"  (exact)
    var scope: String         // "in ~/Code/Local-AI-Assistant" (exact place)
    let origin: String        // "Approved Oct 19 · Push the settings fix"
    var uses: Int
    var lastUsed: Date?
    var removeIfUnused: UnusedExpiry   // .never, .days30, .days90
}

enum UnusedExpiry: String, Codable, Hashable, Sendable, CaseIterable {
    case never, days30, days90
}

struct FolderAccess: Identifiable, Hashable, Codable, Sendable {
    var id: String { path }
    let path: String          // "~/Downloads"
    var mode: Mode

    enum Mode: String, Codable, Hashable, Sendable, CaseIterable {
        case readOnly, readWrite
    }
}

/// Shown in Settings › Folders › Always Blocked. Display only: `allowed_roots` and
/// `_path_security.py` in the backend are the enforcement (CONFLICTS C10).
let alwaysBlocked = ["~/Library", "~/.ssh", "Keychains"]
