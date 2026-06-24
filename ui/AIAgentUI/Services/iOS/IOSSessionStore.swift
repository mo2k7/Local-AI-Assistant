//
//  IOSSessionStore.swift
//  AIAgentUI
//
//  Local session and message persistence for iOS standalone mode.
//  Uses JSON files in the app's Documents directory, replacing the
//  backend's MemoryStore. All file writes use atomic write-to-temp-
//  then-rename for crash safety, and I/O is dispatched to a dedicated
//  serial queue to prevent data races.
//

#if os(iOS)

import Foundation
import os.log

// MARK: - Data Models

struct SessionIndex: Codable {
    var sessions: [SessionEntry]
    var schemaVersion: Int = 1
}

struct SessionEntry: Codable, Identifiable {
    let sessionId: String
    var title: String
    var memoryMode: String   // "on", "off", "ephemeral"
    let createdAt: Double    // Unix timestamp
    var updatedAt: Double
    var status: String       // "active", "archived"
    var messageCount: Int

    var id: String { sessionId }
}

struct StoredMessage: Codable, Identifiable {
    let messageId: String
    let role: String         // "user", "assistant", "system"
    let content: String
    let createdAt: Double
    let turnIndex: Int
    var toolCalls: [StoredToolCall]?

    var id: String { messageId }
}

struct StoredToolCall: Codable {
    let name: String
    let arguments: String    // JSON string
    let result: String?
    let status: String       // "success", "failed"
}

struct MessageStore: Codable {
    var messages: [StoredMessage]
    var schemaVersion: Int = 1
}

// MARK: - IOSSessionStore

/// Local session and message persistence for iOS standalone mode.
///
/// Uses atomic JSON file writes (write-to-temp-then-rename) for crash safety.
/// All I/O runs on a dedicated serial queue to prevent data races.
///
/// Thread safety: All public methods are async and dispatch to the I/O queue.
/// The store is @MainActor for property access but I/O is offloaded.
@MainActor
final class IOSSessionStore {

    static let shared = IOSSessionStore()

    // nonisolated so it can be used from the ioQueue without actor-hop
    private nonisolated static let logger = Logger(subsystem: "com.aiagent", category: "SessionStore")
    private let ioQueue = DispatchQueue(label: "com.aiagent.ios.sessionstore", qos: .userInitiated)

    /// Cached in-memory copy of session index for fast reads.
    private var cachedIndex: SessionIndex?

    private init() {
        ensureDirectoryExists()
    }

    // MARK: - Session CRUD

    /// Create a new session with optional title. Returns the created entry.
    func createSession(title: String?, memoryMode: String) async -> SessionEntry {
        let now = Date().timeIntervalSince1970
        let entry = SessionEntry(
            sessionId: UUID().uuidString,
            title: title ?? "New Session",
            memoryMode: memoryMode,
            createdAt: now,
            updatedAt: now,
            status: "active",
            messageCount: 0
        )

        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadIndex()
                index.sessions.append(entry)
                let targetIndexURL = self.indexURLOnDisk
                do {
                    try self.atomicWrite(index, to: targetIndexURL)

                    // Create session subdirectory and empty message store
                    let sessionDir = self.sessionDirectory(entry.sessionId)
                    try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
                    let emptyStore = MessageStore(messages: [])
                    try self.atomicWrite(emptyStore, to: self.messagesURL(entry.sessionId))
                    try self.atomicWrite(entry, to: self.metaURL(entry.sessionId))

                    DispatchQueue.main.async {
                        self.cachedIndex = index
                        continuation.resume(returning: entry)
                    }
                } catch {
                    Self.logger.error("Failed to create session: \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        // Return the entry anyway; next read will reconcile
                        continuation.resume(returning: entry)
                    }
                }
            }
        }
    }

    /// List all sessions, sorted by updatedAt descending. Optional limit.
    func listSessions(limit: Int? = nil) async -> [SessionEntry] {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let index = self.loadIndex()
                var sessions = index.sessions.sorted { $0.updatedAt > $1.updatedAt }
                if let limit = limit, limit > 0 {
                    sessions = Array(sessions.prefix(limit))
                }
                DispatchQueue.main.async {
                    self.cachedIndex = index
                    continuation.resume(returning: sessions)
                }
            }
        }
    }

    /// Get a specific session by ID.
    func getSession(_ sessionId: String) async -> SessionEntry? {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let index = self.loadIndex()
                let entry = index.sessions.first { $0.sessionId == sessionId }
                DispatchQueue.main.async {
                    self.cachedIndex = index
                    continuation.resume(returning: entry)
                }
            }
        }
    }

    /// Delete a session and all its messages.
    func deleteSession(_ sessionId: String) async -> Bool {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadIndex()
                guard index.sessions.contains(where: { $0.sessionId == sessionId }) else {
                    continuation.resume(returning: false)
                    return
                }
                index.sessions.removeAll { $0.sessionId == sessionId }

                do {
                    try self.atomicWrite(index, to: self.indexURLOnDisk)

                    // Remove session directory
                    let sessionDir = self.sessionDirectory(sessionId)
                    if FileManager.default.fileExists(atPath: sessionDir.path) {
                        try FileManager.default.removeItem(at: sessionDir)
                    }

                    DispatchQueue.main.async {
                        self.cachedIndex = index
                        continuation.resume(returning: true)
                    }
                } catch {
                    Self.logger.error("Failed to delete session \(sessionId): \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        continuation.resume(returning: false)
                    }
                }
            }
        }
    }

    /// Delete multiple sessions.
    func deleteSessions(_ sessionIds: [String]) async -> (deleted: [String], failed: [String: String]) {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadIndex()
                var deleted: [String] = []
                var failed: [String: String] = [:]

                for sessionId in sessionIds {
                    guard index.sessions.contains(where: { $0.sessionId == sessionId }) else {
                        failed[sessionId] = "Session not found"
                        continue
                    }

                    index.sessions.removeAll { $0.sessionId == sessionId }

                    let sessionDir = self.sessionDirectory(sessionId)
                    do {
                        if FileManager.default.fileExists(atPath: sessionDir.path) {
                            try FileManager.default.removeItem(at: sessionDir)
                        }
                        deleted.append(sessionId)
                    } catch {
                        failed[sessionId] = error.localizedDescription
                        // Re-add a placeholder so the index stays consistent?
                        // No — the entry is already removed from the in-memory
                        // index. The directory removal failed but the session
                        // metadata is gone, which is the safer side to err on.
                        Self.logger.warning("Failed to remove directory for session \(sessionId): \(error.localizedDescription)")
                        deleted.append(sessionId) // Index entry is removed regardless
                    }
                }

                do {
                    try self.atomicWrite(index, to: self.indexURLOnDisk)
                } catch {
                    Self.logger.error("Failed to write index after bulk delete: \(error.localizedDescription)")
                }

                DispatchQueue.main.async {
                    self.cachedIndex = index
                    continuation.resume(returning: (deleted: deleted, failed: failed))
                }
            }
        }
    }

    /// Rename a session.
    func renameSession(_ sessionId: String, title: String) async -> SessionEntry? {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var index = self.loadIndex()
                guard let idx = index.sessions.firstIndex(where: { $0.sessionId == sessionId }) else {
                    continuation.resume(returning: nil)
                    return
                }

                index.sessions[idx].title = title
                index.sessions[idx].updatedAt = Date().timeIntervalSince1970
                let updated = index.sessions[idx]

                do {
                    try self.atomicWrite(index, to: self.indexURLOnDisk)
                    try self.atomicWrite(updated, to: self.metaURL(sessionId))
                    DispatchQueue.main.async {
                        self.cachedIndex = index
                        continuation.resume(returning: updated)
                    }
                } catch {
                    Self.logger.error("Failed to rename session \(sessionId): \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    /// Update session's updatedAt timestamp and message count.
    func touchSession(_ sessionId: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ioQueue.async { [self] in
                var index = self.loadIndex()
                guard let idx = index.sessions.firstIndex(where: { $0.sessionId == sessionId }) else {
                    continuation.resume()
                    return
                }

                // Recount messages from disk
                let store = self.safeRead(MessageStore.self, from: self.messagesURL(sessionId))
                index.sessions[idx].updatedAt = Date().timeIntervalSince1970
                index.sessions[idx].messageCount = store?.messages.count ?? index.sessions[idx].messageCount

                do {
                    try self.atomicWrite(index, to: self.indexURLOnDisk)
                    DispatchQueue.main.async {
                        self.cachedIndex = index
                        continuation.resume()
                    }
                } catch {
                    Self.logger.error("Failed to touch session \(sessionId): \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        continuation.resume()
                    }
                }
            }
        }
    }

    // MARK: - Message CRUD

    /// Append a message to a session. Updates session metadata.
    func appendMessage(
        sessionId: String,
        role: String,
        content: String,
        toolCalls: [StoredToolCall]? = nil
    ) async -> StoredMessage {
        let messageId = UUID().uuidString
        let now = Date().timeIntervalSince1970

        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                var store = self.safeRead(MessageStore.self, from: self.messagesURL(sessionId))
                    ?? MessageStore(messages: [])

                let nextTurnIndex = (store.messages.last?.turnIndex ?? -1) + 1

                let message = StoredMessage(
                    messageId: messageId,
                    role: role,
                    content: content,
                    createdAt: now,
                    turnIndex: nextTurnIndex,
                    toolCalls: toolCalls
                )

                store.messages.append(message)

                do {
                    try self.atomicWrite(store, to: self.messagesURL(sessionId))

                    // Update session index
                    var index = self.loadIndex()
                    if let idx = index.sessions.firstIndex(where: { $0.sessionId == sessionId }) {
                        index.sessions[idx].updatedAt = now
                        index.sessions[idx].messageCount = store.messages.count
                        try self.atomicWrite(index, to: self.indexURLOnDisk)
                        DispatchQueue.main.async {
                            self.cachedIndex = index
                            continuation.resume(returning: message)
                        }
                    } else {
                        DispatchQueue.main.async {
                            continuation.resume(returning: message)
                        }
                    }
                } catch {
                    Self.logger.error("Failed to append message to session \(sessionId): \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        continuation.resume(returning: message)
                    }
                }
            }
        }
    }

    /// Load messages for a session. Supports pagination.
    /// direction: "older" loads messages before anchorTurnIndex, "newer" loads after.
    func loadMessages(
        sessionId: String,
        limit: Int = 50,
        direction: String? = nil,
        anchorTurnIndex: Int? = nil
    ) async -> (messages: [StoredMessage], hasMore: Bool) {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                guard let store = self.safeRead(MessageStore.self, from: self.messagesURL(sessionId)) else {
                    continuation.resume(returning: (messages: [], hasMore: false))
                    return
                }

                var filtered = store.messages

                if let anchor = anchorTurnIndex, let dir = direction {
                    switch dir {
                    case "older":
                        filtered = filtered.filter { $0.turnIndex < anchor }
                    case "newer":
                        filtered = filtered.filter { $0.turnIndex > anchor }
                    default:
                        break
                    }
                }

                // Sort by turnIndex ascending
                filtered.sort { $0.turnIndex < $1.turnIndex }

                let hasMore: Bool
                if direction == "older" {
                    // For "older", take the last `limit` items (most recent before anchor)
                    if filtered.count > limit {
                        hasMore = true
                        filtered = Array(filtered.suffix(limit))
                    } else {
                        hasMore = false
                    }
                } else if direction == "newer" {
                    // For "newer", take the first `limit` items after the anchor.
                    if filtered.count > limit {
                        hasMore = true
                        filtered = Array(filtered.prefix(limit))
                    } else {
                        hasMore = false
                    }
                } else {
                    // Default loads should show the latest window, not the oldest.
                    if filtered.count > limit {
                        hasMore = true
                        filtered = Array(filtered.suffix(limit))
                    } else {
                        hasMore = false
                    }
                }

                continuation.resume(returning: (messages: filtered, hasMore: hasMore))
            }
        }
    }

    /// Load ALL messages for a session (for Gemini context building).
    func loadAllMessages(sessionId: String) async -> [StoredMessage] {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let store = self.safeRead(MessageStore.self, from: self.messagesURL(sessionId))
                let messages = (store?.messages ?? []).sorted { $0.turnIndex < $1.turnIndex }
                continuation.resume(returning: messages)
            }
        }
    }

    /// Get the most recent N messages (for conversation history in prompts).
    func recentMessages(sessionId: String, limit: Int) async -> [StoredMessage] {
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let store = self.safeRead(MessageStore.self, from: self.messagesURL(sessionId))
                let sorted = (store?.messages ?? []).sorted { $0.turnIndex < $1.turnIndex }
                let recent = Array(sorted.suffix(limit))
                continuation.resume(returning: recent)
            }
        }
    }

    // MARK: - Private I/O

    /// Atomic write: encode to JSON, write to temp file, rename to target.
    private nonisolated func atomicWrite<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)

        let directory = url.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp")

        try data.write(to: tempURL, options: [.atomic])

        // Rename temp file to target (atomic on same filesystem)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: url)
        }
    }

    /// Safe read: decode JSON from file, return nil on failure.
    private nonisolated func safeRead<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(type, from: data)
        } catch {
            Self.logger.warning("Failed to read \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Load the session index, preferring the cached version on the main actor
    /// or reading from disk.
    private nonisolated func loadIndex() -> SessionIndex {
        // When called from ioQueue we always read from disk for consistency.
        return safeRead(SessionIndex.self, from: indexURLOnDisk)
            ?? SessionIndex(sessions: [])
    }

    /// Computed base directory accessible from any isolation context.
    private nonisolated var baseDirectoryOnDisk: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("ios_sessions", isDirectory: true)
    }

    private nonisolated var indexURLOnDisk: URL {
        baseDirectoryOnDisk.appendingPathComponent("index.json")
    }

    /// Ensure the base directory exists.
    private nonisolated func ensureDirectoryExists() {
        let dir = baseDirectoryOnDisk
        if !FileManager.default.fileExists(atPath: dir.path) {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                Self.logger.error("Failed to create base directory: \(error.localizedDescription)")
            }
        }
    }

    /// URL for a session's subdirectory.
    private nonisolated func sessionDirectory(_ sessionId: String) -> URL {
        baseDirectoryOnDisk.appendingPathComponent(sessionId, isDirectory: true)
    }

    /// URL for a session's messages file.
    private nonisolated func messagesURL(_ sessionId: String) -> URL {
        sessionDirectory(sessionId).appendingPathComponent("messages.json")
    }

    /// URL for a session's metadata file.
    private nonisolated func metaURL(_ sessionId: String) -> URL {
        sessionDirectory(sessionId).appendingPathComponent("meta.json")
    }
}

#endif
