//
//  MemoryInspector.swift
//  AIAgentUI
//
//  Session 7 (M10, spec §20.2 / §21.1): everything the agent remembers, in one place. Each
//  memory shows its words, what kind it is, who said it (you, or the agent inferring) and which
//  chat it came from, current or replaced. The owner can forget it (with a short undo), correct
//  it, make an inferred note a preference, or state a preference. Backend: `knowledge.*`
//  (docs/memory-architecture/protocol.md §4), UI-only.
//

import Foundation

/// One memory, as `knowledge.*` sends it.
struct KnowledgeRecord: Decodable, Identifiable, Equatable, Sendable {
    /// Whose memory it is: a project's (private to it) or general ("" id, every chat).
    struct ProjectRef: Decodable, Equatable, Hashable, Sendable {
        let id: String
        let name: String
    }

    struct Source: Decodable, Equatable, Sendable {
        let origin: String
        let sessionId: String
        let sessionTitle: String
        let messageId: String

        enum CodingKeys: String, CodingKey {
            case origin
            case sessionId = "session_id"
            case sessionTitle = "session_title"
            case messageId = "message_id"
        }
    }

    let id: String
    let kind: String
    let scope: String
    let trust: String
    let ownerStated: Bool
    let state: String
    let text: String
    let textAvailable: Bool
    let source: Source
    let createdMs: Int64
    let updatedMs: Int64
    let supersededBy: String
    let undoUntilMs: Int64?
    let project: ProjectRef

    enum CodingKeys: String, CodingKey {
        case id, kind, scope, trust, state, text, source, project
        case ownerStated = "owner_stated"
        case textAvailable = "text_available"
        case createdMs = "created_ms"
        case updatedMs = "updated_ms"
        case supersededBy = "superseded_by"
        case undoUntilMs = "undo_until_ms"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        scope = try c.decode(String.self, forKey: .scope)
        trust = try c.decode(String.self, forKey: .trust)
        ownerStated = try c.decode(Bool.self, forKey: .ownerStated)
        state = try c.decode(String.self, forKey: .state)
        text = try c.decode(String.self, forKey: .text)
        textAvailable = try c.decode(Bool.self, forKey: .textAvailable)
        source = try c.decode(Source.self, forKey: .source)
        createdMs = try c.decode(Int64.self, forKey: .createdMs)
        updatedMs = try c.decode(Int64.self, forKey: .updatedMs)
        supersededBy = try c.decode(String.self, forKey: .supersededBy)
        undoUntilMs = try c.decodeIfPresent(Int64.self, forKey: .undoUntilMs)
        // An older backend sends no project: the scope still says whose it is.
        project = try c.decodeIfPresent(ProjectRef.self, forKey: .project)
            ?? ProjectRef(id: scope.hasPrefix("project:") ? String(scope.dropFirst(8)) : "", name: "")
    }

    var isCurrent: Bool { state == "active" }
    var isPreference: Bool { kind == "owner_preference" }
    /// Only an inferred note can become a preference, and only by the owner's say-so.
    var canBecomePreference: Bool { isCurrent && !isPreference && !ownerStated && textAvailable }
}

enum MemoryInspectorCopy {
    static let title = "What It Remembers"
    static let subtitle = "Preferences you stated, notes it kept from your chats, and what you replaced or forgot."
    static let settingsLabel = "Everything it remembers"
    static let settingsSub = "Review, correct or forget what it remembers across chats"
    static let review = "Review…"
    static let forget = "Forget"
    static let undo = "Undo"
    static let correct = "Correct"
    static let save = "Save"
    static let cancel = "Cancel"
    static let done = "Done"
    static let makePreference = "Make a Preference"
    static let addPreference = "Add a Preference"
    static let addPlaceholder = "For example: answer in British English"
    static let searchPlaceholder = "Search"
    static let empty = "Nothing here yet."
    static let emptyHistory = "Nothing has been replaced or forgotten."
    static let unavailable = "Memory can't be reviewed with this backend."
    static let failed = "Couldn't reach what it remembers. Try again."
    static let tooLate = "It's too late to undo: that memory is gone."
    static let forgotten = "Forgotten. It won't be used again."
    static let corrected = "Corrected. The new words replace the old ones."
    static let madePreference = "It's a preference now, used in every chat."
    static let added = "Added. It's used in every chat."
    static let textHidden = "This memory's words aren't available."

    static func kind(_ kind: String) -> String {
        switch kind {
        case "owner_preference": return "Preference"
        case "project_fact": return "Fact"
        case "project_decision": return "Decision"
        case "task_choice": return "This chat only"
        case "source_claim": return "From a file"
        case "inferred_note": return "Note from a chat"
        default: return "Memory"
        }
    }

    static func trust(_ trust: String) -> String {
        switch trust {
        case "owner_stated": return "You said this"
        case "owner_approved": return "You approved this"
        case "source_backed", "tool_observed": return "From your files"
        case "assistant_inferred": return "The agent inferred this"
        case "document_content": return "From a document"
        case "migrated_unverified": return "Saved before review"
        default: return "Unknown source"
        }
    }

    static func state(_ state: String) -> String {
        switch state {
        case "active": return "Current"
        case "superseded": return "Replaced"
        case "forgotten": return "Forgotten"
        case "revoked": return "Access removed"
        default: return state.capitalized
        }
    }

    static let allProjects = "All memories"
    static let general = "General · all chats"

    /// Whose memory it is (memory is private per project).
    static func project(_ project: KnowledgeRecord.ProjectRef) -> String {
        if project.id.isEmpty { return general }
        return project.name.isEmpty ? "A project" : project.name
    }

    static func from(_ source: KnowledgeRecord.Source) -> String {
        if !source.sessionTitle.isEmpty { return "From “\(source.sessionTitle)”" }
        switch source.origin {
        case "owner": return "Added by you"
        case "migration": return "From an earlier chat"
        default: return "From a chat"
        }
    }
}

@MainActor
protocol KnowledgeClient: AnyObject {
    func knowledgeRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String
}

#if os(macOS)
extension IPCClient: KnowledgeClient {
    func knowledgeRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        try await sendRunRPC(method: method, params: params)
    }
}
#endif

@MainActor
@Observable
final class MemoryInspectorModel {
    enum Filter: String, CaseIterable, Sendable {
        case current, preferences, history

        var title: String {
            switch self {
            case .current: return "Current"
            case .preferences: return "Preferences"
            case .history: return "Replaced or Forgotten"
            }
        }
    }

    enum LoadState: Equatable, Sendable { case idle, loading, loaded, unavailable, failed }

    /// The undo window of the latest forget (the backend keeps it for 30 s).
    struct PendingUndo: Equatable, Sendable {
        let id: String
        let scope: String
        let until: Date
    }

    private(set) var records: [KnowledgeRecord] = []
    private(set) var projects: [KnowledgeRecord.ProjectRef] = []
    /// nil: every memory; "": general only; an id: that project's own memories.
    var projectFilter: String?
    private(set) var state: LoadState = .idle
    private(set) var pendingUndo: PendingUndo?
    private(set) var message: String?
    var filter: Filter = .current
    var query = ""
    let scope: String
    private let client: KnowledgeClient?
    private let now: () -> Date

    init(client: KnowledgeClient?, scope: String = "all", now: @escaping () -> Date = Date.init) {
        self.client = client
        self.scope = scope
        self.now = now
    }

    /// What the list shows for the filter and search.
    var visible: [KnowledgeRecord] {
        let filtered: [KnowledgeRecord]
        switch filter {
        case .current: filtered = records.filter(\.isCurrent)
        case .preferences: filtered = records.filter { $0.isCurrent && $0.isPreference }
        case .history: filtered = records.filter { !$0.isCurrent }
        }
        let owned = projectFilter.map { id in filtered.filter { $0.project.id == id } } ?? filtered
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return owned }
        return owned.filter { $0.text.lowercased().contains(needle)
            || $0.source.sessionTitle.lowercased().contains(needle) }
    }

    var canUndo: Bool { pendingUndo.map { $0.until > now() } ?? false }

    func load() async {
        guard let client else {
            state = .unavailable
            return
        }
        state = .loading
        do {
            let content = try await client.knowledgeRPC("knowledge.list", [
                "scope": AnyCodable(scope), "include_inactive": AnyCodable(true)])
            struct Reply: Decodable {
                let records: [KnowledgeRecord]
                let projects: [KnowledgeRecord.ProjectRef]?
            }
            let reply = try JSONDecoder().decode(Reply.self, from: Data(content.utf8))
            records = reply.records
            projects = reply.projects ?? []
            state = .loaded
        } catch {
            state = .failed
        }
    }

    func forget(_ record: KnowledgeRecord) async {
        guard let reply = await change("knowledge.forget", ["id": AnyCodable(record.id)],
                                       scope: record.scope) else { return }
        replace(reply.record)
        let until = reply.undoUntilMs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
            ?? now().addingTimeInterval(30)
        pendingUndo = PendingUndo(id: record.id, scope: record.scope, until: until)
        message = MemoryInspectorCopy.forgotten
    }

    func undoForget() async {
        guard let pending = pendingUndo else { return }
        pendingUndo = nil
        guard pending.until > now() else {
            message = MemoryInspectorCopy.tooLate
            return
        }
        guard let reply = await change("knowledge.undo_forget", ["id": AnyCodable(pending.id)],
                                       scope: pending.scope) else { return }
        replace(reply.record)
        message = nil
    }

    func correct(_ record: KnowledgeRecord, to text: String) async {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words != record.text else { return }
        guard let reply = await change("knowledge.correct", ["id": AnyCodable(record.id),
                                                            "text": AnyCodable(words)],
                                       scope: record.scope) else { return }
        await reloadQuietly(adding: reply.record)
        message = MemoryInspectorCopy.corrected
    }

    func makePreference(_ record: KnowledgeRecord) async {
        guard record.canBecomePreference,
              let reply = await change("knowledge.make_preference", ["id": AnyCodable(record.id)],
                                       scope: record.scope) else { return }
        await reloadQuietly(adding: reply.record)
        message = MemoryInspectorCopy.madePreference
    }

    func addPreference(_ text: String) async -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Into the project being shown (private to it), else general (every chat).
        let target = projectFilter.flatMap { $0.isEmpty ? nil : "project:\($0)" } ?? "general"
        guard !words.isEmpty,
              let reply = await change("knowledge.remember", ["text": AnyCodable(words),
                                                             "kind": AnyCodable("preference")],
                                       scope: target) else { return false }
        records.insert(reply.record, at: 0)
        message = MemoryInspectorCopy.added
        return true
    }

    func dismissMessage() { message = nil }

    // MARK: - Internals

    private struct ChangeReply: Decodable {
        let record: KnowledgeRecord
        let undoUntilMs: Int64?

        enum CodingKeys: String, CodingKey {
            case record
            case undoUntilMs = "undo_until_ms"
        }
    }

    /// Every change names the record's own scope: it touches that project's copy only.
    private func change(_ method: String, _ params: [String: AnyCodable], scope: String) async -> ChangeReply? {
        guard let client else { return nil }
        var params = params
        params["scope"] = AnyCodable(scope)
        do {
            let content = try await client.knowledgeRPC(method, params)
            return try JSONDecoder().decode(ChangeReply.self, from: Data(content.utf8))
        } catch IPCRequestError.refused(let reason, _, _) where reason == "expired" {
            message = MemoryInspectorCopy.tooLate
        } catch {
            message = MemoryInspectorCopy.failed
        }
        return nil
    }

    private func replace(_ record: KnowledgeRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.insert(record, at: 0)
        }
    }

    /// A correction or approval replaced one memory with another: show both as they now are.
    private func reloadQuietly(adding record: KnowledgeRecord) async {
        replace(record)
        let message = self.message
        await load()
        self.message = message
        if state != .loaded { state = .loaded }
    }
}
