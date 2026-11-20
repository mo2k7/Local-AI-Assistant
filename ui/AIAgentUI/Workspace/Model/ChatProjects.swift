//
//  ChatProjects.swift
//  AIAgentUI
//
//  Session 4 (Projects). Which project each chat belongs to, for the composer's prompts: a chat
//  in a project the backend enforces sends that project as its workspace_id, so the project's
//  access mode (Session 5) and its agents' binding (Session 3's delegation) agree. A normal chat,
//  one the app doesn't know yet, or one whose project isn't enforced yet sends General, so it never
//  gets more access than General; its instructions and memory still follow its signed project.
//

import Foundation

/// `project.changed` (ids only): the window reloads its project list.
@MainActor
enum ProjectEvents {
    static var sink: (@MainActor () -> Void)?

    /// Called for every system event; never consumes it.
    static func observe(_ event: IPCSystemEvent) {
        guard event.domain == "project", event.action == "changed" else { return }
        sink?()
    }
}

@MainActor
final class ChatProjects {
    static let shared = ChatProjects()

    private var projectBySession: [String: String] = [:]
    /// Every chat the app knows (normal ones too): only these ever open from a timeline step.
    private var known: Set<String> = []
    /// Whether the backend enforces a project's access; unknown fails closed to General.
    var enforced: @MainActor (String) -> Bool = { _ in false }

    /// From the session list (AppState.sessions); a move updates one chat at once.
    func update(_ sessions: [SessionListItem]) {
        projectBySession = Dictionary(sessions.compactMap { item in item.projectID.map { (item.sessionId, $0) } },
                                      uniquingKeysWith: { first, _ in first })
        known = Set(sessions.map(\.sessionId))
    }

    func set(_ sessionID: String, project: String?) {
        projectBySession[sessionID] = project
        known.insert(sessionID)
    }

    func isKnown(_ sessionID: String) -> Bool { known.contains(sessionID) }

    /// The project a chat belongs to (nil for a normal chat or one the app doesn't know).
    func project(for sessionID: String?) -> String? {
        sessionID.flatMap { projectBySession[$0] }
    }

    /// The workspace a prompt for `sessionID` runs in.
    func workspace(for sessionID: String?) -> String {
        guard let sessionID, let project = projectBySession[sessionID], enforced(project) else {
            return AgentWorkspace.general
        }
        return project
    }
}
