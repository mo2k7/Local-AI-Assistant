//
//  ChatProjects.swift
//  AIAgentUI
//
//  Session 4 (Projects). Which project each chat belongs to, for the composer's prompts: a chat
//  in a project sends that project as its workspace_id, so the project's access mode (Session 5),
//  its agents' binding (Session 3's delegation) and its private memory all agree. A normal chat,
//  or one the app doesn't know yet, sends General.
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

    /// From the session list (AppState.sessions); a move updates one chat at once.
    func update(_ sessions: [SessionListItem]) {
        projectBySession = Dictionary(sessions.compactMap { item in item.projectID.map { (item.sessionId, $0) } },
                                      uniquingKeysWith: { first, _ in first })
    }

    func set(_ sessionID: String, project: String?) {
        projectBySession[sessionID] = project
    }

    /// The workspace a prompt for `sessionID` runs in.
    func workspace(for sessionID: String?) -> String {
        guard let sessionID, let project = projectBySession[sessionID] else { return AgentWorkspace.general }
        return project
    }
}
