//
//  NotesPanelView.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Live notes drawer (Redesign T08 · Notes 1b)
//
//  Feeds `NotesDrawerView` with the active session's notes from `AppState`
//  (backend SQLite through `notes.*` IPC) and wires every action to the paths
//  that existed before: `loadNotes`, `createNote`, `updateNote` (content, title,
//  pin), `deleteNote`, `fetchNoteVersions`, the `notes` lifecycle refresh that
//  updates `appState.notes`, and export. Ask fills the main composer and never sends (C29).
//

import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
final class ReceiptNoteSelection: ObservableObject {
    struct Target: Equatable {
        let id: String
        let session: String
    }

    @Published private(set) var target: Target?
    @Published var error: String?

    func clear() {
        target = nil
        error = nil
    }

    func resolve(_ requested: Target, activeSession: () -> String,
                 showChat: (String) async -> Void, contains: (String) -> Bool,
                 refresh: (String) async -> Bool) async {
        guard !Task.isCancelled else { return }
        clear()
        if requested.session != activeSession() { await showChat(requested.session) }
        guard !Task.isCancelled else { return }
        guard requested.session == activeSession() else {
            error = "Its chat is unavailable."
            return
        }
        if !contains(requested.id) {
            let loaded = await refresh(requested.session)
            guard !Task.isCancelled, requested.session == activeSession() else { return }
            guard loaded else {
                error = "Your notes couldn’t be loaded. Try again."
                return
            }
        }
        if contains(requested.id) {
            target = requested
        } else {
            error = "This note is no longer in its chat."
        }
    }
}

struct NotesPanelView: View {
    @ObservedObject var receiptSelection = ReceiptNoteSelection()
    @ObservedObject var appState: AppState
    /// Closes the drawer (the panel controller passes its own hide).
    var onClose: @MainActor () -> Void = { NotesPanelController.shared.hide() }

    @State private var items: [NoteItem] = []
    @State private var selectedNoteId: String?
    @State private var cache = NoteItemCache()
    @State private var receiptRevealGeneration = 0

    @State private var editingNoteId: String?
    @State private var draftTitle = ""
    @State private var draftContent = ""

    @State private var showNewNote = false
    @State private var showHistory = false
    @State private var versions: [IPCNoteVersion] = []
    @State private var isLoadingVersions = false
    @State private var exportShareItem: ExportShareItem?

    private var sessionPad: Note? {
        appState.notes.first(where: \.isSessionPad)
    }

    private func rawNote(_ id: String) -> Note? {
        appState.notes.first { $0.id == id }
    }

    var body: some View {
        ZStack {
            NotesDrawerView(
                notes: items,
                groups: [NoteItemMapper.liveGroup],
                selection: $selectedNoteId,
                isLoading: appState.isNotesLoading,
                actions: actions,
                editingNoteID: editingNoteId
            ) { note in
                NoteEditorView(
                    title: $draftTitle,
                    content: $draftContent,
                    isSessionPad: rawNote(note.id)?.isSessionPad ?? false,
                    onCancel: { editingNoteId = nil },
                    onSave: { saveEdits(noteId: note.id) }
                )
            }
            .id(receiptRevealGeneration)

            if showNewNote {
                NotesOverlay(isPresented: $showNewNote) {
                    NewNoteSheet(
                        onCancel: { showNewNote = false },
                        onCreate: { title, content in
                            appState.createNote(content: content, title: title, workspaceKind: "tab") { note in
                                select(noteId: note.id)
                            }
                            showNewNote = false
                        }
                    )
                }
            }

            if showHistory {
                NotesOverlay(isPresented: $showHistory) {
                    NoteVersionHistoryView(
                        versions: versions,
                        isLoading: isLoadingVersions,
                        onClose: { showHistory = false },
                        onRestore: { restored in
                            guard let id = selectedNoteId else { return }
                            appState.updateNote(noteId: id, content: restored)
                            showHistory = false
                        }
                    )
                }
            }

            #if !os(macOS)
            if let exportShareItem {
                OverlayContainer(
                    isPresented: Binding(
                        get: { self.exportShareItem != nil },
                        set: { if !$0 { self.exportShareItem = nil } }
                    ),
                    tapOutsideToDismiss: false
                ) {
                    ExportShareOverlay(item: exportShareItem, onDismiss: { self.exportShareItem = nil })
                }
            }
            #endif
        }
        .onAppear {
            appState.loadNotes()
            refreshItems()
        }
        .onChange(of: appState.notes) { _, _ in
            refreshItems()
        }
        .onChange(of: appState.activeSessionId) { _, _ in
            editingNoteId = nil
            showHistory = false
            synchronizeSelection(forceSessionPad: true)
        }
        .onChange(of: receiptSelection.target, initial: true) { _, target in
            guard let target, target.session == appState.activeSessionId,
                  rawNote(target.id) != nil else { return }
            showHistory = false
            showNewNote = false
            select(noteId: target.id)
            // An old search or tag in the drawer must not hide the receipt’s selected row.
            receiptRevealGeneration += 1
            receiptSelection.clear()
        }
        .alert("Couldn’t open this note", isPresented: Binding(
            get: { receiptSelection.error != nil },
            set: { if !$0 { receiptSelection.error = nil } }
        )) {
            Button("OK") { receiptSelection.error = nil }
        } message: {
            Text(receiptSelection.error ?? "")
        }
        .onChange(of: selectedNoteId) { _, _ in
            editingNoteId = nil
        }
    }

    // MARK: Actions

    private var actions: NotesDrawerActions {
        var actions = NotesDrawerActions()
        actions.close = onClose
        actions.setPinned = { note, pinned in
            appState.updateNote(noteId: note.id, isPinned: pinned)
        }
        // The session pad stays first; the old panel never offered Pin or Delete for it.
        actions.canPin = { note in rawNote(note.id)?.isSessionPad == false }
        actions.canDelete = { note in rawNote(note.id)?.isSessionPad == false }
        actions.ask = { note in ask(note) }
        actions.askUnavailableReason = askUnavailableReason
        actions.openNoteLink = { prefix in
            guard let match = appState.notes.first(where: { $0.id.hasPrefix(prefix) }) else { return }
            select(noteId: match.id)
        }
        actions.newNote = { showNewNote = true }
        actions.exportMarkdown = { exportNotes(format: .markdown) }
        actions.exportPlainText = { exportNotes(format: .plainText) }
        actions.edit = { note in beginEditing(noteId: note.id) }
        actions.showHistory = { note in loadAndShowHistory(noteId: note.id) }
        actions.delete = { note in appState.deleteNote(noteId: note.id) }
        // "From:" stays hidden: NoteItemMapper never sets fromTaskID (BACKEND.md R11).
        return actions
    }

    private var askUnavailableReason: String? {
        if !appState.isConnected { return "Connect to the agent to ask about this note" }
        if appState.isSendingPrompt || !appState.status.canSubmit {
            return "Wait for the current task to finish"
        }
        return nil
    }

    /// Ask never sends (CONFLICTS C29). It puts an owner-voice question line and the
    /// note, fenced as reference data, into the main composer below any draft, brings
    /// the panel forward and puts the caret after the question. The owner presses Send.
    private func ask(_ note: NoteItem) {
        guard askUnavailableReason == nil, let raw = rawNote(note.id) else { return }
        let draft = NoteAskPrompt.composerDraft(existing: appState.currentInput, title: note.title,
                                                body: raw.displayContent)
        appState.currentInput = draft.text
        #if os(macOS)
        FloatingPanelController.shared.show()
        #endif
        // Focus and caret only (T08 Q5): the composer reads the request; nothing is sent.
        ChatState.shared.requestComposerFocus(caretUTF16Offset: draft.caretUTF16Offset)
    }

    // MARK: Data

    private func refreshItems() {
        items = cache.items(for: appState.notes, now: Date())
        synchronizeSelection()
        if let editingNoteId, rawNote(editingNoteId) == nil {
            self.editingNoteId = nil
        }
    }

    private func synchronizeSelection(forceSessionPad: Bool = false) {
        if forceSessionPad, let sessionPad {
            selectedNoteId = sessionPad.id
            return
        }
        if let selectedNoteId, appState.notes.contains(where: { $0.id == selectedNoteId }) {
            return
        }
        selectedNoteId = sessionPad?.id ?? appState.notes.first?.id
    }

    private func select(noteId: String) {
        selectedNoteId = noteId
        editingNoteId = nil
    }

    // MARK: Edit

    private func beginEditing(noteId: String) {
        guard let note = rawNote(noteId) else { return }
        selectedNoteId = noteId
        draftTitle = note.displayTitle
        draftContent = note.content
        editingNoteId = noteId
    }

    private func saveEdits(noteId: String) {
        guard let note = rawNote(noteId) else { return }
        let trimmedContent = draftContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return }
        let title: String? = note.isSessionPad ? nil : draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.updateNote(noteId: noteId, content: trimmedContent, title: title?.isEmpty == true ? nil : title)
        editingNoteId = nil
    }

    // MARK: History

    private func loadAndShowHistory(noteId: String) {
        selectedNoteId = noteId
        versions = []
        isLoadingVersions = true
        showHistory = true
        Task { @MainActor in
            versions = await appState.fetchNoteVersions(noteId: noteId)
            isLoadingVersions = false
        }
    }

    // MARK: Export

    private enum ExportFormat { case markdown, plainText }

    private func exportNotes(format: ExportFormat) {
        let notes = appState.notes
        guard !notes.isEmpty else { return }

        let ext = format == .markdown ? "md" : "txt"
        let separator = format == .markdown ? "\n\n---\n\n" : "\n\n────────────────────\n\n"
        let document = notes.enumerated().map { index, note in
            let heading = format == .markdown
                ? "## \(note.displayTitle)"
                : "NOTE \(index + 1): \(note.displayTitle)"
            return "\(heading)\n\(note.displayContent)"
        }.joined(separator: separator)

        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "notes-export.\(ext)"
        panel.allowedContentTypes = format == .markdown
            ? [UTType(filenameExtension: "md") ?? .plainText]
            : [.plainText]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try document.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            DebugLogger.log("notes_export_error", fields: ["error": error.localizedDescription])
        }
        #else
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-export-\(UUID().uuidString).\(ext)")
        do {
            try document.write(to: tempURL, atomically: true, encoding: .utf8)
            exportShareItem = ExportShareItem(url: tempURL)
        } catch {
            DebugLogger.log("notes_export_error", fields: ["error": error.localizedDescription])
        }
        #endif
    }
}

// MARK: - Mapping cache

/// Re-parses a note's markdown only when that note changed (the list can hold
/// hundreds of notes and the lifecycle refresh replaces the whole array).
@MainActor
final class NoteItemCache {
    private struct Key: Equatable {
        let content: String
        let title: String
        let isPinned: Bool
        let updatedAt: Date
        let day: Date
    }

    private var entries: [String: (key: Key, item: NoteItem)] = [:]

    func items(for notes: [Note], now: Date, calendar: Calendar = .current) -> [NoteItem] {
        let day = calendar.startOfDay(for: now)
        var next: [String: (key: Key, item: NoteItem)] = [:]
        let result = notes.map { note -> NoteItem in
            let key = Key(content: note.content, title: note.title, isPinned: note.isPinned,
                          updatedAt: note.updatedAt, day: day)
            if let hit = entries[note.id], hit.key == key {
                next[note.id] = hit
                return hit.item
            }
            let item = NoteItemMapper.item(from: note, now: now, calendar: calendar)
            next[note.id] = (key, item)
            return item
        }
        entries = next
        return result
    }
}

// MARK: - Overlay

/// A dimmed layer over the drawer for a sheet; clicking outside closes it.
private struct NotesOverlay<Content: View>: View {
    @Binding var isPresented: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Theme.scrim
                .clipShape(RoundedRectangle(cornerRadius: NotesDrawerStyle.radius, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { isPresented = false }
                .accessibilityHidden(true)
            content()
                .transition(.popIn())
        }
    }
}

private struct ExportShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

#if canImport(UIKit) && !os(macOS)
private struct ExportShareOverlay: View {
    let item: ExportShareItem
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
            Text("Share Notes Export")
                .font(.headline)
                .foregroundColor(.textPrimary)

            Text("The system share sheet is open for the exported notes file.")
                .font(.subheadline)
                .foregroundColor(.textSecondary)

            ExportSharePresenter(item: item, onDismiss: onDismiss)
                .frame(width: 1, height: 1)

            HStack {
                Spacer()
                Button("Close") {
                    onDismiss()
                }
                .buttonStyle(GlassButtonStyle())
            }
        }
        .padding(ThemeConstants.spacingL)
        .frame(width: 360)
    }
}

private struct ExportSharePresenter: UIViewControllerRepresentable {
    let item: ExportShareItem
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> ExportShareHostController {
        let controller = ExportShareHostController()
        controller.item = item
        controller.onDismiss = onDismiss
        return controller
    }

    func updateUIViewController(_ uiViewController: ExportShareHostController, context: Context) {
        uiViewController.item = item
        uiViewController.onDismiss = onDismiss
        uiViewController.presentIfNeeded()
    }
}

private final class ExportShareHostController: UIViewController {
    var item: ExportShareItem?
    var onDismiss: (() -> Void)?
    private var hasPresented = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentIfNeeded()
    }

    func presentIfNeeded() {
        guard !hasPresented, presentedViewController == nil, let item else { return }
        hasPresented = true
        let controller = UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [weak self] _, _, _, _ in
            self?.onDismiss?()
        }
        present(controller, animated: true)
    }
}
#endif
