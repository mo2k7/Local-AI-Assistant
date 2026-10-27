//
//  WorkspaceSkillsHost.swift
//  AIAgentUI
//
//  Session 4. The Skills destination on Session 2's library: review a skill's files and
//  approve exactly that content, import from a zip or a GitHub link (always previewed file by
//  file before anything is saved), write a new skill (its SKILL.md goes through the same
//  preview), export a skill as a zip, and move a global skill to the Trash. Files are only
//  read or written through panels the owner picks. Cancel and the action button are equal;
//  Esc cancels; Return never presses a button.
//

import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

struct WorkspaceSkillsHost: View {
    @Bindable var env: WorkspaceEnvironment
    @ObservedObject var library: SkillsLibraryModel

    private enum Sheet: String, Identifiable {
        case link, newSkill
        var id: String { rawValue }
    }

    @State private var sheet: Sheet?
    @State private var link = ""
    @State private var draft = SkillDraft()
    @State private var removing: SkillRow?

    var body: some View {
        SkillsLibraryView(model: env.skills, workspaceID: env.currentWorkspaceID,
                          workspaceName: env.workspaceName(env.currentWorkspaceID),
                          engineAvailable: env.skillsEngineAvailable, notice: library.errorMessage,
                          actions: SkillsActions(
                              onImport: chooseZip,
                              onImportLink: { link = ""; sheet = .link },
                              onNewSkill: { draft = SkillDraft(); sheet = .newSkill },
                              onReview: { key in Task { await library.openReview(key: key) } },
                              onExport: export,
                              onRemove: { removing = $0 }))
            .sheet(item: $sheet) { which in
                switch which {
                case .link:
                    SkillLinkSheet(link: $link, onCancel: { sheet = nil }, onPreview: {
                        sheet = nil
                        Task { await library.preview(githubURL: link) }
                    })
                case .newSkill:
                    NewSkillSheet(draft: $draft, onCancel: { sheet = nil }, onPreview: {
                        sheet = nil
                        Task { await env.previewNewSkill(draft) }
                    })
                }
            }
            .sheet(isPresented: reviewShown) {
                if let review = library.review {
                    ScrollView {
                        SkillReviewSection(review: review,
                                           decide: { approve in Task { await library.decideReview(approve: approve) } },
                                           close: { library.closeReview() })
                            .padding(Theme.Spacing.l)
                    }
                    .frame(width: 640, height: 600)
                    .background(Theme.panelBackground)
                }
            }
            .sheet(isPresented: previewShown) {
                if let preview = library.importPreview {
                    ScrollView {
                        SkillImportSection(preview: preview,
                                           confirm: { replace in
                                               Task {
                                                   if await library.confirmImport(replace: replace) {
                                                       env.toast = "Added \(preview.name). Turn it on where you want it."
                                                   }
                                               }
                                           },
                                           cancel: { library.cancelImport() })
                            .padding(Theme.Spacing.l)
                    }
                    .frame(width: 640, height: 600)
                    .background(Theme.panelBackground)
                }
            }
            .confirmationDialog(Text(verbatim: "Remove \u{201C}\(removing?.name ?? "")\u{201D}?"),
                                isPresented: removingShown, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive) {
                    if let key = removing?.id { Task { await library.remove(key: key) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The skill's folder goes to the Trash. Agents stop using it in every workspace.")
            }
    }

    private var reviewShown: Binding<Bool> {
        Binding(get: { library.review != nil }, set: { if !$0 { library.closeReview() } })
    }

    private var previewShown: Binding<Bool> {
        Binding(get: { library.importPreview != nil }, set: { if !$0 { library.cancelImport() } })
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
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
            Task { @MainActor in await library.preview(zip: data) }
        }
        #endif
    }

    private func export(_ key: String) {
        #if os(macOS)
        Task { @MainActor in
            guard let file = await library.export(key: key) else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = file.filename
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                do {
                    try file.data.write(to: url, options: .atomic)
                    env.toast = "Exported \(file.filename)."
                } catch {
                    env.toast = "Couldn't save the zip."
                }
            }
        }
        #endif
    }
}

/// Import from a GitHub link: the backend fetches it through its SSRF proxy and previews it.
struct SkillLinkSheet: View {
    @Binding var link: String
    let onCancel: () -> Void
    let onPreview: () -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        let empty = link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            Text("Import from Link").font(Theme.Fonts.sheetTitle).foregroundStyle(Theme.fg1)
            Text("A GitHub link to a skill folder or its SKILL.md. You see every file before anything is saved.")
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if staticRendering {
                    Text(verbatim: empty ? "https://github.com/owner/repo/tree/main/skill" : link)
                        .foregroundStyle(empty ? Theme.fg3 : Theme.fg1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("https://github.com/owner/repo/tree/main/skill", text: $link)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("GitHub link to a skill")
                }
            }
            .font(Theme.Fonts.body)
            .padding(8)
            .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            HStack(spacing: 8) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(WorkspaceButtonStyle(small: false))
                    .keyboardShortcut(.cancelAction)
                Button("Preview", action: onPreview)
                    .buttonStyle(WorkspaceButtonStyle(kind: .accent, small: false))
                    .disabled(empty)
            }
            .padding(.top, 6)
        }
        .padding(Theme.Spacing.l)
        .frame(width: 460)
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Import from Link")
    }
}

/// New Skill: name, when to use it, its modes and its instructions, previewed like any import.
struct NewSkillSheet: View {
    @Binding var draft: SkillDraft
    let onCancel: () -> Void
    let onPreview: () -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering

    static let modes: [(id: String, title: String)] = [("code", "Code"), ("research", "Research"), ("assistant", "Assistant")]

    var body: some View {
        let problem = draft.problem
        VStack(alignment: .leading, spacing: 0) {
            Text("New Skill").font(Theme.Fonts.sheetTitle).foregroundStyle(Theme.fg1).padding(.bottom, 4)
            Text("A skill is instructions the agent loads when a task needs them. It never grants permissions.")
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
            label("Name")
            field("lab-report", text: $draft.name, accessibility: "Skill name")
            label("Use It When")
            field("Writing a lab report from measurements", text: $draft.description, accessibility: "When to use it")
            label("Modes")
            HStack(spacing: 6) {
                ForEach(Self.modes, id: \.id) { mode in
                    let on = draft.modes.contains(mode.id)
                    Button {
                        if on { draft.modes.removeAll { $0 == mode.id } } else { draft.modes.append(mode.id) }
                    } label: {
                        WorkspaceChip(mode.title, color: on ? Theme.accent : Theme.fg2, symbol: on ? "checkmark" : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                Text(draft.modes.isEmpty ? "None picked: every mode." : "")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg3)
            }
            label("Instructions")
            Group {
                if staticRendering {
                    Text(verbatim: draft.instructions.isEmpty ? "Steps, templates and checks the agent follows." : draft.instructions)
                        .foregroundStyle(draft.instructions.isEmpty ? Theme.fg3 : Theme.fg1)
                        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
                } else {
                    TextEditor(text: $draft.instructions)
                        .scrollContentBackground(.hidden)
                        .frame(height: 120)
                        .accessibilityLabel("Instructions")
                }
            }
            .font(Theme.Fonts.body)
            .padding(6)
            .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            if let problem, !(draft.name.isEmpty && draft.description.isEmpty) {
                Text(verbatim: problem)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.danger)
                    .padding(.top, 8)
            }
            HStack(spacing: 8) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(WorkspaceButtonStyle(small: false))
                    .keyboardShortcut(.cancelAction)
                Button("Preview", action: onPreview)
                    .buttonStyle(WorkspaceButtonStyle(kind: .accent, small: false))
                    .disabled(problem != nil)
            }
            .padding(.top, 16)
        }
        .padding(Theme.Spacing.l)
        .frame(width: 480)
        .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New Skill")
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .font(Theme.Fonts.buttonSmall)
            .foregroundStyle(Theme.fg2)
            .padding(.top, 12)
            .padding(.bottom, 6)
    }

    @ViewBuilder private func field(_ placeholder: String, text: Binding<String>, accessibility: String) -> some View {
        Group {
            if staticRendering {
                Text(verbatim: text.wrappedValue.isEmpty ? placeholder : text.wrappedValue)
                    .foregroundStyle(text.wrappedValue.isEmpty ? Theme.fg3 : Theme.fg1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(accessibility)
            }
        }
        .font(Theme.Fonts.body)
        .padding(8)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
    }
}
