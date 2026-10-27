//
//  SkillsPane.swift
//  AIAgentUI
//
//  Session 2 · Settings › Skills: the library (Global, then each granted folder), on/off per
//  skill, review and approve (every skill is approved per content hash), import from a GitHub
//  link or a zip with a full preview first, export and remove (to the Trash).
//

import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

struct SkillsPane: View {
    @ObservedObject var model: SkillsLibraryModel
    @State private var link = ""
    @State private var removing: SkillEntryWire?

    static let emptyCopy = "No skills yet. Import one from a GitHub link or a zip, or add a folder "
        + "to ~/.aiagent/skills."

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if let error = model.errorMessage {
                SettingsNoticeRow(text: error, icon: .warn)
            }
            if let review = model.review {
                SkillReviewSection(review: review,
                                   decide: { approve in Task { await model.decideReview(approve: approve) } },
                                   close: { model.closeReview() })
            }
            if let preview = model.importPreview {
                SkillImportSection(preview: preview,
                                   confirm: { replace in Task { _ = await model.confirmImport(replace: replace) } },
                                   cancel: { model.cancelImport() })
            }
            importGroup
            if model.skills.isEmpty && !model.isLoading {
                SettingsCard { SettingsNoticeRow(text: Self.emptyCopy, icon: .book) }
            }
            ForEach(model.sections) { section in
                SettingsGroup(title: section.title, note: Self.note(for: section)) {
                    SettingsCard {
                        ForEach(Array(section.skills.enumerated()), id: \.element.id) { index, skill in
                            if index > 0 { SettingsRowDivider() }
                            row(skill)
                        }
                    }
                }
            }
        }
        .task { await model.reload() }
        .confirmationDialog(
            "Remove “\(removing?.name ?? "")”?", isPresented: removingBinding, titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                if let key = removing?.key { Task { await model.remove(key: key) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The skill's folder goes to the Trash. The agent stops using it in every chat.")
        }
    }

    static func note(for section: SkillsLibraryModel.Section) -> String {
        section.id == "global"
            ? "In ~/.aiagent/skills. Each skill loads only when a task needs it."
            : "In this folder's .aiagent/skills. Available in every chat once approved."
    }

    private var removingBinding: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    // MARK: Import

    private var importGroup: some View {
        SettingsGroup(title: "Import a Skill",
                      note: "From a GitHub link or a zip. You see every file before it's saved.",
                      icon: .book, tile: .purple) {
            SettingsCard {
                SettingsFormRow(icon: .link, label: "GitHub link") {
                    HStack(spacing: Theme.Spacing.s) {
                        TextField("https://github.com/owner/repo/tree/main/skill", text: $link)
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.Fonts.caption)
                            .frame(minWidth: 180)
                            .accessibilityLabel("GitHub link to a skill")
                        Button("Preview") { Task { await model.preview(githubURL: link) } }
                            .buttonStyle(SettingsRowButtonStyle())
                            .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                SettingsRowDivider()
                SettingsFormRow(icon: .folderPlus, label: "Zip file",
                                sub: "A skill folder with its SKILL.md, zipped.") {
                    Button("Choose Zip…") { chooseZip() }
                        .buttonStyle(SettingsRowButtonStyle())
                }
            }
        }
    }

    // MARK: Rows

    private func row(_ skill: SkillEntryWire) -> some View {
        SettingsFormRow(
            icon: skill.hasScripts ? .term : .book,
            label: skill.name,
            mono: SkillsLibraryModel.modesLabel(skill.modes),
            sub: skill.problem ?? skill.description,
            subColor: skill.problem == nil ? Theme.fg2 : Theme.danger
        ) {
            HStack(spacing: Theme.Spacing.s) {
                CapsuleBadge(SkillsLibraryModel.statusLabel(skill.status),
                             color: Self.statusColor(skill.status), size: .small)
                if SkillsLibraryModel.canToggle(skill) {
                    Toggle("", isOn: Binding(
                        get: { skill.enabled },
                        set: { on in Task { await model.setEnabled(key: skill.key, enabled: on) } }))
                        .toggleStyle(SettingsSwitchStyle())
                        .labelsHidden()
                        .accessibilityLabel("Use \(skill.name)")
                } else if skill.status == "needs_review" || skill.status == "denied" {
                    Button("Review") { Task { await model.openReview(key: skill.key) } }
                        .buttonStyle(SettingsRowButtonStyle())
                }
                Menu {
                    Button("Review Files…") { Task { await model.openReview(key: skill.key) } }
                    Button("Export…") { export(skill) }
                    if skill.scope == "global" {
                        Divider()
                        Button("Remove…") { removing = skill }
                    }
                } label: {
                    Icon(.more, size: 13)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("More for \(skill.name)")
            }
        }
    }

    static func statusColor(_ status: String) -> Color {
        switch status {
        case "enabled": return Theme.success
        case "disabled": return Theme.fg3
        case "needs_review": return Theme.warning
        default: return Theme.danger
        }
    }

    // MARK: Files (owner-picked panels only)

    private func chooseZip() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
            Task { @MainActor in await model.preview(zip: data) }
        }
        #endif
    }

    private func export(_ skill: SkillEntryWire) {
        #if os(macOS)
        Task { @MainActor in
            guard let file = await model.export(key: skill.key) else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = file.filename
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                try? file.data.write(to: url, options: .atomic)
            }
        }
        #endif
    }
}
