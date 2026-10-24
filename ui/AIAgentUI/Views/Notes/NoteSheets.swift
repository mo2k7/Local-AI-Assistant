//
//  NoteSheets.swift
//  AIAgentUI
//
//  Redesign T08: the old notes panel's editing tools, kept reachable from the
//  drawer's More menus and restyled with `Theme`: edit in place (title and
//  markdown), version history with Restore (`notes.list_versions`), and New Note
//  (`notes.create`, a new tab).
//

import SwiftUI

// MARK: - Edit

/// Replaces the reader while a note is edited. The session pad keeps its title.
struct NoteEditorView: View {
    @Binding var title: String
    @Binding var content: String
    let isSessionPad: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !isSessionPad {
                NoteTextField(placeholder: "Title", text: $title)
            }
            NoteTextEditor(text: $content)
            HStack(spacing: 8) {
                if isSessionPad {
                    Text("Session Notes is the default destination for agent note-taking.")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .buttonStyle(NeutralButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: onSave)
                    .buttonStyle(NeutralButtonStyle())
                    .disabled(!canSave)
            }
        }
        .padding(.top, 12)
        .padding(.horizontal, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Single-line field: height 28, radius 7, `input-bg`, 0.5 stroke, `500 13px`.
struct NoteTextField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        TextField(placeholder, text: $text, prompt: Text(placeholder).foregroundStyle(Theme.fg3))
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(shape.fill(Theme.inputBackground))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }
}

/// Markdown editor: radius 8, `input-bg`, 0.5 stroke, `400 13px`.
struct NoteTextEditor: View {
    @Binding var text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        TextEditor(text: $text)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(Theme.fg1)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(shape.fill(Theme.inputBackground))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .frame(maxHeight: .infinity)
    }
}

// MARK: - New note

struct NewNoteSheet: View {
    @State private var title = ""
    @State private var content = ""
    let onCancel: () -> Void
    let onCreate: (_ title: String, _ content: String) -> Void

    private var trimmedContent: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Note")
                .font(Theme.Fonts.sheetTitle)
                .foregroundStyle(Theme.fg1)
            NoteTextField(placeholder: "Title", text: $title)
            NoteTextEditor(text: $content)
                .frame(minHeight: 180)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .buttonStyle(NeutralButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Create Note") {
                    let resolved = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedContent.isEmpty else { return }
                    onCreate(resolved.isEmpty ? "New Tab" : resolved, trimmedContent)
                }
                .buttonStyle(NeutralButtonStyle())
                .disabled(trimmedContent.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 420)
        .glassShell(radius: Theme.Radius.sheet, depth: .floating)
    }
}

// MARK: - Version history

struct NoteVersionHistoryView: View {
    let versions: [IPCNoteVersion]
    let isLoading: Bool
    let onClose: () -> Void
    let onRestore: (String) -> Void

    private static let versionDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Icon(.history, size: 13, weight: .medium)
                    .foregroundStyle(Theme.accent)
                Text("Version History")
                    .font(Theme.Fonts.sheetTitle)
                    .foregroundStyle(Theme.fg1)
                Spacer(minLength: 0)
                Button("Close", action: onClose)
                    .buttonStyle(SmallNeutralButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
            if isLoading {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading history…")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Theme.fg2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if versions.isEmpty {
                Text("No previous versions")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(versions) { version in
                            versionRow(version)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(width: 440, height: 400)
        .glassShell(radius: Theme.Radius.sheet, depth: .floating)
    }

    private func versionRow(_ version: IPCNoteVersion) -> some View {
        let stripped = Note.stripHTMLComment(
            Note.stripHTMLComment(version.content, prefix: "<!-- note-type:"),
            prefix: "<!-- tags:"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.versionDateFormatter.string(from: version.date))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.fg2)
                Spacer(minLength: 0)
                Button("Restore") { onRestore(version.content) }
                    .buttonStyle(SmallNeutralButtonStyle())
            }
            Text(stripped)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Theme.fg1)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.insetFill))
    }
}
