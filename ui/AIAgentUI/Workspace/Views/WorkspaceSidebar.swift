//
//  WorkspaceSidebar.swift
//  AIAgentUI
//
//  Session 4. Inbox (count of what needs you), Mission Control (live agents), Workspaces —
//  each with its Run Board and History — New Workspace…, Skills and Settings.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct WorkspaceSidebar: View {
    @Bindable var env: WorkspaceEnvironment

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if staticRendering {
            VStack(alignment: .leading, spacing: 2) { rows }
                .padding(8)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            List(selection: selection) { rows }
                .listStyle(.sidebar)
        }
    }

    private var selection: Binding<WorkspaceDestination?> {
        Binding(get: { env.navigation.destination }, set: { if let next = $0 { env.navigation.destination = next } })
    }

    @ViewBuilder private var rows: some View {
        row("Inbox", symbol: "tray", destination: .inbox, count: env.inbox.badgeCount, alert: env.inbox.badgeCount > 0)
        row("Mission Control", symbol: "square.grid.2x2", destination: .mission, count: env.index.liveIDs.count)
        Section {
            ForEach(env.workspaces.workspaces) { workspace in
                row(workspace.name, symbol: workspace.folderPath == nil ? "tray.full" : "folder",
                    destination: .board(workspace.id), count: liveCount(workspace.id))
                row("History", symbol: "clock.arrow.circlepath", destination: .history(workspace.id), indent: true)
            }
            Button {
                chooseFolder()
            } label: {
                Label("New Workspace…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.fg2)
            .help("Pick a project folder. It becomes a workspace after you approve access to it.")
        } header: {
            Text("Workspaces")
        }
        // Session 6: the current workspace's chats (its runs), live first, one click to switch.
        WorkspaceChatsSection(workspaceID: env.currentWorkspaceID, index: env.index, store: env.store,
                              selectedRunID: env.navigation.selectedRunID, onOpen: { env.openRun($0) })
        Section {
            row("Usage", symbol: "chart.bar.xaxis", destination: .usage)
            row("Skills", symbol: "sparkles", destination: .skills)
            row("Settings", symbol: "gearshape", destination: .settings)
        }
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

    private func chooseFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Workspace"
        panel.message = "Pick the project folder for this workspace."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await env.addWorkspace(folder: url.standardizedFileURL.path) }
        #endif
    }
}
