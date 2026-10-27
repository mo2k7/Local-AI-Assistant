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

/// One owner approval that covers exactly the next loosening within a short window (the folder
/// grant's Touch ID covers its `access.add_folder`, so the owner isn't asked twice for one action).
@MainActor
final class OneShotOwnerApproval {
    private let window: Duration
    private var armedAt: ContinuousClock.Instant?

    init(window: Duration = .seconds(30)) { self.window = window }

    func arm() { armedAt = .now }

    /// True once, if armed within the window.
    func consume() -> Bool {
        defer { armedAt = nil }
        guard let armedAt else { return false }
        return ContinuousClock.now - armedAt < window
    }
}

enum ProjectFolderCopy {
    /// Session 5's known gap, stated exactly as docs/access-protocol.md documents it.
    static let readGap = "Until the VM shell replaces it, the Mac shell can still read other granted folders."

    /// A refused folder change in plain words (Session 5's `data.folder_problem`).
    static func message(for error: Error, projectName: (String) -> String) -> String {
        if error is WorkspaceAccessDeclined { return "Not added. Approval was cancelled." }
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
