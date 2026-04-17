//
//  SiriSession.swift
//  AIAgentCore — Progress module (Wave 1 Agent A)
//
//  Per-session state record held by ``ProgressStore``.  Serialised to
//  App Group UserDefaults via ``AppGroupBridge`` on every flush.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §3.2 (`SiriSession` shape) and §3.3 (session status transitions).
//

import Foundation

// MARK: - Supporting stubs for cross-agent types

/// Minimal in-flight tool description shown in the snippet header.
///
/// Security module (Agent B) may widen this; the Progress module only
/// needs name + human status.
///
// NOTE: The spec refers to `ToolProgress` as a Security/Execution-side
// value type.  We declare it here so Progress can compile standalone;
// the real one must remain `Codable`+`Sendable`+`Equatable` with the
// same surface.
public struct ToolProgress: Codable, Sendable, Equatable {
    /// Tool identifier (e.g. `"search_files"`).
    public var name: String
    /// Short human-readable description (e.g. `"Finding your resume…"`).
    public var humanStatus: String
    /// Optional last progress detail string, if the tool emits them.
    public var lastDetail: String?

    public init(name: String, humanStatus: String, lastDetail: String? = nil) {
        self.name = name
        self.humanStatus = humanStatus
        self.lastDetail = lastDetail
    }
}

/// Record of a completed tool invocation, retained for session history.
///
// NOTE: Mirrors the Security module's expected shape.  When that
// module lands we can migrate the type alias to the real one.
public struct ToolCallRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var tool: String
    public var summary: String
    public var startedAt: Date
    public var endedAt: Date

    public init(id: UUID = UUID(), tool: String, summary: String, startedAt: Date, endedAt: Date) {
        self.id = id
        self.tool = tool
        self.summary = summary
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

/// Minimal chat message kept in session history.  The main-app chat
/// stack has a richer message type; this is the subset the Siri tier
/// needs to replay a session.
public struct ChatMessage: Codable, Sendable, Equatable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, assistant, system
    }

    public let id: UUID
    public var role: Role
    public var text: String
    public var timestamp: Date

    public init(id: UUID = UUID(), role: Role, text: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }
}

// MARK: - Session lifecycle enums

/// Reason a session is currently suspended.  See §3.2.
public enum SuspendReason: String, Codable, Sendable, CaseIterable, Equatable {
    case timeout
    case handoffFailed
    case networkUnreachable
    case userCancelled
    case backgroundBudgetExhausted
}

/// Reason a session has been archived.  Archived sessions are retained
/// for history display only and cannot resume execution.
public enum ArchiveReason: String, Codable, Sendable, CaseIterable, Equatable {
    case completed
    case cancelled
    case llmRefused
    case needsUserConfiguration
    case maxAgeReached
}

/// Lifecycle status of a ``SiriSession``.
///
/// - Important: `.awaitingPermission` carries the resource as a plain
///   `String` rather than `ResourceIdentifier` so Progress stays
///   decoupled from the Security module's value type.  Serialised
///   sessions survive module boundary changes.
public enum SessionStatus: Codable, Sendable, Equatable {
    case idle
    case executing
    case awaitingPermission(tool: String, resource: String)
    case resuming
    case suspended(reason: SuspendReason, at: Date)
    case complete
    case aborted
    case archived(reason: ArchiveReason)

    // MARK: Codable

    private enum Kind: String, Codable {
        case idle, executing, awaitingPermission, resuming
        case suspended, complete, aborted, archived
    }

    private enum CodingKeys: String, CodingKey {
        case kind, tool, resource, reason, at
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .idle:
            try c.encode(Kind.idle, forKey: .kind)
        case .executing:
            try c.encode(Kind.executing, forKey: .kind)
        case .awaitingPermission(let tool, let resource):
            try c.encode(Kind.awaitingPermission, forKey: .kind)
            try c.encode(tool, forKey: .tool)
            try c.encode(resource, forKey: .resource)
        case .resuming:
            try c.encode(Kind.resuming, forKey: .kind)
        case .suspended(let reason, let at):
            try c.encode(Kind.suspended, forKey: .kind)
            try c.encode(reason, forKey: .reason)
            try c.encode(at, forKey: .at)
        case .complete:
            try c.encode(Kind.complete, forKey: .kind)
        case .aborted:
            try c.encode(Kind.aborted, forKey: .kind)
        case .archived(let reason):
            try c.encode(Kind.archived, forKey: .kind)
            try c.encode(reason, forKey: .reason)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .idle:
            self = .idle
        case .executing:
            self = .executing
        case .awaitingPermission:
            let tool = try c.decode(String.self, forKey: .tool)
            let resource = try c.decode(String.self, forKey: .resource)
            self = .awaitingPermission(tool: tool, resource: resource)
        case .resuming:
            self = .resuming
        case .suspended:
            let reason = try c.decode(SuspendReason.self, forKey: .reason)
            let at = try c.decode(Date.self, forKey: .at)
            self = .suspended(reason: reason, at: at)
        case .complete:
            self = .complete
        case .aborted:
            self = .aborted
        case .archived:
            let reason = try c.decode(ArchiveReason.self, forKey: .reason)
            self = .archived(reason: reason)
        }
    }

    /// `true` while work is still running or can resume.
    public var isTerminal: Bool {
        switch self {
        case .complete, .aborted, .archived:
            return true
        case .idle, .executing, .awaitingPermission, .resuming, .suspended:
            return false
        }
    }
}

// MARK: - SiriSession

/// Per-session state record persisted via ``AppGroupBridge``.
///
/// Mutations flow through ``ProgressStore/apply(_:sessionID:)`` only.
public struct SiriSession: Codable, Identifiable, Sendable, Equatable {

    // MARK: Identity / lifecycle

    public let id: UUID
    public var status: SessionStatus

    // MARK: User-facing stream

    /// Short "what is the agent doing right now" status line.
    public var currentAction: String
    /// Accumulated assistant response text (text deltas concatenated).
    public var responseText: String

    // MARK: Active state

    /// Description of the tool currently executing, if any.
    public var activeTool: ToolProgress?
    /// Active permission prompt awaiting user action.
    ///
    /// Stored as ``PermissionReasonBridge`` so the session record
    /// stays Codable + Equatable across producers that may use the
    /// concrete ``PermissionReason`` value type or a test double.
    public var permissionPrompt: PermissionReasonBridge?

    // MARK: History

    public var history: [ChatMessage]
    public var toolResults: [ToolCallRecord]
    /// IDs of grant records acquired during this session.
    public var grantedPermissions: [UUID]

    // MARK: Timing

    public var startedAt: Date
    public var lastUpdated: Date

    // MARK: Origin

    /// The original query text that started the session — used for
    /// resume / Live Activity display.
    public var originalQuery: String

    // MARK: Init

    public init(
        id: UUID = UUID(),
        status: SessionStatus = .idle,
        currentAction: String = "",
        responseText: String = "",
        activeTool: ToolProgress? = nil,
        permissionPrompt: PermissionReasonBridge? = nil,
        history: [ChatMessage] = [],
        toolResults: [ToolCallRecord] = [],
        grantedPermissions: [UUID] = [],
        startedAt: Date = Date(),
        lastUpdated: Date = Date(),
        originalQuery: String = ""
    ) {
        self.id = id
        self.status = status
        self.currentAction = currentAction
        self.responseText = responseText
        self.activeTool = activeTool
        self.permissionPrompt = permissionPrompt
        self.history = history
        self.toolResults = toolResults
        self.grantedPermissions = grantedPermissions
        self.startedAt = startedAt
        self.lastUpdated = lastUpdated
        self.originalQuery = originalQuery
    }
}

// MARK: - SessionSnapshot

/// Read-only, Equatable projection of a ``SiriSession`` consumed by
/// snippet views.  See §3.6.
///
/// We keep this separate from ``SiriSession`` because `Equatable`
/// over the existential `any PermissionReasonProtocol` is awkward; the
/// snapshot uses the concrete ``PlaceholderPermissionReason`` so
/// SwiftUI diffing remains cheap.
public struct SessionSnapshot: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var status: SessionStatus
    public var currentAction: String
    public var responseText: String
    public var activeTool: ToolProgress?
    public var permissionPrompt: PermissionReasonBridge?
    public var lastUpdated: Date
    public var originalQuery: String

    public init(from session: SiriSession) {
        self.id = session.id
        self.status = session.status
        self.currentAction = session.currentAction
        self.responseText = session.responseText
        self.activeTool = session.activeTool
        self.permissionPrompt = session.permissionPrompt
        self.lastUpdated = session.lastUpdated
        self.originalQuery = session.originalQuery
    }

    public init(
        id: UUID,
        status: SessionStatus = .idle,
        currentAction: String = "",
        responseText: String = "",
        activeTool: ToolProgress? = nil,
        permissionPrompt: PermissionReasonBridge? = nil,
        lastUpdated: Date = Date(),
        originalQuery: String = ""
    ) {
        self.id = id
        self.status = status
        self.currentAction = currentAction
        self.responseText = responseText
        self.activeTool = activeTool
        self.permissionPrompt = permissionPrompt
        self.lastUpdated = lastUpdated
        self.originalQuery = originalQuery
    }

    /// Empty snapshot used before the first payload arrives.
    public static func empty(id: UUID) -> SessionSnapshot {
        SessionSnapshot(id: id, status: .idle, currentAction: "", responseText: "", lastUpdated: .distantPast)
    }
}
