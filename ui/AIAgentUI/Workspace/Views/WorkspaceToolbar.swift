//
//  WorkspaceToolbar.swift
//  AIAgentUI
//
//  Session 4. Always visible: ⌘K search, the workspace's access mode (Read Only neutral,
//  Edit Approved Files blue, Full Access red; loosening asks for Touch ID), how many agents
//  are working, today's spend, the Inbox bell and New Run.
//

import SwiftUI

struct WorkspaceToolbar: ToolbarContent {
    @Bindable var env: WorkspaceEnvironment

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Button { AppNavigation.shared.palette.open() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    Text("Search runs, skills, files, commands")
                    Spacer(minLength: 16)
                    KeyHint(text: "⌘K")
                }
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg3)
                .padding(.horizontal, 9)
                .frame(minWidth: 280, maxWidth: 360)
                .frame(height: Theme.Size.button)
                .background(Theme.neutralFill, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            }
            .buttonStyle(.plain)
            .help("Search runs, skills, files and commands (⌘K)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            AccessModePill(env: env)
            RunActivityStatus(working: env.index.liveIDs.count)
            Text(verbatim: env.spend.label)
                .font(Theme.Fonts.monoTimer)
                .foregroundStyle(env.spend.blocked ? Theme.danger : Theme.fg2)
                .help(env.spend.limitUSD == nil ? "No daily limit set" : "Daily spend limit")
            Button { env.navigation.destination = .inbox } label: {
                Image(systemName: "bell")
                    .overlay(alignment: .topTrailing) {
                        if env.inbox.badgeCount > 0 {
                            Text(verbatim: "\(env.inbox.badgeCount)")
                                .font(Theme.Fonts.badgeSmall)
                                .foregroundStyle(Theme.onFill)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 15, minHeight: 15)
                                .background(Theme.danger, in: Capsule())
                                .offset(x: 9, y: -7)
                        }
                    }
            }
            .help("Inbox")
            .accessibilityLabel(Text(verbatim: "Inbox, \(env.inbox.badgeCount) waiting"))
            Button { env.isNewRunSheetPresented = true } label: { Label("New Run", systemImage: "plus") }
                .help("Start a run in this workspace (⌘N)")
        }
    }
}

struct AccessModePill: View {
    @Bindable var env: WorkspaceEnvironment

    static func color(_ mode: WorkspaceAccessMode) -> Color {
        switch mode {
        case .readOnly: return Theme.fg2
        case .edit: return Theme.accent
        case .full: return Theme.danger
        }
    }

    var body: some View {
        let mode = env.workspaces.workspace(env.currentWorkspaceID)?.mode ?? .readOnly
        Menu {
            ForEach(WorkspaceAccessMode.allCases, id: \.self) { option in
                Button { Task { await env.setMode(option) } } label: {
                    Label(option.title, systemImage: option.symbol)
                }
                .disabled(option == .edit && env.workspaces.workspace(env.currentWorkspaceID)?.folderPath == nil)
            }
        } label: {
            Label(mode.title, systemImage: mode.symbol)
                .font(Theme.Fonts.buttonSmall)
                .foregroundStyle(Self.color(mode))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Self.color(mode).opacity(mode == .readOnly ? 0.1 : 0.15), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Access for this workspace. More access asks for Touch ID; less applies at once. Not enforced by the backend yet.")
        .accessibilityLabel(Text(verbatim: "Access: \(mode.title)"))
    }
}

/// Agents working now, as dots (one per agent, up to eight) and a count.
struct RunActivityStatus: View {
    let working: Int

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                ForEach(0..<min(max(working, 1), 8), id: \.self) { index in
                    Circle()
                        .fill(index < working ? Theme.success : Theme.emptyTrack)
                        .frame(width: 6, height: 6)
                }
            }
            Text(verbatim: "\(working)")
                .font(Theme.Fonts.badge)
                .foregroundStyle(Theme.fg2)
                .monospacedDigit()
        }
        .help("\(working) agents working")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(working) agents working"))
    }
}
