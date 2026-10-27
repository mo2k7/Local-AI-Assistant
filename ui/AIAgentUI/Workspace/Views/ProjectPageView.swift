//
//  ProjectPageView.swift
//  AIAgentUI
//
//  Session 4 (Projects). A project's page: its instructions (the owner's guidance for how the
//  agent works here, saved as versions; an older one can be restored), its chats with New Chat,
//  its Run Board, Rename and Move to Trash (with Undo). Instructions never grant permissions:
//  access modes and folders stay where they're enforced.
//

import SwiftUI

struct ProjectPageView: View {
    @Bindable var env: WorkspaceEnvironment
    let projectID: String

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @State private var draft = ""
    @State private var loadedVersion: Int?
    @State private var history: [ProjectInstructionsWire] = []
    @State private var renaming = false
    @State private var newName = ""

    private var project: ProjectWire? { env.projects?.project(projectID) }

    var body: some View {
        let chats = SidebarModel.allChats(in: projectID, chats: env.sidebarChats)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header
                folder
                instructions
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Chats").font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                        Spacer()
                        Button { Task { await env.newChat(in: projectID) } } label: {
                            Label("New Chat", systemImage: "square.and.pencil")
                        }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                    }
                    if chats.isEmpty {
                        Text("No chats yet. A chat here uses this project's instructions and memory.")
                            .font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
                    } else {
                        ForEach(chats) { chat in ChatListRow(chat: chat, env: env) }
                    }
                }
            }
            .padding(Theme.Spacing.l)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .task(id: projectID) { await loadInstructions() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "Project \(env.projectName(projectID))"))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "folder").foregroundStyle(Theme.accent)
            Text(verbatim: env.projectName(projectID)).font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
            Spacer()
            Button { env.navigation.destination = .board(projectID) } label: {
                Label("Run Board", systemImage: "rectangle.split.3x1")
            }
            .buttonStyle(WorkspaceButtonStyle(fill: false))
            Menu {
                Button("Rename…") { newName = env.projectName(projectID); renaming = true }
                Divider()
                Button("Move to Trash", role: .destructive) { Task { await env.trashProject(projectID) } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("More for this project")
        }
        .alert("Rename Project", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { await env.projects?.rename(projectID, name: newName) } }
        }
    }

    /// The project's folders (today one; Session 5's multi-folder binding adds rows) and its
    /// access mode, granted and enforced where they always were.
    private var folder: some View {
        let folders = [env.workspaces.workspace(projectID)?.folderPath].compactMap { $0 }
        let mode = env.accessMode(projectID)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Folders").font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                Spacer()
                WorkspaceChip(mode.title, color: AccessModePill.color(mode), symbol: mode.symbol)
                    .help(env.accessEnforced(projectID) ? "Enforced for every chat and run in this project"
                                                        : "Not enforced by the backend yet")
            }
            if folders.isEmpty {
                Text("No folder: chats here can't change files.")
                    .font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            }
            ForEach(folders, id: \.self) { path in
                Label {
                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder").foregroundStyle(Theme.fg2)
                }
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg1)
                .padding(.vertical, 2)
            }
        }
        .padding(10)
        .modifier(WorkspaceCardSurface())
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Instructions").font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
            Text("How the agent works in this project: applied to every chat and agent run here. Guidance only: it never changes the access mode, approves a card or lifts a blocked path.")
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if staticRendering {
                    Text(verbatim: draft.isEmpty ? "For example: answer in British English, cite sources, never touch the vendor folder." : draft)
                        .foregroundStyle(draft.isEmpty ? Theme.fg3 : Theme.fg1)
                        .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                } else {
                    TextEditor(text: $draft)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 120)
                        .accessibilityLabel("Project instructions")
                }
            }
            .font(Theme.Fonts.body)
            .padding(6)
            .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            HStack(spacing: 8) {
                if let version = project?.instructions?.version {
                    Text(verbatim: "Version \(version)").font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
                }
                Spacer()
                if !history.isEmpty {
                    Menu {
                        ForEach(history, id: \.version) { version in
                            Button(Self.versionTitle(version)) { draft = version.text }
                        }
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Load an earlier version into the editor; Save makes it current")
                }
                Button("Save") {
                    Task {
                        if await env.projects?.saveInstructions(projectID, text: draft) == true {
                            env.toast = "Saved. The next prompt in this project uses them."
                            await loadInstructions()
                        } else {
                            env.toast = env.projects?.lastError
                        }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .accent, small: false))
                .disabled(draft == (project?.instructions?.text ?? "") || draft.count > 20_000)
            }
        }
    }

    static func versionTitle(_ version: ProjectInstructionsWire) -> String {
        let date = Date(timeIntervalSince1970: Double(version.savedMs) / 1_000)
        let line = version.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let short = line.count > 40 ? String(line.prefix(39)) + "\u{2026}" : line
        return "Version \(version.version) · \(date.formatted(date: .abbreviated, time: .shortened)) · \(short)"
    }

    private func loadInstructions() async {
        let current = project?.instructions
        if loadedVersion != current?.version {
            draft = current?.text ?? ""
            loadedVersion = current?.version
        }
        history = await env.projects?.history(projectID) ?? []
    }
}

/// View all: every chat of a project, or every normal chat.
struct AllChatsView: View {
    @Bindable var env: WorkspaceEnvironment
    let projectID: String?

    var body: some View {
        let chats = SidebarModel.allChats(in: projectID, chats: env.sidebarChats)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: projectID.map { env.projectName($0) } ?? "Recents")
                        .font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
                    Spacer()
                    Button { Task { await env.newChat(in: projectID) } } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                }
                if chats.isEmpty {
                    Text("No chats yet.").font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
                }
                ForEach(chats) { chat in ChatListRow(chat: chat, env: env) }
            }
            .padding(Theme.Spacing.l)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("All chats")
    }
}

/// One chat: opens it; its menu moves it, renames it or deletes it (Undo).
struct ChatListRow: View {
    let chat: SidebarChat
    @Bindable var env: WorkspaceEnvironment
    var compact = false

    @State private var renaming = false
    @State private var newTitle = ""
    @Environment(\.workspaceNowMs) private var fixedNowMs

    var body: some View {
        Button { env.openChat(chat.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left").foregroundStyle(Theme.fg2)
                Text(verbatim: chat.title).lineLimit(1).foregroundStyle(Theme.fg1)
                Spacer(minLength: 4)
                if !compact {
                    Text(verbatim: InboxCopy.age(fromMs: Int(chat.lastActivity * 1_000), nowMs: nowMs))
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
                }
            }
            .font(compact ? Theme.Fonts.secondaryBody : Theme.Fonts.body)
            .padding(.vertical, compact ? 2 : 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { ChatActionsMenu(chat: chat, env: env, renaming: $renaming, newTitle: $newTitle) }
        .alert("Rename Chat", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { await env.renameChat(chat.id, to: newTitle) } }
        }
        .accessibilityLabel(Text(verbatim: "Chat \(chat.title)"))
    }

    private var nowMs: Int { fixedNowMs ?? Int(Date().timeIntervalSince1970 * 1_000) }
}

struct ChatActionsMenu: View {
    let chat: SidebarChat
    @Bindable var env: WorkspaceEnvironment
    @Binding var renaming: Bool
    @Binding var newTitle: String

    var body: some View {
        let others = env.sidebarSections.projects.filter { $0.id != chat.projectID }
        Menu("Move to Project") {
            ForEach(others) { project in
                Button(project.name) { Task { await env.moveChat(chat.id, to: project.id) } }
            }
        }
        .disabled(others.isEmpty)
        if chat.projectID != nil {
            Button("Move to Recents") { Task { await env.moveChat(chat.id, to: nil) } }
        }
        Button("Rename…") { newTitle = chat.title; renaming = true }
        Divider()
        Button("Delete", role: .destructive) { env.deleteChat(chat.id, title: chat.title) }
    }
}
