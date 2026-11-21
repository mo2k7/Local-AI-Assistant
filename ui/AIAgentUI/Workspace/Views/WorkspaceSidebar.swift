//
//  WorkspaceSidebar.swift
//  AIAgentUI
//
//  Session 4. Inbox (what needs you) and Mission Control (live agents); Projects (Claude.ai-
//  style: each project opens its page and lists its Run Board, its newest chats, View all and
//  New Chat); Recents (normal chats, View all, New Chat, General's Run Board); Skills and Settings.
//  A chat's menu moves it into or out of a project, renames it or deletes it (with Undo).
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct WorkspaceSidebar: View {
    @Bindable var env: WorkspaceEnvironment

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @State private var collapsed: Set<String> = []
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
            if staticRendering {
                VStack(alignment: .leading, spacing: 2) { rows }
                    .padding(8)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                List(selection: selection) { rows }
                    .listStyle(.sidebar)
            }
        }
        .alert("New Project", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { await createProject(named: newName, folder: nil) } }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || env.projects?.isAvailable != true)
            Button("Choose Folder…") { chooseFolder(named: newName) }
        } message: {
            Text("A project has its own chats, instructions and memory. Add a folder for its files now or later.")
        }
    }

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg2).accessibilityHidden(true)
            TextField("Find projects or chats", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityLabel("Find projects or chats")
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.fg2)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear sidebar search")
            }
        }
        .font(Theme.Fonts.secondaryBody)
        .padding(.horizontal, 8)
        .frame(minHeight: Theme.Size.button)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        .overlay {
            if searchFocused {
                RoundedRectangle(cornerRadius: Theme.Radius.field).strokeBorder(Theme.accent)
                    .allowsHitTesting(false)
            }
        }
        .padding(8)
    }

    private var selection: Binding<WorkspaceDestination?> {
        Binding(get: { env.navigation.destination }, set: { if let next = $0 { env.navigation.destination = next } })
    }

    @ViewBuilder private var rows: some View {
        let sections = env.sidebarSections(matching: query)
        row("Inbox", symbol: "tray", destination: .inbox, count: env.inbox.badgeCount, alert: env.inbox.badgeCount > 0)
        row("Mission Control", symbol: "square.grid.2x2", destination: .mission, count: env.index.liveIDs.count)
        if !isFiltering || !sections.projects.isEmpty {
            Section("Projects") {
                ForEach(sections.projects) { project in projectRows(project) }
                if !isFiltering {
                    Button { newName = ""; naming = true } label: {
                        Label("New Project…", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.fg2)
                    .help("A project has its own chats, instructions and private memory.")
                }
            }
        }
        if !isFiltering || !sections.recents.isEmpty {
            Section("Recents") {
                ForEach(sections.recents) { chat in chatRow(chat) }
                if !isFiltering {
                    if sections.showsAllRecents {
                        row("View All Chats", symbol: "ellipsis", destination: .allChats(nil), indent: true)
                    }
                    newChatButton(nil)
                    row("Run Board", symbol: "rectangle.split.3x1", destination: .board(Workspace.generalID),
                        count: liveCount(Workspace.generalID))
                    row("History", symbol: "clock.arrow.circlepath", destination: .history(Workspace.generalID))
                }
            }
        }
        if isFiltering && sections.projects.isEmpty && sections.recents.isEmpty {
            Text("No matching projects or chats.")
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section {
            row("Terminal", symbol: "terminal", destination: .terminal)
            row("Usage", symbol: "chart.bar.xaxis", destination: .usage)
            row("Skills", symbol: "sparkles", destination: .skills)
            row("Settings", symbol: "gearshape", destination: .settings)
        }
    }

    @ViewBuilder private func projectRows(_ project: SidebarProject) -> some View {
        let open = !collapsed.contains(project.id)
        HStack(spacing: 4) {
            if !isFiltering {
                Button { toggle(project.id) } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .frame(minWidth: 18, minHeight: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: open ? "Collapse \(project.name)" : "Expand \(project.name)"))
            }
            row(project.name, symbol: "folder", destination: .project(project.id), count: liveCount(project.id))
        }
        .tag(WorkspaceDestination.project(project.id))
        .contextMenu {
            Button("New Chat") { Task { await env.newChat(in: project.id) } }
            Divider()
            Button("Move to Trash", role: .destructive) { Task { await env.trashProject(project.id) } }
        }
        if isFiltering || open {
            if !isFiltering {
                row("Run Board", symbol: "rectangle.split.3x1", destination: .board(project.id), indent: true)
            }
            ForEach(project.chats) { chat in chatRow(chat, indent: true) }
            if !isFiltering {
                if project.showsViewAll {
                    row("View All Chats", symbol: "ellipsis", destination: .allChats(project.id), indent: true)
                }
                newChatButton(project.id, indent: true)
            }
        }
    }

    private func chatRow(_ chat: SidebarChat, indent: Bool = false) -> some View {
        SidebarChatRow(chat: chat, env: env, indent: indent)
            .tag(WorkspaceDestination.chat(chat.id))
    }

    private func newChatButton(_ projectID: String?, indent: Bool = false) -> some View {
        Button { Task { await env.newChat(in: projectID) } } label: {
            Label("New Chat", systemImage: "square.and.pencil")
        }
        .buttonStyle(.plain)
        .font(indent ? Theme.Fonts.secondaryBody : Theme.Fonts.body)
        .foregroundStyle(Theme.fg2)
        .padding(.leading, indent ? 18 : 0)
        .disabled(env.projects?.isAvailable != true)
        .accessibilityLabel(Text(verbatim: projectID.map { "New chat in \(env.projectName($0))" } ?? "New chat in Recents"))
    }

    private func toggle(_ id: String) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
    }

    private func liveCount(_ workspaceID: String) -> Int {
        let columns = env.index.columns(for: workspaceID)
        return (columns[.queued]?.count ?? 0) + (columns[.working]?.count ?? 0) + (columns[.needsYou]?.count ?? 0)
    }

    private func row(_ title: String, symbol: String, destination: WorkspaceDestination, count: Int = 0,
                     alert: Bool = false, indent: Bool = false) -> some View {
        HStack(spacing: 8) {
            Label {
                Text(verbatim: title).lineLimit(1)
            } icon: {
                Image(systemName: symbol).foregroundStyle(Theme.accent)
            }
            Spacer(minLength: 4)
            if count > 0 {
                Text(verbatim: "\(count)")
                    .font(Theme.Fonts.badge)
                    .foregroundStyle(alert ? Theme.onFill : Theme.fg2)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 18, minHeight: 16)
                    .background(alert ? Theme.danger : Theme.clear, in: Capsule())
                    .monospacedDigit()
            }
        }
        .padding(.leading, indent ? 18 : 0)
        .font(indent ? Theme.Fonts.secondaryBody : Theme.Fonts.body)
        .padding(.vertical, staticRendering ? 5 : 0)
        .padding(.horizontal, staticRendering ? 6 : 0)
        .background(staticRendering && env.navigation.destination == destination ? Theme.accent.opacity(0.14) : Theme.clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.smallButton))
        .tag(destination)
        .accessibilityLabel(Text(verbatim: count > 0 ? "\(title), \(count)" : title))
    }

    private func createProject(named name: String, folder: String?) async {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let folder {
            _ = await env.addWorkspace(folder: folder, name: cleaned.isEmpty ? nil : cleaned)
        } else if !cleaned.isEmpty, let projects = env.projects {
            if let project = await projects.create(name: cleaned) {
                env.navigation.destination = .project(project.projectID)
            } else {
                env.toast = projects.lastError
            }
        }
    }

    private func chooseFolder(named name: String) {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        panel.message = "Pick the project's folder. The agent can use it after you approve access to it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await createProject(named: name, folder: url.standardizedFileURL.path) }
        #endif
    }
}

/// A chat in the sidebar: opens it; right-click moves, renames or deletes it.
struct SidebarChatRow: View {
    let chat: SidebarChat
    @Bindable var env: WorkspaceEnvironment
    var indent = false

    @State private var renaming = false
    @State private var newTitle = ""

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text(verbatim: chat.title).lineLimit(1)
            } icon: {
                Image(systemName: "bubble.left").foregroundStyle(Theme.fg2)
            }
            .help(chat.title)
            .accessibilityLabel(Text(verbatim: "Chat \(chat.title)"))
            Spacer(minLength: 0)
            // Session 6: answering (breathing), needs you, a new answer unseen, or failed.
            ChatActivityDot(entry: ParallelChats.shared.entry(chat.id))
        }
        .font(indent ? Theme.Fonts.secondaryBody : Theme.Fonts.body)
        .padding(.leading, indent ? 18 : 0)
        .contextMenu {
            // Session 6: stop a chat that is answering, without opening it.
            let activity = ParallelChats.shared.activity(chat.id)
            if activity == .working || activity == .needsYou, let stop = ParallelChats.shared.stop {
                Button("Stop Answering", systemImage: "stop.circle") { Task { await stop(chat.id) } }
                Divider()
            }
            ChatActionsMenu(chat: chat, env: env, renaming: $renaming, newTitle: $newTitle)
        }
        .alert("Rename Chat", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { await env.renameChat(chat.id, to: newTitle) } }
                .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
