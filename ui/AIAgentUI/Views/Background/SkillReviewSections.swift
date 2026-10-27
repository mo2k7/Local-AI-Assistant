//
//  SkillReviewSections.swift
//  AIAgentUI
//
//  Session 2 · What the owner sees before approving a skill or adding an import: every file,
//  verbatim, or marked "not shown" with why (docs/skills-inbox-protocol.md §1.6–1.7). Shown
//  inline in the Skills pane (a native sheet is invisible in the compact panel). Deny/Cancel
//  and Approve/Add are equal weight; Return presses nothing; Esc denies.
//

import SwiftUI

/// The text a review or import preview shows, file by file (pure; tested).
enum SkillReviewContent {
    struct Line: Identifiable, Equatable {
        let id: String
        let path: String
        let body: String
        let shown: Bool
    }

    static func lines(_ files: [SkillFileWire]) -> [Line] {
        files.map { file in
            Line(id: file.path, path: file.path,
                 body: file.shown ? (file.text ?? "") : (file.note ?? "Not shown"),
                 shown: file.shown)
        }
    }
}

/// One file's verbatim text in a scrollable, selectable block.
struct SkillFileBlock: View {
    let line: SkillReviewContent.Line

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: 6) {
                Icon(line.path.hasPrefix("scripts/") ? .term : .file, size: 11)
                    .foregroundStyle(Theme.fg2)
                Text(line.path)
                    .font(Theme.Fonts.mono)
                    .foregroundStyle(Theme.fg1)
                if !line.shown {
                    CapsuleBadge("Not shown", color: Theme.warning, icon: .warn, size: .small)
                }
            }
            ScrollView {
                Text(line.body)
                    .font(line.shown ? Theme.Fonts.mono : Theme.Fonts.caption)
                    .foregroundStyle(line.shown ? Theme.fg1 : Theme.fg2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.s)
            }
            .frame(maxHeight: 180)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
                .fill(Theme.inputBackground))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line.shown ? "\(line.path): \(line.body)" : "\(line.path), \(line.body)")
    }
}

/// Approve or deny the exact content of a skill.
struct SkillReviewSection: View {
    let review: SkillReviewWire
    let decide: @MainActor (Bool) -> Void
    let close: @MainActor () -> Void

    var body: some View {
        SettingsGroup(
            title: "Review “\(review.name)”",
            note: "Approving lets the agent read these instructions when a task matches. They "
                + "can't change what the agent is allowed to do, and any change to these files "
                + "needs a new review.",
            icon: .eye, tile: .orange,
            action: .init(title: "Close", icon: .x, perform: close)
        ) {
            SettingsCard {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    if let problem = review.problem {
                        SettingsNoticeRow(text: problem, icon: .warn)
                    }
                    ForEach(SkillReviewContent.lines(review.files)) { line in
                        SkillFileBlock(line: line)
                    }
                    EqualButtonRow([
                        .init(id: "deny", title: "Deny", icon: .x, role: .deny) { decide(false) },
                        .init(id: "approve", title: "Approve", icon: .check,
                              isEnabled: review.approvable,
                              help: review.approvable ? nil : review.problem) { decide(true) },
                    ])
                }
                .padding(Theme.Spacing.m)
            }
        }
    }
}

/// Everything an import would save, before anything is written.
struct SkillImportSection: View {
    let preview: SkillImportPreviewWire
    let confirm: @MainActor (Bool) -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        SettingsGroup(
            title: preview.replaces ? "Replace “\(preview.name)”?" : "Add “\(preview.name)”?",
            note: "From \(preview.source). Nothing is saved until you add it."
                + (preview.replaces ? " The skill it replaces goes to the Trash." : ""),
            icon: .book, tile: .purple
        ) {
            SettingsCard {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text(preview.description)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.fg1)
                    Text(SkillsLibraryModel.modesLabel(preview.modes))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                    if let problem = preview.problem {
                        SettingsNoticeRow(text: problem, icon: .warn)
                    }
                    ForEach(SkillReviewContent.lines(preview.files)) { line in
                        SkillFileBlock(line: line)
                    }
                    EqualButtonRow([
                        .init(id: "cancel", title: "Cancel", icon: .x, role: .deny) { cancel() },
                        .init(id: "add", title: preview.replaces ? "Replace Skill" : "Add Skill",
                              icon: .plus, isEnabled: preview.approvable,
                              help: preview.approvable ? nil : preview.problem) {
                            confirm(preview.replaces)
                        },
                    ])
                }
                .padding(Theme.Spacing.m)
            }
        }
    }
}
