//
//  ProjectFolders.swift
//  AIAgentUI
//
//  Session 4 (Projects) on Session 5's folders (docs/access-protocol.md). A project holds
//  several folders, each granted through the existing permission path, each optionally Read Only
//  (which only ever tightens the project's mode). Adding asks the owner once: the grant's Touch ID
//  covers the add that follows it, and nothing else.
//

import Foundation

/// One owner approval bound to an exact intent: the folder grant's Touch ID covers the
/// `access.add_folder` for the same canonical folder and the same project that follows it, once,
/// within a short window. Any owner-auth request uses it up (granted or not), so it never covers
/// clearing Read Only, a mode loosening or anything else: those have no current intent and ask.
@MainActor
final class OneShotOwnerApproval {
    struct Intent: Equatable {
        let path: String
        let project: String
    }

    private let window: Duration
    private var armed: (intent: Intent, at: ContinuousClock.Instant)?
    private var current: Intent?

    init(window: Duration = .seconds(30)) { self.window = window }

    /// After a successful grant (its Touch ID) of `path` for `project`.
    func arm(path: String, project: String) {
        armed = (Intent(path: Self.canonical(path), project: project), .now)
    }

    /// The one call the approval may cover (set around `access.add_folder` only).
    func begin(path: String, project: String) {
        current = Intent(path: Self.canonical(path), project: project)
    }

    func end() { current = nil }

    /// The owner-auth check: true once, only for the exact intent, within the window. Always
    /// clears what was armed.
    func consume() -> Bool {
        defer { armed = nil }
        guard let armed, let current, armed.intent == current else { return false }
        return ContinuousClock.now - armed.at < window
    }

    /// Symlinks resolved, NFC normalized, no trailing slash.
    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }
}

enum ProjectFolderCopy {
    /// Session 5's known gap, stated exactly as docs/access-protocol.md documents it.
    static let readGap = "Until the VM shell replaces it, the Mac shell can still read other granted folders."

    /// What the owner was doing when a change was refused.
    enum Action { case add, remove, change }

    /// Shown on the project page while the backend doesn't enforce the project yet: its chats send
    /// General (ChatProjects), and its runs use General's access too, at most Edit (Session 5's
    /// `unbound_mode`), on all of General's folders.
    static let notEnforced = "Not enforced yet. Chats and agent runs here use General's access (runs at most Edit) on all of General's folders, not just this project's."

    /// A refused folder change in plain words (Session 5's `data.folder_problem`).
    static func message(for error: Error, projectName: (String) -> String, action: Action = .add) -> String {
        if error is WorkspaceAccessDeclined {
            switch action {
            case .add: return "Not added. Approval was cancelled."
            case .remove: return "Not removed. Approval was cancelled."
            case .change: return "Nothing changed. Approval was cancelled."
            }
        }
        if case let IPCRequestError.refused(_, message, data) = error {
            switch data["folder_problem"]?.value as? String {
            case "folder_in_use":
                let holder = (data["workspace_id"]?.value as? String).map(projectName) ?? "another project"
                return "That folder is already in \u{201C}\(holder)\u{201D}. A folder belongs to one project."
            case "too_many_folders": return "A project holds up to 16 folders."
            case "folder_exists": return "That folder is already in this project."
            case "folder_blocked": return WorkspaceFolderGrantFailure.blocked.message
            case "folder_not_granted": return "Not added. Grant the folder first, then try again."
            case "folder_not_found": return "That folder isn't in this project any more."
            default: return "Nothing changed. " + message
            }
        }
        return "Nothing changed. " + error.skillsInboxMessage
    }
}
