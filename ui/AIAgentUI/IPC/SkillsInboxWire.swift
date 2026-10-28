//
//  SkillsInboxWire.swift
//  AIAgentUI
//
//  Session 2 · The `skill.*`, `inbox.*` and `run.background` wire (docs/skills-inbox-protocol.md).
//  Plain Codable values; `IPCClient` conforms to `SkillsInboxTransport` in
//  IPCClient+SkillsInbox.swift. Replies carry a JSON string in `result.content`.
//

import Foundation

/// The chat's skill set: the composer's pill (owner decision, default Assistant).
enum SkillMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case code, research, assistant

    var id: String { rawValue }

    var label: String {
        switch self {
        case .code: return "Code"
        case .research: return "Research"
        case .assistant: return "Assistant"
        }
    }
}

struct SkillEntryWire: Codable, Equatable, Sendable, Identifiable {
    var key: String
    var name: String
    var description: String
    var modes: [String]
    var scope: String
    var folder: String
    var rootLabel: String
    var contentHash: String
    var files: [String]
    var hasScripts: Bool
    var source: String?
    var status: String
    var problem: String?
    var enabled: Bool
    var workspaces: [String: Bool]
    var uses: Int
    var lastUsedMs: Int?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, name, description, modes, scope, folder, files, source, status, problem
        case enabled, workspaces, uses
        case rootLabel = "root_label", contentHash = "content_hash", hasScripts = "has_scripts"
        case lastUsedMs = "last_used_ms"
    }
}

struct SkillFileWire: Codable, Equatable, Sendable, Identifiable {
    var path: String
    var text: String?
    var shown: Bool
    var note: String?

    var id: String { path }
}

struct SkillReviewWire: Codable, Equatable, Sendable {
    var key: String
    var name: String
    var contentHash: String
    var skillMD: String
    var files: [SkillFileWire]
    var approvable: Bool
    var problem: String?

    enum CodingKeys: String, CodingKey {
        case key, name, files, approvable, problem
        case contentHash = "content_hash", skillMD = "skill_md"
    }
}

struct SkillImportPreviewWire: Codable, Equatable, Sendable {
    var stagingID: String
    var name: String
    var description: String
    var modes: [String]
    var source: String
    var files: [SkillFileWire]
    var skillMD: String
    var replaces: Bool
    var approvable: Bool
    var problem: String?

    enum CodingKeys: String, CodingKey {
        case name, description, modes, source, files, replaces, approvable, problem
        case stagingID = "staging_id", skillMD = "skill_md"
    }
}

struct InboxQuestionWire: Codable, Equatable, Sendable {
    var questionID: String
    var text: String
    var choices: [String]

    enum CodingKeys: String, CodingKey {
        case text, choices
        case questionID = "question_id"
    }
}

struct InboxApprovalWire: Codable, Equatable, Sendable {
    var approvalID: String
    var tool: String
    var title: String
    var detail: String
    var risk: String
    var requiresOwnerAuth: Bool
    var expiresAtMs: Int?

    enum CodingKeys: String, CodingKey {
        case tool, title, detail, risk
        case approvalID = "approval_id", requiresOwnerAuth = "requires_owner_auth"
        case expiresAtMs = "expires_at_ms"
    }
}

struct InboxResultWire: Codable, Equatable, Sendable {
    var outcome: String?
    var state: String?
    var taskID: String?
    var sentence: String?
    var error: String?
    var retryOf: String?
    var retriedBy: String?
    var costUSD: Double?
    /// "Resumed after the agent restarted." or why it didn't resume on its own (§2.3).
    var note: String?
    /// `inbox.list` only: Resume works (the run is still there, stopped or failed).
    var resumable: Bool?

    enum CodingKeys: String, CodingKey {
        case outcome, state, sentence, error, note, resumable
        case taskID = "task_id", retryOf = "retry_of", retriedBy = "retried_by"
        case costUSD = "cost_usd"
    }
}

struct InboxItemWire: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var kind: String
    var runID: String
    var workspaceID: String
    var title: String
    var createdMs: Int
    var updatedMs: Int
    var background: Bool
    var question: InboxQuestionWire?
    var approval: InboxApprovalWire?
    var result: InboxResultWire?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, background, question, approval, result
        case runID = "run_id", workspaceID = "workspace_id", createdMs = "created_ms"
        case updatedMs = "updated_ms"
    }
}

struct InboxListWire: Codable, Equatable, Sendable {
    var items: [InboxItemWire]
    var openCount: Int
    var runningBackground: Int
    /// The background tasks still going, newest first (§2.2 `RunningTask`).
    var running: [InboxRunningWire] = []

    enum CodingKeys: String, CodingKey {
        case items, running
        case openCount = "open_count", runningBackground = "running_background"
    }
}

extension InboxListWire {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decode([InboxItemWire].self, forKey: .items)
        openCount = try c.decode(Int.self, forKey: .openCount)
        runningBackground = try c.decode(Int.self, forKey: .runningBackground)
        running = try c.decodeIfPresent([InboxRunningWire].self, forKey: .running) ?? []
    }
}

/// A background task still going: its spend so far and its caps (`run.budget` changes them).
struct InboxRunningWire: Codable, Equatable, Identifiable, Sendable {
    var runID: String
    var title: String
    /// `queued`, `working` or `needs_you`.
    var state: String
    var startedMs: Int
    var costUSD: Double
    var budget: RunBudget
    /// "Resumed after the agent restarted." when it went on by itself after a restart.
    var note: String?

    var id: String { runID }

    enum CodingKeys: String, CodingKey {
        case title, state, budget, note
        case runID = "run_id", startedMs = "started_ms", costUSD = "cost_usd"
    }
}

/// What the Skills library and the Inbox need from the backend.
@MainActor
protocol SkillsInboxTransport: AnyObject {
    func listSkills() async throws -> [SkillEntryWire]
    func reviewSkill(key: String) async throws -> SkillReviewWire
    func setSkillEnabled(key: String, enabled: Bool, workspaceID: String?) async throws -> SkillEntryWire
    func decideSkill(key: String, contentHash: String, approve: Bool) async throws -> SkillEntryWire
    func previewSkillImport(githubURL: String) async throws -> SkillImportPreviewWire
    func previewSkillImport(zip: Data) async throws -> SkillImportPreviewWire
    func confirmSkillImport(stagingID: String, replace: Bool) async throws -> SkillEntryWire
    func exportSkill(key: String) async throws -> (filename: String, data: Data)
    func removeSkill(key: String) async throws
    func listInbox() async throws -> InboxListWire
    /// Returns the new run's id for `run_again`.
    func actOnInbox(id: String, action: String, choice: String?) async throws -> String?
    func setRunBackground(id: String, on: Bool) async throws
    /// The Running group's Cap menu: `run.budget` (the whole budget, other caps unchanged).
    func capBackgroundRun(id: String, budget: RunBudget) async throws
    /// The Running group's Stop: `run.stop`.
    func stopBackgroundRun(id: String) async throws
    /// The owner chose Quit with tasks running: `inbox.quit`, answered once the backend saved
    /// that they never resume on their own. Returns how many it marked.
    func quitInbox() async throws -> Int
}

extension SkillsInboxTransport {
    func quitInbox() async throws -> Int { 0 }
}

enum SkillsInboxError: Error, Equatable {
    case malformedReply(method: String)
}

/// An app-side error that already says what happened in the owner's words.
protocol SkillsInboxOwnerMessage: Error {
    var ownerMessage: String { get }
}

extension Error {
    /// The owner-facing text of a backend refusal (its message), else a generic line.
    var skillsInboxMessage: String {
        if let described = self as? SkillsInboxOwnerMessage { return described.ownerMessage }
        if let request = self as? IPCRequestError, case let .refused(_, message, _) = request {
            return message
        }
        if let request = self as? IPCRequestError, case let .backend(message, _) = request {
            return message
        }
        return "The backend didn't answer. Try again."
    }
}
