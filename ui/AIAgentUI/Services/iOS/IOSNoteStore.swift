//
//  IOSNoteStore.swift
//  AIAgentUI
//
//  Local notes persistence for iOS standalone mode.
//  Notes are stored per-session as JSON files inside the session directory
//  (alongside messages.json). All file writes use atomic write-to-temp-
//  then-rename for crash safety, and I/O is dispatched to a dedicated
//  serial queue to prevent data races.
//

#if os(iOS)

import Foundation
import os.log

// MARK: - Data Models

struct NoteEntry: Codable, Identifiable {
    let noteId: String
    var title: String
    var content: String
    var workspaceKind: String    // "tab", "session_pad"
    var isDefaultTab: Bool
    var tabOrder: Int
    var isPinned: Bool
    var source: String           // "user", "agent"
    let createdAt: Double
    var updatedAt: Double
    var isDeleted: Bool

    var id: String { noteId }
}

struct NoteIndex: Codable {
    var notes: [NoteEntry]
    var schemaVersion: Int = 1
}

// MARK: - IOSNoteStore

/// Local notes persistence for iOS standalone mode.
///
/// Notes are stored per-session in JSON files under the session directory.
/// Also provides a migration path from the existing UserDefaults-based
/// storage used by IOSToolExecutor.
///
/// Thread safety: All public methods are async and dispatch to the I/O queue.
/// The store is @MainActor for property access but I/O is offloaded.
@MainActor
final class IOSNoteStore {

    static let shared = IOSNoteStore()

    private let logger = Logger(subsystem: "com.aiagent", category: "NoteStore")
    /// Shares the single serial I/O queue owned by `IOSSessionStore` so note
    /// writes are serialized against session-directory mutations (create/
    /// delete). Separate queues previously raced: a note write could re-create
    /// a session directory after a concurrent delete removed it. (H-10)
    private nonisolated var ioQueue: DispatchQueue { IOSSessionStore.sharedSessionIOQueue }

    /// UserDefaults key used by the old IOSToolExecutor note storage.
    private let legacyNotesKey = "ios_agent_notes"

    /// Tracks which sessions have already been migrated, to avoid redundant work.
    private var migratedSessions: Set<String> = []

    private init() {}

    // MARK: - CRUD

    /// Create a new note in the given session. Returns the created entry.
    func createNote(
        sessionId: String,
        content: String,
        source: String,
        title: String? = nil,
        workspaceKind: String? = nil
    ) async -> NoteEntry {
        let now = Date().timeIntervalSince1970
        let entry = NoteEntry(
            noteId: UUID().uuidString,
            title: title ?? "Untitled Note",
            content: content,
            workspaceKind: workspaceKind ?? "tab",
            isDefaultTab: false,
            tabOrder: 0,
            isPinned: false,
            source: source,
            createdAt: now,
            updatedAt: now,
            isDeleted: false
        )

        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadNoteIndex(sessionId: sessionId)

                // Assign tabOrder as next available
                let maxOrder = index.notes.map(\.tabOrder).max() ?? -1
                var newEntry = entry
                newEntry.tabOrder = maxOrder + 1

                index.notes.append(newEntry)

                do {
                    try self.saveNoteIndex(index, sessionId: sessionId)
                    self.logger.info("Created note \(newEntry.noteId) in session \(sessionId)")
                } catch {
                    self.logger.error("Failed to create note in session \(sessionId): \(error.localizedDescription)")
                }

                continuation.resume(returning: newEntry)
            }
        }
    }

    /// List all non-deleted notes for a session, sorted by tabOrder ascending.
    func listNotes(sessionId: String, limit: Int? = nil) async -> [NoteEntry] {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let index = self.loadNoteIndex(sessionId: sessionId)
                var notes = index.notes
                    .filter { !$0.isDeleted }
                    .sorted { $0.tabOrder < $1.tabOrder }

                if let limit = limit, limit > 0 {
                    notes = Array(notes.prefix(limit))
                }

                continuation.resume(returning: notes)
            }
        }
    }

    /// Get a specific non-deleted note by ID.
    func getNote(sessionId: String, noteId: String) async -> NoteEntry? {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let index = self.loadNoteIndex(sessionId: sessionId)
                let note = index.notes.first { $0.noteId == noteId && !$0.isDeleted }
                continuation.resume(returning: note)
            }
        }
    }

    /// Update an existing note. Only non-nil parameters are applied.
    /// Returns the updated entry, or nil if the note was not found.
    func updateNote(
        sessionId: String,
        noteId: String,
        content: String? = nil,
        title: String? = nil,
        isPinned: Bool? = nil
    ) async -> NoteEntry? {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadNoteIndex(sessionId: sessionId)
                guard let idx = index.notes.firstIndex(where: { $0.noteId == noteId && !$0.isDeleted }) else {
                    continuation.resume(returning: nil)
                    return
                }

                if let content = content { index.notes[idx].content = content }
                if let title = title { index.notes[idx].title = title }
                if let isPinned = isPinned { index.notes[idx].isPinned = isPinned }
                index.notes[idx].updatedAt = Date().timeIntervalSince1970

                let updated = index.notes[idx]

                do {
                    try self.saveNoteIndex(index, sessionId: sessionId)
                    self.logger.info("Updated note \(noteId) in session \(sessionId)")
                } catch {
                    self.logger.error("Failed to update note \(noteId): \(error.localizedDescription)")
                }

                continuation.resume(returning: updated)
            }
        }
    }

    /// Soft-delete a note. Returns true if the note was found and marked deleted.
    func deleteNote(sessionId: String, noteId: String) async -> Bool {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadNoteIndex(sessionId: sessionId)
                guard let idx = index.notes.firstIndex(where: { $0.noteId == noteId && !$0.isDeleted }) else {
                    continuation.resume(returning: false)
                    return
                }

                index.notes[idx].isDeleted = true
                index.notes[idx].updatedAt = Date().timeIntervalSince1970

                do {
                    try self.saveNoteIndex(index, sessionId: sessionId)
                    self.logger.info("Soft-deleted note \(noteId) in session \(sessionId)")
                    continuation.resume(returning: true)
                } catch {
                    self.logger.error("Failed to delete note \(noteId): \(error.localizedDescription)")
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// Get or create the default session pad note for the given session.
    func getOrCreateSessionPad(sessionId: String) async -> NoteEntry {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadNoteIndex(sessionId: sessionId)

                // Look for an existing session pad
                if let existing = index.notes.first(where: {
                    $0.workspaceKind == "session_pad" && !$0.isDeleted
                }) {
                    continuation.resume(returning: existing)
                    return
                }

                // Create a new session pad
                let now = Date().timeIntervalSince1970
                let pad = NoteEntry(
                    noteId: UUID().uuidString,
                    title: "Session Notes",
                    content: "",
                    workspaceKind: "session_pad",
                    isDefaultTab: true,
                    tabOrder: 0,
                    isPinned: false,
                    source: "user",
                    createdAt: now,
                    updatedAt: now,
                    isDeleted: false
                )

                index.notes.insert(pad, at: 0)

                do {
                    try self.saveNoteIndex(index, sessionId: sessionId)
                    self.logger.info("Created session pad for session \(sessionId)")
                } catch {
                    self.logger.error("Failed to create session pad for \(sessionId): \(error.localizedDescription)")
                }

                continuation.resume(returning: pad)
            }
        }
    }

    // MARK: - Migration

    /// Migrate notes from UserDefaults (old IOSToolExecutor storage) to the file store.
    ///
    /// The legacy format is a `[String: [String: Any]]` dictionary keyed by note_id,
    /// stored as JSON data under the `"ios_agent_notes"` UserDefaults key.
    /// After successful migration the UserDefaults key is removed.
    func migrateFromUserDefaultsIfNeeded(sessionId: String) async {
        // Skip if already migrated this session during this app run.
        // Insert the guard token SYNCHRONOUSLY on the main actor BEFORE
        // dispatching async I/O — otherwise two concurrent callers could both
        // pass the `contains` check and migrate twice (double insert). (M-13)
        if migratedSessions.contains(sessionId) { return }
        migratedSessions.insert(sessionId)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ioQueue.async { [self] in
                defer { continuation.resume() }

                // Check if legacy data exists
                guard let data = UserDefaults.standard.data(forKey: self.legacyNotesKey),
                      let legacyNotes = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
                      !legacyNotes.isEmpty else {
                    return
                }

                // Only migrate if the file store for this session is empty
                let existingIndex = self.loadNoteIndex(sessionId: sessionId)
                guard existingIndex.notes.isEmpty else {
                    // File store already has notes; skip migration, clear legacy
                    UserDefaults.standard.removeObject(forKey: self.legacyNotesKey)
                    return
                }

                let now = Date().timeIntervalSince1970
                var migrated: [NoteEntry] = []

                for (noteId, noteDict) in legacyNotes {
                    let title = noteDict["title"] as? String ?? "Untitled Note"
                    let content = noteDict["content"] as? String ?? ""

                    // Parse legacy created_at (ISO8601 string) or fall back to now
                    var createdTimestamp = now
                    if let createdStr = noteDict["created_at"] as? String {
                        let formatter = ISO8601DateFormatter()
                        if let date = formatter.date(from: createdStr) {
                            createdTimestamp = date.timeIntervalSince1970
                        }
                    }

                    var updatedTimestamp = createdTimestamp
                    if let updatedStr = noteDict["updated_at"] as? String {
                        let formatter = ISO8601DateFormatter()
                        if let date = formatter.date(from: updatedStr) {
                            updatedTimestamp = date.timeIntervalSince1970
                        }
                    }

                    let entry = NoteEntry(
                        noteId: noteId,
                        title: title,
                        content: content,
                        workspaceKind: "tab",
                        isDefaultTab: false,
                        tabOrder: migrated.count,
                        isPinned: false,
                        source: "user",
                        createdAt: createdTimestamp,
                        updatedAt: updatedTimestamp,
                        isDeleted: false
                    )
                    migrated.append(entry)
                }

                // Sort migrated notes by creation time
                migrated.sort { $0.createdAt < $1.createdAt }
                for i in migrated.indices {
                    migrated[i].tabOrder = i
                }

                let newIndex = NoteIndex(notes: migrated)
                do {
                    try self.saveNoteIndex(newIndex, sessionId: sessionId)
                    // Clear legacy storage after successful write
                    UserDefaults.standard.removeObject(forKey: self.legacyNotesKey)
                    self.logger.info("Migrated \(migrated.count) notes from UserDefaults to file store for session \(sessionId)")
                } catch {
                    self.logger.error("Failed to migrate notes from UserDefaults: \(error.localizedDescription)")
                }
                // Guard token already inserted synchronously before dispatch (M-13).
            }
        }
    }

    // MARK: - Private I/O

    /// URL for a session's notes file, stored alongside messages in the session directory.
    private nonisolated func notesURL(sessionId: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let sessionDir = docs
            .appendingPathComponent("ios_sessions", isDirectory: true)
            .appendingPathComponent(sessionId, isDirectory: true)
        return sessionDir.appendingPathComponent("notes.json")
    }

    /// Load the note index from disk. Returns an empty index if the file does not exist.
    private nonisolated func loadNoteIndex(sessionId: String) -> NoteIndex {
        let url = notesURL(sessionId: sessionId)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return NoteIndex(notes: [])
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(NoteIndex.self, from: data)
        } catch {
            Logger(subsystem: "com.aiagent", category: "NoteStore")
                .warning("Failed to read notes for session \(sessionId): \(error.localizedDescription)")
            return NoteIndex(notes: [])
        }
    }

    /// Atomic write: encode to JSON, write to temp file, rename to target.
    private nonisolated func saveNoteIndex(_ index: NoteIndex, sessionId: String) throws {
        let url = notesURL(sessionId: sessionId)
        let directory = url.deletingLastPathComponent()

        // Ensure the session directory exists
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(index)

        let tempURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: [.atomic])

        // Rename temp file to target (atomic on same filesystem)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: url)
        }
    }
}

#endif
