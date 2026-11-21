//
//  NotesDrawerView.swift
//  AIAgentUI
//
//  Redesign T08 · Notes 1b "List and reader side by side"
//  (reference/NotesPanel.anatomy.md, variant b): 600 pt drawer with a 48 pt
//  header (title, count, search, More, close), tag chips, and a 228 pt list
//  (Pinned, then groups) beside the reader.
//
//  The view is data-in / actions-out: `NotesPanelView` feeds it live notes from
//  `AppState` and wires the actions to the existing `notes.*` IPC; Previews feed it
//  the fixture notes in NotesPreviews.swift.
//

import SwiftUI

/// What the drawer can do. A nil action hides its control.
struct NotesDrawerActions {
    var close: @MainActor () -> Void = {}
    var setPinned: (@MainActor (NoteItem, Bool) -> Void)?
    var canPin: @MainActor (NoteItem) -> Bool = { _ in true }
    var ask: (@MainActor (NoteItem) -> Void)?
    /// Non-nil while Ask can't send (disconnected, or a task is running).
    var askUnavailableReason: String?
    /// The "From:" link's task name. Nil hides the link.
    var sourceLabel: @MainActor (NoteItem) -> String? = { _ in nil }
    /// Opens the source task; returns a toast, if any.
    var openSource: (@MainActor (NoteItem) -> String?)?
    /// A `[[note-id]]` link in a note was clicked (id prefix).
    var openNoteLink: @MainActor (String) -> Void = { _ in }
    var newNote: (@MainActor () -> Void)?
    var exportMarkdown: (@MainActor () -> Void)?
    var exportPlainText: (@MainActor () -> Void)?
    var edit: (@MainActor (NoteItem) -> Void)?
    var showHistory: (@MainActor (NoteItem) -> Void)?
    var delete: (@MainActor (NoteItem) -> Void)?
    var canDelete: @MainActor (NoteItem) -> Bool = { _ in true }
}

struct NotesDrawerView<Editor: View>: View {
    let notes: [NoteItem]
    var groups: [String] = []
    @Binding var selection: String?
    var isLoading = false
    var now = Date()
    var actions = NotesDrawerActions()
    var editingNoteID: String?
    @ViewBuilder var editor: (NoteItem) -> Editor

    @State private var query: String
    @State private var tag: String?
    @State private var toast: ToastState?
    @Environment(\.staticSnapshotRendering) private var staticRendering

    private struct ToastState: Equatable {
        let id = UUID()
        let text: String
    }

    init(notes: [NoteItem], groups: [String] = [], selection: Binding<String?>, isLoading: Bool = false,
         now: Date = Date(), actions: NotesDrawerActions = NotesDrawerActions(),
         initialQuery: String = "", initialTag: String? = nil,
         editingNoteID: String? = nil, @ViewBuilder editor: @escaping (NoteItem) -> Editor) {
        self.notes = notes
        self.groups = groups
        self._selection = selection
        self.isLoading = isLoading
        self.now = now
        self.actions = actions
        self.editingNoteID = editingNoteID
        self.editor = editor
        self._query = State(initialValue: initialQuery)
        self._tag = State(initialValue: initialTag)
    }

    private var sections: [NotesDrawerSection] {
        NotesDrawerFilter.sections(notes, groups: groups, query: query, tag: tag)
    }

    private var selectedNote: NoteItem? {
        guard let selection else { return nil }
        return notes.first { $0.id == selection }
    }

    var body: some View {
        let sections = sections
        let shown = sections.reduce(0) { $0 + $1.notes.count }
        VStack(spacing: 0) {
            header(shown: shown)
            tagRow
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
            HStack(spacing: 0) {
                list(sections)
                    .frame(width: NotesDrawerStyle.listWidth - Theme.Size.hairline)
                Rectangle().fill(Theme.glassStroke).frame(width: Theme.Size.hairline)
                reader
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassShell(radius: NotesDrawerStyle.radius, depth: .base)
        .overlay(alignment: .bottom) { toastLayer }
        .environment(\.openURL, OpenURLAction { url in
            // Only in-app note links open. Note text is untrusted, so any other URL a note
            // manages to present is discarded, never handed to the system (noteInlineMarkdown
            // already renders those as plain text).
            if url.scheme == "notelink", let id = url.host {
                actions.openNoteLink(id)
                return .handled
            }
            return .discarded
        })
    }

    // MARK: Header

    private func header(shown: Int) -> some View {
        HStack(spacing: 8) {
            Text("Notes")
                .font(NotesDrawerStyle.title)
                .foregroundStyle(Theme.fg1)
                .accessibilityAddTraits(.isHeader)
            Text(NotesDrawerFilter.countLabel(shown: shown, total: notes.count))
                .font(NotesDrawerStyle.count)
                .foregroundStyle(Theme.fg2)
                .monospacedDigit()
            Spacer(minLength: 0)
            NotesSearchField(text: $query)
                .frame(width: NotesDrawerStyle.searchWidth)
            if actions.newNote != nil || actions.exportMarkdown != nil || actions.exportPlainText != nil {
                headerMenu
            }
            Button(action: actions.close) {
                Icon(.side, size: 14, weight: .medium)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(NotesHoverButtonStyle())
            .help("Close ⌘⌥N")
            .accessibilityLabel("Close Notes")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: NotesDrawerStyle.headerHeight)
    }

    /// Everything the old panel's header offered that the design has no place for.
    @ViewBuilder
    private var headerMenu: some View {
        if staticRendering {
            headerMenuLabel
        } else {
            headerMenuContent
        }
    }

    private var headerMenuLabel: some View {
        Icon(.more, size: 14, weight: .medium)
            .frame(width: 26, height: 26)
            .foregroundStyle(Theme.fg2)
            .contentShape(Rectangle())
    }

    private var headerMenuContent: some View {
        Menu {
            if let newNote = actions.newNote {
                Button("New Note…", action: newNote)
            }
            if actions.exportMarkdown != nil || actions.exportPlainText != nil {
                Divider()
                if let exportMarkdown = actions.exportMarkdown {
                    Button("Export All as Markdown", action: exportMarkdown)
                        .disabled(notes.isEmpty)
                }
                if let exportPlainText = actions.exportPlainText {
                    Button("Export All as Plain Text", action: exportPlainText)
                        .disabled(notes.isEmpty)
                }
            }
        } label: {
            headerMenuLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    // MARK: Tags

    private var tagRow: some View {
        let tags = NotesDrawerFilter.topTags(notes)
        return NotesFlowLayout(spacing: 5, maxHeight: NotesDrawerStyle.tagRowMaxHeight) {
            tagChip(label: "All", value: nil)
            ForEach(tags, id: \.self) { tagChip(label: $0, value: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func tagChip(label: String, value: String?) -> some View {
        let on = tag == value
        return Button {
            tag = on ? nil : value
        } label: {
            Text(label)
                .font(NotesDrawerStyle.chip)
                .foregroundStyle(on ? Theme.accent.ink : Theme.fg1)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(on ? Theme.accent.tint(13) : Theme.clear))
                .overlay(Capsule().strokeBorder(on ? Theme.accent.tint(40) : Theme.glassStroke,
                                                lineWidth: Theme.Size.hairline))
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(value == nil ? "All notes" : "Tag \(label)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: List

    private func list(_ sections: [NotesDrawerSection]) -> some View {
        ScrollViewReader { proxy in
            NotesScroll {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        NotesSectionHeader(section: section, isFirst: index == 0)
                        ForEach(section.notes) { note in
                            // STUB(T08): drag to reorder or regroup — notes.update takes no tab_order and
                            // there is no notes.reorder or group field yet (BACKEND.md R11).
                            NotesListRow(note: note, isSelected: note.id == selection, now: now) {
                                selection = note.id
                            }
                            .id(note.id)
                        }
                    }
                    if sections.isEmpty && !notes.isEmpty {
                        Text("No notes match. Clear the search or tag.")
                            .font(NotesDrawerStyle.empty)
                            .foregroundStyle(Theme.fg2)
                            .notesLineHeight(1.45, size: 12.5)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 24)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .onChange(of: selection, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    // MARK: Reader

    @ViewBuilder
    private var reader: some View {
        if let note = selectedNote {
            if editingNoteID == note.id {
                editor(note)
            } else {
                NoteReaderView(note: note, now: now, actions: actions, showToast: show(_:))
                    .id(note.id)
            }
        } else if isLoading {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading notes…")
                    .font(NotesDrawerStyle.empty)
                    .foregroundStyle(Theme.fg2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if notes.isEmpty {
            VStack(spacing: 6) {
                Text("No notes yet")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Text("The session pad will appear here and the agent will keep writing into it.")
                    .font(NotesDrawerStyle.empty)
                    .foregroundStyle(Theme.fg2)
                    .notesLineHeight(1.45, size: 12.5)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            Color.clear
        }
    }

    // MARK: Toast

    private func show(_ text: String) {
        withAnimation(Motion.rise) { toast = ToastState(text: text) }
    }

    @ViewBuilder
    private var toastLayer: some View {
        ZStack {
            if let toast {
                NotesToast(text: toast.text)
                    .id(toast.id)
                    .transition(.riseIn())
                    .task(id: toast.id) {
                        try? await Task.sleep(for: NotesDrawerStyle.toastDuration)
                        guard !Task.isCancelled, self.toast?.id == toast.id else { return }
                        withAnimation(Motion.rise) { self.toast = nil }
                    }
            }
        }
        .padding(.bottom, NotesDrawerStyle.toastBottom)
        .allowsHitTesting(false)
    }
}

extension NotesDrawerView where Editor == EmptyView {
    init(notes: [NoteItem], groups: [String] = [], selection: Binding<String?>, isLoading: Bool = false,
         now: Date = Date(), actions: NotesDrawerActions = NotesDrawerActions(),
         initialQuery: String = "", initialTag: String? = nil) {
        self.init(notes: notes, groups: groups, selection: selection, isLoading: isLoading, now: now,
                  actions: actions, initialQuery: initialQuery, initialTag: initialTag,
                  editingNoteID: nil, editor: { _ in EmptyView() })
    }
}

// MARK: - Search field

/// Width 200, height 26, padding 0 8, radius 7, `fg-1` 6%, 0.5 stroke; `400 12.5px`.
struct NotesSearchField: View {
    @Binding var text: String
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 6) {
            Icon(.search, size: 12, weight: .semibold)
                .foregroundStyle(Theme.fg2)
            if staticRendering {
                Text(text.isEmpty ? "Search notes" : text)
                    .foregroundStyle(text.isEmpty ? Theme.fg3 : Theme.fg1)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Search notes", text: $text, prompt: Text("Search notes").foregroundStyle(Theme.fg3))
                    .textFieldStyle(.plain)
                    .foregroundStyle(Theme.fg1)
                    .accessibilityLabel("Search notes")
            }
        }
        .font(NotesDrawerStyle.search)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(shape.fill(Theme.neutralFillSmall))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }
}

// MARK: - Section header

/// `600 10px` caps, tracking .5, `fg-2`; padding 6 6 6 (first) or 14 6 6; count `500 11px`.
struct NotesSectionHeader: View {
    let section: NotesDrawerSection
    let isFirst: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(spacing: 5) {
                Icon(section.icon, size: 10, weight: .semibold)
                Text(section.label.uppercased())
                    .font(NotesDrawerStyle.sectionHead)
                    .tracking(0.5)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text("\(section.notes.count)")
                .font(NotesDrawerStyle.sectionCount)
                .monospacedDigit()
        }
        .foregroundStyle(Theme.fg2)
        .padding(.top, isFirst ? 6 : 14)
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(section.label), \(section.notes.count) notes")
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - List row

/// Padding 7 8, radius 8, gap 9: a 26 pt type tile, the title (`600 12.5px`) with a
/// pin when pinned, and "Type · date" (`400 11px`, `fg-2`). Selected: `primary-blue` 13%.
struct NotesListRow: View {
    let note: NoteItem
    let isSelected: Bool
    var now = Date()
    let select: () -> Void

    @State private var hovering = false

    var body: some View {
        let kind = NoteKind(kind: note.kind)
        let date = NotesDateLabel.short(note.updated, now: now)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: select) {
            HStack(alignment: .top, spacing: 9) {
                Icon(kind.icon, size: 13, weight: .medium)
                    .foregroundStyle(NotesDrawerStyle.tileForeground(kind))
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(NotesDrawerStyle.tileBackground(kind)))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(note.title)
                            .font(NotesDrawerStyle.rowTitle)
                            .foregroundStyle(Theme.fg1)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if note.pinned {
                            Icon(.pin, size: 11, weight: .medium)
                                .foregroundStyle(Theme.fg2)
                        }
                    }
                    Text("\(kind.label) · \(date)")
                        .font(NotesDrawerStyle.rowSub)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(shape.fill(isSelected ? Theme.accent.tint(13) : (hovering ? Theme.hoverBackground : Theme.clear)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(note.title), \(kind.label), \(date)\(note.pinned ? ", pinned" : "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Reader

/// Padding 12 18 20, gap 12: type chip, Pin, Ask (and More), the title
/// (`700 19px`), meta row (group · Updated · tags), the "From:" link, a hairline,
/// then the blocks. Switching notes swaps it instantly and resets its scroll.
struct NoteReaderView: View {
    let note: NoteItem
    var now = Date()
    var actions = NotesDrawerActions()
    var showToast: (String) -> Void = { _ in }
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        NotesScroll {
            VStack(alignment: .leading, spacing: 12) {
                toolbar
                Text(note.title)
                    .font(NotesDrawerStyle.readerTitle)
                    .tracking(-0.3)
                    .foregroundStyle(Theme.fg1)
                    .notesLineHeight(1.25, size: 19)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                meta
                if let source = actions.sourceLabel(note) {
                    sourceLink(source)
                }
                Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)
                let kind = NoteKind(kind: note.kind)
                ForEach(Array(note.blocks.enumerated()), id: \.offset) { _, block in
                    NoteBlockView(block: block, kind: kind, now: now)
                }
            }
            .padding(.top, 12)
            .padding(.horizontal, 18)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var toolbar: some View {
        let kind = NoteKind(kind: note.kind)
        return HStack(spacing: 6) {
            HStack(spacing: 5) {
                Icon(kind.icon, size: 11, weight: .semibold)
                Text(kind.label)
                    .font(NotesDrawerStyle.typeChip)
                    .lineLimit(1)
            }
            .foregroundStyle(NotesDrawerStyle.tileForeground(kind))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(NotesDrawerStyle.tileBackground(kind)))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Type: \(kind.label)")
            Spacer(minLength: 0)
            if let setPinned = actions.setPinned, actions.canPin(note) {
                Button {
                    let pinned = !note.pinned
                    setPinned(note, pinned)
                    showToast(pinned ? "Pinned to the top" : "Unpinned")
                } label: {
                    HStack(spacing: 5) {
                        Icon(.pin, size: 11, weight: .medium)
                        Text(note.pinned ? "Pinned" : "Pin")
                    }
                    .font(NotesDrawerStyle.readerButton)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                }
                .buttonStyle(NotesHoverButtonStyle(fill: note.pinned ? Theme.accent.tint(12) : Theme.neutralFill,
                                                   hoverFill: note.pinned ? Theme.accent.tint(16) : Theme.neutralFillHover,
                                                   foreground: Theme.fg1, stroke: Theme.glassStroke))
                .help(note.pinned ? "Unpin" : "Pin to top")
                .accessibilityLabel(note.pinned ? "Unpin" : "Pin to top")
            }
            if let ask = actions.ask {
                Button { ask(note) } label: {
                    HStack(spacing: 5) {
                        Icon(.brain, size: 12, weight: .medium)
                        Text("Ask")
                    }
                    .font(NotesDrawerStyle.readerButton)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                }
                .buttonStyle(NotesHoverButtonStyle(fill: Theme.neutralFill, hoverFill: Theme.neutralFillHover,
                                                   foreground: Theme.fg1, stroke: Theme.glassStroke))
                .disabled(actions.askUnavailableReason != nil)
                .help(actions.askUnavailableReason ?? "Ask the agent about this note")
                .accessibilityLabel("Ask the agent about this note")
            }
            if actions.edit != nil || actions.showHistory != nil || (actions.delete != nil && actions.canDelete(note)) {
                noteMenu
            }
        }
    }

    /// Edit, Version History and Delete (the old panel's toolbar), kept reachable.
    @ViewBuilder
    private var noteMenu: some View {
        if staticRendering {
            noteMenuLabel
        } else {
            noteMenuContent
        }
    }

    private var noteMenuLabel: some View {
        Icon(.more, size: 13, weight: .medium)
            .foregroundStyle(Theme.fg1)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.neutralFill))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(Rectangle())
    }

    private var noteMenuContent: some View {
        Menu {
            if let edit = actions.edit {
                Button("Edit") { edit(note) }
            }
            if let showHistory = actions.showHistory {
                Button("Version History…") { showHistory(note) }
            }
            if let delete = actions.delete, actions.canDelete(note) {
                Divider()
                Button("Delete Note", role: .destructive) { delete(note) }
            }
        } label: {
            noteMenuLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More actions for this note")
    }

    private var meta: some View {
        NotesFlowLayout(spacing: 6) {
            HStack(spacing: 4) {
                Icon(.folder, size: 11, weight: .medium)
                Text(note.group)
            }
            Text("·")
            Text("Updated \(NotesDateLabel.short(note.updated, now: now))")
            ForEach(note.tags, id: \.self) { tag in
                Text(tag)
                    .foregroundStyle(Theme.fg1)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Capsule().fill(Theme.neutralFillSmall))
            }
        }
        .font(NotesDrawerStyle.meta)
        .foregroundStyle(Theme.fg2)
        .accessibilityElement(children: .combine)
    }

    private func sourceLink(_ source: String) -> some View {
        Button {
            if let text = actions.openSource?(note) { showToast(text) }
        } label: {
            HStack(spacing: 6) {
                Icon(.link, size: 11, weight: .semibold)
                Text("From: \(source)")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(NotesDrawerStyle.fromLink)
            .padding(.horizontal, 8)
            .frame(height: 24)
        }
        .buttonStyle(NotesHoverButtonStyle(hoverFill: Theme.hoverBackground, stroke: Theme.glassStroke))
        .help("Opens the receipt for “\(source)”")
        .accessibilityLabel("From: \(source)")
    }
}
