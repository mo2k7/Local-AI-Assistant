//
//  SkillsLibraryView.swift
//  AIAgentUI
//
//  Session 4 (Skills library). Every skill (a folder with a SKILL.md), enabled per
//  workspace, with its scope, modes, review status and when it was last used. Import a zip
//  or a GitHub link, or write a new skill; review, export or remove one (Session 2's
//  `skill.*`: every import is previewed file by file and approved by its exact content).
//

import SwiftUI

struct SkillsActions {
    var onImport: @MainActor () -> Void = {}
    var onImportLink: @MainActor () -> Void = {}
    var onNewSkill: @MainActor () -> Void = {}
    var onReview: @MainActor (String) -> Void = { _ in }
    var onExport: @MainActor (String) -> Void = { _ in }
    /// Global skills go to the Trash (after the owner confirms); project skills stay in their folder.
    var onRemove: @MainActor (SkillRow) -> Void = { _ in }
}

struct SkillsLibraryView: View {
    @Bindable var model: SkillsShelfModel
    let workspaceID: String
    let workspaceName: String
    /// Session 2's skills engine is on the backend.
    let engineAvailable: Bool
    /// The library's own message (a refused import, a busy library).
    var notice: String? = nil
    let actions: SkillsActions

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @Environment(\.workspaceNowMs) private var fixedNowMs

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Skills").font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
                Text(verbatim: "Choose which skills agents in \(workspaceName) may use. A skill is a folder with a SKILL.md; it never grants permissions.")
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg2)
                HStack(spacing: 8) {
                    search
                    Spacer(minLength: 8)
                    Button(action: actions.onImport) { Label("Import Skill…", systemImage: "square.and.arrow.down") }
                        .help("A zipped skill folder with its SKILL.md. You see every file before it's saved.")
                    Button(action: actions.onImportLink) { Label("Import from Link…", systemImage: "link") }
                    Button(action: actions.onNewSkill) { Label("New Skill", systemImage: "folder.badge.plus") }
                }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
                .disabled(!engineAvailable)
                if !engineAvailable {
                    Text("Skills arrive with the skills engine. Folders in ~/.aiagent/skills show here once it's running.")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg3)
                }
                if let error = model.lastError ?? notice {
                    Text(verbatim: error).font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
                }
            }
            .padding(Theme.Spacing.l)
            Divider()
            if model.filtered.isEmpty {
                Text(model.rows.isEmpty ? "No skills yet." : "No matching skills.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if staticRendering {
                list
            } else {
                ScrollView { list }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skills")
    }

    @ViewBuilder private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg3)
            if staticRendering {
                Text("Search Skills").foregroundStyle(Theme.fg3)
            } else {
                TextField("Search Skills", text: $model.query).textFieldStyle(.plain)
            }
        }
        .font(Theme.Fonts.secondaryBody)
        .padding(.horizontal, 8)
        .frame(width: 220, height: Theme.Size.button)
        .background(Theme.neutralFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
    }

    private var list: some View {
        LazyVStack(spacing: 6) {
            ForEach(model.filtered) { skill in row(skill) }
        }
        .padding(Theme.Spacing.m)
    }

    private func row(_ skill: SkillRow) -> some View {
        let on = skill.enabledIn.contains(workspaceID)
        let now = fixedNowMs ?? Int(Date().timeIntervalSince1970 * 1_000)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 26, height: 26)
                .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.smallButton))
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: skill.name).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                Text(verbatim: skill.description).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2).lineLimit(2)
                ChipFlow(spacing: 4) {
                    WorkspaceChip(skill.scope == "project" ? "Project" : "Global", color: Theme.fg2)
                    ForEach(skill.modes, id: \.self) { mode in WorkspaceChip(mode.capitalized, color: Theme.statusToolCall) }
                    if skill.hasScripts { WorkspaceChip("Scripts", color: Theme.fg2, symbol: "terminal") }
                    if let status = SkillsShelfModel.statusTitle(skill.status) {
                        Button { actions.onReview(skill.id) } label: {
                            WorkspaceChip(status, color: Theme.warning, symbol: "exclamationmark.triangle")
                        }
                        .buttonStyle(.plain)
                        .help("Review this skill's files before it can be used")
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if staticRendering {
                    WorkspaceChip(on ? "On" : "Off", color: on ? Theme.success : Theme.fg3)
                } else {
                    Toggle(isOn: Binding(get: { on }, set: { _ in Task { await model.toggle(skill.id, workspaceID: workspaceID) } })) {
                        Text(verbatim: "Enabled in \(workspaceName)")
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .disabled(!engineAvailable || !SkillsShelfModel.canToggle(skill.status))
                    .accessibilityLabel(Text(verbatim: "\(skill.name) enabled in \(workspaceName)"))
                }
                HStack(spacing: 4) {
                    Text(verbatim: SkillsShelfModel.lastUsedLabel(skill.lastUsedMs, nowMs: now))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg3)
                    if engineAvailable { more(skill) }
                }
            }
        }
        .padding(10)
        .modifier(WorkspaceCardSurface())
    }

    private func more(_ skill: SkillRow) -> some View {
        Menu {
            Button("Review Files…") { actions.onReview(skill.id) }
            Button("Export…") { actions.onExport(skill.id) }
            if skill.scope == "global" {
                Divider()
                Button("Remove…") { actions.onRemove(skill) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: "More for \(skill.name)"))
    }
}
