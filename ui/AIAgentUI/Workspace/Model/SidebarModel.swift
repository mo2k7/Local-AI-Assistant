//
//  SidebarModel.swift
//  AIAgentUI
//
//  Session 4 (Projects). The Claude.ai-style sidebar, from the project list and the chats
//  (sessions): Projects A→Z, each with its newest chats and View all; Recents holds normal chats
//  (no project). A chat whose project is unknown or trashed shows nowhere until it's back,
//  never as a normal chat (its memory and instructions are its project's).
//

import Foundation

struct SidebarChat: Identifiable, Equatable, Sendable {
    /// The session id.
    let id: String
    let title: String
    /// nil for a normal chat.
    let projectID: String?
    let lastActivity: Double
}

struct SidebarProjectInfo: Equatable, Sendable {
    let id: String
    let name: String
}

struct SidebarProject: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// The newest `SidebarModel.chatsPerProject`.
    let chats: [SidebarChat]
    let totalChats: Int
    var showsViewAll: Bool { totalChats > chats.count }
}

struct SidebarSections: Equatable, Sendable {
    let projects: [SidebarProject]
    let recents: [SidebarChat]
    let recentsTotal: Int
    var showsAllRecents: Bool { recentsTotal > recents.count }
}

enum SidebarModel {
    static let chatsPerProject = 5
    static let recentsShown = 8

    static func sections(projects: [SidebarProjectInfo], chats: [SidebarChat]) -> SidebarSections {
        let known = Set(projects.map(\.id))
        let byProject = Dictionary(grouping: chats.filter { $0.projectID.map(known.contains) ?? false },
                                   by: { $0.projectID ?? "" })
        let rows = projects
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
            .map { project -> SidebarProject in
                let mine = newestFirst(byProject[project.id] ?? [])
                return SidebarProject(id: project.id, name: project.name,
                                      chats: Array(mine.prefix(chatsPerProject)), totalChats: mine.count)
            }
        let normal = newestFirst(chats.filter { $0.projectID == nil })
        return SidebarSections(projects: rows, recents: Array(normal.prefix(recentsShown)), recentsTotal: normal.count)
    }

    /// View all: every chat of a project (or every normal chat for nil), newest first.
    static func allChats(in projectID: String?, chats: [SidebarChat]) -> [SidebarChat] {
        newestFirst(chats.filter { $0.projectID == projectID })
    }

    /// View all's search: titles containing the query (case and accents ignored), in list order.
    static func search(_ chats: [SidebarChat], query: String) -> [SidebarChat] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return chats }
        return chats.filter { $0.title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    static func noMatches(_ query: String) -> String {
        "No chats match \u{201C}\(query.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}."
    }

    private static func newestFirst(_ chats: [SidebarChat]) -> [SidebarChat] {
        chats.sorted { ($0.lastActivity, $1.id) > ($1.lastActivity, $0.id) }
    }
}

/// What the Undo button reverses (shown in the window's toast).
struct WorkspaceUndo: Equatable, Identifiable {
    let id = UUID()
    let message: String

    static func == (lhs: WorkspaceUndo, rhs: WorkspaceUndo) -> Bool { lhs.id == rhs.id }
}

struct PendingUndo {
    var restore: (@MainActor () -> Void)?
    var undoWork: (@MainActor () async -> Void)?
    var commit: (@MainActor () async -> Void)?
}

/// Chat deletes the owner made that haven't been sent yet (they wait behind Undo). Saved the
/// moment they're made, so a quit or crash mid-Undo still deletes them on the next launch.
@MainActor
protocol PendingDeletePersisting: AnyObject {
    func load() -> [String]
    func save(_ ids: [String])
}

@MainActor
final class UserDefaultsPendingDeletes: PendingDeletePersisting {
    static let key = "workspace.pendingChatDeletes"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [String] { defaults.stringArray(forKey: Self.key) ?? [] }
    func save(_ ids: [String]) { defaults.set(ids, forKey: Self.key) }
}
