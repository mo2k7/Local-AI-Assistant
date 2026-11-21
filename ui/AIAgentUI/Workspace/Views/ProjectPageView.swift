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
#if os(macOS)
import AppKit
#endif

struct ProjectPageView: View {
    @Bindable var env: WorkspaceEnvironment
    let projectID: String

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @State private var history: [ProjectInstructionsWire] = []
    @State private var renaming = false
    @State private var newName = ""

    private var project: ProjectWire? { env.projects?.project(projectID) }

    private var draft: Binding<String> {
        Binding(
            get: { env.instructionDrafts.text(for: projectID, saved: project?.instructions) },
            set: { env.instructionDrafts.edit(projectID, text: $0, saved: project?.instructions) }
        )
    }

    var body: some View {
        let chats = SidebarModel.allChats(in: projectID, chats: env.sidebarChats)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header
                recentChats(chats)
                folder
                instructions
            }
            .padding(Theme.Spacing.l)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .task(id: "\(projectID)#\(project?.instructions?.version ?? -1)") {
            let versions = await env.projects?.history(projectID) ?? []
            if !Task.isCancelled { history = versions }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "Project \(env.projectName(projectID))"))
    }

    private func recentChats(_ chats: [SidebarChat]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("Chats")
                    .font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { Task { await env.newChat(in: projectID) } } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
                .disabled(env.projects?.isAvailable != true)
            }
            if chats.isEmpty {
                Text("No chats yet. A chat here uses this project's instructions and memory.")
                    .font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            } else {
                ForEach(chats.prefix(SidebarModel.chatsPerProject)) { chat in
                    ChatListRow(chat: chat, env: env)
                }
                if chats.count > SidebarModel.chatsPerProject {
                    Button("View All \(chats.count) Chats") { env.navigation.destination = .allChats(projectID) }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                projectTitle.fixedSize()
                Spacer(minLength: Theme.Spacing.s)
                projectActions.fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                projectTitle
                projectActions
            }
        }
        .alert("Rename Project", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                Task {
                    await env.projects?.rename(projectID, name: newName)
                    if let error = env.projects?.lastError { env.toast = error }
                }
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var projectTitle: some View {
        Label {
            Text(verbatim: env.projectName(projectID))
                .font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "folder").foregroundStyle(Theme.accent)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var projectActions: some View {
        HStack(spacing: Theme.Spacing.s) {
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
            .disabled(env.projects?.isAvailable != true)
        }
    }

    /// The project's folders, each granted through the permission path and optionally Read Only
    /// (only ever tightening); its access mode; the known Mac-shell read gap, stated plainly.
    private var folder: some View {
        let folders = env.projectFolders(projectID)
        let enforced = env.accessEnforced(projectID)
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    folderHeading
                    Spacer(minLength: Theme.Spacing.s)
                    addFolderButton
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    folderHeading
                    addFolderButton
                }
            }
            if folders.isEmpty {
                Text("This project has no folders.")
                    .font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            }
            if !enforced {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text(verbatim: ProjectFolderCopy.notEnforced)
                        .font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                    if env.access != nil && !folders.isEmpty {
                        Button("Enforce\u{2026}") { Task { await env.enforceProject(projectID) } }
                            .buttonStyle(WorkspaceButtonStyle(fill: false))
                            .help("Limit this project's chats and runs to its folders and mode. You approve it with Touch ID or your password.")
                    }
                }
            }
            ForEach(folders, id: \.path) { item in
                HStack(spacing: 8) {
                    Label {
                        Text(verbatim: (item.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: item.readOnly ? "lock" : "folder").foregroundStyle(Theme.fg2)
                    }
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg1)
                    .help(Text(verbatim: item.path))
                    Spacer(minLength: 8)
                    if env.access != nil && enforced && !staticRendering {
                        Toggle("Read Only", isOn: Binding(get: { item.readOnly }, set: { on in
                            Task { await env.setProjectFolderReadOnly(projectID, path: item.path, on) }
                        }))
                        .toggleStyle(.checkbox)
                        .font(Theme.Fonts.caption)
                        .accessibilityLabel(Text(verbatim: "Read only for \(item.path)"))
                        .help(item.readOnly ? "Turning this off asks for Touch ID" : "The agent can read but not change it")
                        Button { Task { await env.removeProjectFolder(projectID, path: item.path) } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.fg2)
                        .accessibilityLabel(Text(verbatim: "Remove \(item.path) from this project"))
                    } else if item.readOnly {
                        WorkspaceChip("Read Only", color: Theme.fg2, symbol: "lock")
                    }
                }
                .padding(.vertical, 2)
            }
            Text(verbatim: ProjectFolderCopy.readGap)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .modifier(WorkspaceCardSurface())
    }

    private var folderHeading: some View {
        let mode = env.accessMode(projectID)
        return HStack(spacing: Theme.Spacing.s) {
            Text("Folders")
                .font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                .accessibilityAddTraits(.isHeader)
            WorkspaceChip(mode.title, color: AccessModePill.color(mode), symbol: mode.symbol)
                .help(env.accessEnforced(projectID) ? "Enforced for every chat and run in this project"
                                                    : "Not enforced by the backend yet")
        }
    }

    @ViewBuilder private var addFolderButton: some View {
        if env.access != nil {
            Button { chooseFolder() } label: { Label("Add Folder…", systemImage: "folder.badge.plus") }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
                .help("Grant a folder to this project. You approve it with Touch ID or your password.")
        }
    }

    private func chooseFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        panel.message = "Pick a folder for this project. You approve it with Touch ID or your password."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await env.addProjectFolder(projectID, path: url.standardizedFileURL.path) }
        #endif
    }

    private var instructions: some View {
        let text = draft.wrappedValue
        // The backend counts Unicode code points for the 20,000-character limit.
        let excess = text.unicodeScalars.count - 20_000
        return VStack(alignment: .leading, spacing: 8) {
            Text("Instructions").font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                .accessibilityAddTraits(.isHeader)
            Text("Chats and agent runs in this project follow these instructions. Access rules, approval cards and blocked paths still apply.")
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if staticRendering {
                    Text(verbatim: draft.wrappedValue.isEmpty ? "For example: answer in British English, cite sources, never touch the vendor folder." : draft.wrappedValue)
                        .foregroundStyle(draft.wrappedValue.isEmpty ? Theme.fg3 : Theme.fg1)
                        .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                } else {
                    TextEditor(text: draft)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 120)
                        .accessibilityLabel("Project instructions")
                }
            }
            .font(Theme.Fonts.body)
            .padding(6)
            .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            if excess > 0 {
                Text("Shorten the instructions to 20,000 characters to save them.")
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.danger)
            }
            HStack(spacing: 8) {
                if let version = project?.instructions?.version {
                    Text(verbatim: "Version \(version)").font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
                }
                Spacer()
                if !history.isEmpty {
                    Menu {
                        ForEach(history, id: \.version) { version in
                            Button(Self.versionTitle(version)) { draft.wrappedValue = version.text }
                        }
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Load an earlier version into the editor; Save makes it current")
                }
                Button(env.instructionDrafts.isSaving(projectID) ? "Saving…" : "Save") {
                    let submitted = draft.wrappedValue
                    guard env.instructionDrafts.beginSave(projectID, text: submitted) else { return }
                    Task {
                        let succeeded = await env.projects?.saveInstructions(projectID, text: submitted) == true
                        env.instructionDrafts.finishSave(projectID, saved: project?.instructions, succeeded: succeeded)
                        if succeeded {
                            env.toast = "Saved. The next prompt in this project uses them."
                        } else {
                            env.toast = env.projects?.lastError
                        }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(kind: .accent, small: false, fill: false))
                .disabled(env.projects?.isAvailable != true || env.instructionDrafts.isSaving(projectID)
                          || text == (project?.instructions?.text ?? "") || excess > 0)
            }
        }
    }

    static func versionTitle(_ version: ProjectInstructionsWire) -> String {
        let date = Date(timeIntervalSince1970: Double(version.savedMs) / 1_000)
        let line = version.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let short = line.count > 40 ? String(line.prefix(39)) + "\u{2026}" : line
        return "Version \(version.version) · \(date.formatted(date: .abbreviated, time: .shortened)) · \(short)"
    }


}

/// View all: every chat of a project, or every normal chat, with a search over their titles.
/// ⌫ or ⌘⌫ deletes the selected chat (with Undo, ⌘Z); Return or a double-click opens it.
struct AllChatsView: View {
    @Bindable var env: WorkspaceEnvironment
    let projectID: String?

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @State private var query = ""
    @State private var selection: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let all = SidebarModel.allChats(in: projectID, chats: env.sidebarChats)
        let chats = SidebarModel.search(all, query: query)
        let visibleSelection = SidebarModel.visibleSelection(selection, in: chats)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: projectID.map { env.projectName($0) } ?? "Recents")
                    .font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { Task { await env.newChat(in: projectID) } } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
                .disabled(env.projects?.isAvailable != true)
            }
            if !all.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg3).accessibilityHidden(true)
                    TextField("Search chats", text: $query)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityLabel("Search chats")
                    if !query.isEmpty {
                        Button {
                            query = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Theme.fg2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear chat search")
                        .help("Clear chat search")
                    }
                }
                .font(Theme.Fonts.body)
                .padding(.horizontal, 8)
                .frame(height: Theme.Size.button)
                .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            }
            if all.isEmpty {
                Text("No chats yet.").font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            } else if chats.isEmpty {
                Text(verbatim: SidebarModel.noMatches(query)).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            }
            if staticRendering {
                ForEach(chats) { chat in ChatListRow(chat: chat, env: env) }
            } else if !chats.isEmpty {
                List(selection: $selection) {
                    ForEach(chats) { chat in ChatListRow(chat: chat, env: env).tag(chat.id) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onDeleteCommand { env.deleteSelectedChat(visibleSelection) }
                .onKeyPress(.delete, phases: .down) { press in
                    guard press.modifiers == .command, let visibleSelection else { return .ignored }
                    env.deleteSelectedChat(visibleSelection)
                    return .handled
                }
                .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { ids in
                    if let id = SidebarModel.visibleSelection(ids.first, in: chats) { env.openChat(id) }
                })
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: 760, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: visibleSelection) { _, id in selection = id }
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
                .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .accessibilityLabel(Text(verbatim: "Chat \(chat.title)"))
        .help(Text(verbatim: chat.title))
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
