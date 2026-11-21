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

    static func sections(projects: [SidebarProjectInfo], chats: [SidebarChat], query: String = "") -> SidebarSections {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Match all titles before applying the compact sidebar's limits. Only known projects
        // are rendered, so a hidden project's chat can't become a search result in Recents.
        let matchingChats = search(chats, query: needle)
        let byProject = Dictionary(grouping: matchingChats, by: \.projectID)
        let rows = projects
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
            .compactMap { project -> SidebarProject? in
                let mine = newestFirst(byProject[project.id] ?? [])
                guard needle.isEmpty || !mine.isEmpty || matches(project.name, needle) else { return nil }
                return SidebarProject(id: project.id, name: project.name,
                                      chats: needle.isEmpty ? Array(mine.prefix(chatsPerProject)) : mine,
                                      totalChats: mine.count)
            }
        let normal = newestFirst(byProject[nil] ?? [])
        return SidebarSections(projects: rows, recents: needle.isEmpty ? Array(normal.prefix(recentsShown)) : normal,
                               recentsTotal: normal.count)
    }

    /// View all: every chat of a project (or every normal chat for nil), newest first.
    static func allChats(in projectID: String?, chats: [SidebarChat]) -> [SidebarChat] {
        newestFirst(chats.filter { $0.projectID == projectID })
    }

    /// View all's search: titles containing the query (case and accents ignored), in list order.
    static func search(_ chats: [SidebarChat], query: String) -> [SidebarChat] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return chats }
        return chats.filter { matches($0.title, needle) }
    }

    private static func matches(_ text: String, _ needle: String) -> Bool {
        text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Keyboard actions act only on a row still visible in the current scope.
    static func visibleSelection(_ id: String?, in chats: [SidebarChat]) -> String? {
        guard let id, chats.contains(where: { $0.id == id }) else { return nil }
        return id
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
