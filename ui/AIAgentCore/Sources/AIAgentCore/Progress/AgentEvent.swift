//
//  AgentEvent.swift
//  AIAgentCore — Progress module (Wave 1 Agent A)
//
//  10-case event taxonomy that flows from the agent engine into the
//  ``ProgressStore``.  This is the only mutation API the engine uses;
//  ``ProgressStore.apply(_:sessionID:)`` is the only writer.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §3.3.
//

import Foundation

// MARK: - Forward-reference protocol for cross-agent dependencies

/// Forward-reference for the Errors module's `AgentError` enum.
///
/// The Errors module (Wave 1 Agent C) produces a concrete
/// `public enum AgentError: Error, Codable { … }` conforming to this
/// protocol.  Declared here (rather than in Errors) so the Progress
/// module can compile in isolation and so the cross-module surface
/// stays minimal: the snippet tier only needs a stable `code` for
/// Codable persistence and a short redacted `message`.
///
/// Errors module refinements (`errorID`, `category`, …) are published
/// as a derived protocol inside that module.
public protocol AgentErrorProtocol: Error, Sendable {
    /// Stable discriminator used for Codable persistence and audit logs
    /// (e.g. `"networkUnreachable"`, `"permissionDenied"`).
    var code: String { get }
    /// One-sentence human-readable context (redacted — safe to persist).
    var message: String { get }
}

// NOTE: `PermissionReasonProtocol` is declared by the Security module
// (see `Security/PermissionReason.swift`).  We reference that protocol
// directly rather than redeclare it; redeclaring would create an
// ambiguous type-lookup error at module build time.

// MARK: - Minimal placeholder types

/// Minimal placeholder for the Errors module's `AgentError`.
///
/// Conforms to ``AgentErrorProtocol``.  Used only for Codable
/// round-tripping when Progress serialises `AgentEvent.error` without
/// knowing the real concrete type — the encoded form is always this
/// structure, so on-disk events stay decodable across module updates.
public struct PlaceholderAgentError: AgentErrorProtocol, Codable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String = "") {
        self.code = code
        self.message = message
    }
}

// MARK: - Supporting enums

/// Apple Intelligence routing schema that surfaced a given query.
///
/// Mirrors §2.2 intent surface.  `.custom` captures the non-schema
/// intents (`AskAgentIntent`, `SendQueryIntent`, `LaunchAgentIntent`,
/// `GrantFolderAccessIntent`).
public enum RoutingSchema: String, Codable, Sendable, CaseIterable, Equatable {
    case filesSearch
    case browserSearch
    case notesCreate
    case filesOpenFile
    case custom
}

/// Why an active session was cancelled.
///
/// Used by ``AgentEvent/cancelled(reason:)``.
public enum CancelReason: String, Codable, Sendable, CaseIterable, Equatable {
    /// User said "stop" / dismissed inside the Siri overlay.
    case userCancelledViaSiri
    /// User tapped **Cancel** in the Live Activity.
    case userCancelledViaActivity
    /// Siri 12-second ceiling elapsed with no work product.
    case timeout
    /// Another higher-priority system event (e.g. incoming call)
    /// interrupted the session.
    case systemInterrupt
}

// MARK: - AgentEvent

/// The 10-case event taxonomy emitted by the agent engine.
///
/// `ProgressStore.apply(_:)` is the single authoritative write path;
/// every mutation goes through this enum.
///
/// Codable round-trip semantics:
/// - `.permissionNeeded` is encoded/decoded as the concrete
///   ``PermissionReason`` from the Security module.  Any conforming
///   `any PermissionReasonProtocol` instance at the call site is
///   projected into that concrete shape on encode — a tiny amount of
///   data loss (custom fields on future refinements won't survive)
///   in exchange for a stable wire format.
/// - `.error` is encoded/decoded as ``PlaceholderAgentError`` for the
///   same reason.  Producers that need richer semantics (audit
///   correlation IDs, categories) should write to the audit log
///   directly — Progress events are a UI stream, not a log tape.
public enum AgentEvent: Codable, Sendable {
    case routed(schema: RoutingSchema, originalText: String)
    case thinking
    case toolStart(name: String, humanStatus: String)
    case toolProgress(name: String, detail: String)
    case toolEnd(name: String, summary: String)
    case textDelta(String)
    case permissionNeeded(any PermissionReasonProtocol)
    case error(any AgentErrorProtocol)
    case complete(finalText: String)
    case cancelled(reason: CancelReason)

    // MARK: Codable

    private enum Kind: String, Codable {
        case routed, thinking, toolStart, toolProgress, toolEnd
        case textDelta, permissionNeeded, error, complete, cancelled
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case schema
        case originalText
        case name
        case humanStatus
        case detail
        case summary
        case text
        case permission
        case error
        case finalText
        case reason
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .routed(let schema, let originalText):
            try c.encode(Kind.routed, forKey: .kind)
            try c.encode(schema, forKey: .schema)
            try c.encode(originalText, forKey: .originalText)
        case .thinking:
            try c.encode(Kind.thinking, forKey: .kind)
        case .toolStart(let name, let humanStatus):
            try c.encode(Kind.toolStart, forKey: .kind)
            try c.encode(name, forKey: .name)
            try c.encode(humanStatus, forKey: .humanStatus)
        case .toolProgress(let name, let detail):
            try c.encode(Kind.toolProgress, forKey: .kind)
            try c.encode(name, forKey: .name)
            try c.encode(detail, forKey: .detail)
        case .toolEnd(let name, let summary):
            try c.encode(Kind.toolEnd, forKey: .kind)
            try c.encode(name, forKey: .name)
            try c.encode(summary, forKey: .summary)
        case .textDelta(let text):
            try c.encode(Kind.textDelta, forKey: .kind)
            try c.encode(text, forKey: .text)
        case .permissionNeeded(let reason):
            try c.encode(Kind.permissionNeeded, forKey: .kind)
            // Accept any conformer; encode via the concrete shape
            // expected by the Security module so the format is
            // stable regardless of the producer's subtype.
            if let concrete = reason as? PermissionReason {
                try c.encode(concrete, forKey: .permission)
            } else {
                // Best-effort fall-through for test doubles: encode
                // the subset of fields the Progress tier displays.
                let bridge = PermissionReasonBridge(from: reason)
                try c.encode(bridge, forKey: .permission)
            }
        case .error(let err):
            try c.encode(Kind.error, forKey: .kind)
            let placeholder = PlaceholderAgentError(
                code: err.code,
                message: err.message
            )
            try c.encode(placeholder, forKey: .error)
        case .complete(let finalText):
            try c.encode(Kind.complete, forKey: .kind)
            try c.encode(finalText, forKey: .finalText)
        case .cancelled(let reason):
            try c.encode(Kind.cancelled, forKey: .kind)
            try c.encode(reason, forKey: .reason)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .routed:
            let schema = try c.decode(RoutingSchema.self, forKey: .schema)
            let text = try c.decode(String.self, forKey: .originalText)
            self = .routed(schema: schema, originalText: text)
        case .thinking:
            self = .thinking
        case .toolStart:
            let name = try c.decode(String.self, forKey: .name)
            let status = try c.decode(String.self, forKey: .humanStatus)
            self = .toolStart(name: name, humanStatus: status)
        case .toolProgress:
            let name = try c.decode(String.self, forKey: .name)
            let detail = try c.decode(String.self, forKey: .detail)
            self = .toolProgress(name: name, detail: detail)
        case .toolEnd:
            let name = try c.decode(String.self, forKey: .name)
            let summary = try c.decode(String.self, forKey: .summary)
            self = .toolEnd(name: name, summary: summary)
        case .textDelta:
            let text = try c.decode(String.self, forKey: .text)
            self = .textDelta(text)
        case .permissionNeeded:
            // Try the concrete Security type first; fall back to the
            // lightweight bridge for tests / older payloads.
            if let concrete = try? c.decode(PermissionReason.self, forKey: .permission) {
                self = .permissionNeeded(concrete)
            } else {
                let bridge = try c.decode(PermissionReasonBridge.self, forKey: .permission)
                self = .permissionNeeded(bridge)
            }
        case .error:
            let placeholder = try c.decode(PlaceholderAgentError.self, forKey: .error)
            self = .error(placeholder)
        case .complete:
            let text = try c.decode(String.self, forKey: .finalText)
            self = .complete(finalText: text)
        case .cancelled:
            let reason = try c.decode(CancelReason.self, forKey: .reason)
            self = .cancelled(reason: reason)
        }
    }
}

// MARK: - Lightweight PermissionReason bridge

/// Test/fallback conformer to ``PermissionReasonProtocol``.
///
/// Carries just the fields the protocol requires so Progress can
/// round-trip an `AgentEvent.permissionNeeded` even when the producer
/// used a mock instead of the full ``PermissionReason`` value type.
///
/// NOTE: The tier field defaults to `.t2` (Confirm) — a safe middle
/// value for display purposes when a real tier isn't available.
public struct PermissionReasonBridge: PermissionReasonProtocol, Codable, Equatable {
    public let id: UUID
    public let tool: String
    public let action: String
    public let purpose: String
    public let consequence: String
    public let tier: SecurityTier

    public init(
        id: UUID = UUID(),
        tool: String,
        action: String,
        purpose: String,
        consequence: String,
        tier: SecurityTier = .t2
    ) {
        self.id = id
        self.tool = tool
        self.action = action
        self.purpose = purpose
        self.consequence = consequence
        self.tier = tier
    }

    /// Project an arbitrary conformer into a bridge value.
    public init(from reason: any PermissionReasonProtocol) {
        self.id = reason.id
        self.tool = reason.tool
        self.action = reason.action
        self.purpose = reason.purpose
        self.consequence = reason.consequence
        self.tier = reason.tier
    }
}

// MARK: - Convenience

extension AgentEvent {
    /// Whether this event must be flushed immediately (bypassing the
    /// 50 ms text-delta coalescing window).  See §3.4.
    public var requiresImmediateFlush: Bool {
        switch self {
        case .textDelta:
            return false
        case .routed, .thinking, .toolStart, .toolProgress, .toolEnd,
             .permissionNeeded, .error, .complete, .cancelled:
            return true
        }
    }

    /// Short human-readable tag for diagnostics / audit logs.
    public var tag: String {
        switch self {
        case .routed: return "routed"
        case .thinking: return "thinking"
        case .toolStart: return "toolStart"
        case .toolProgress: return "toolProgress"
        case .toolEnd: return "toolEnd"
        case .textDelta: return "textDelta"
        case .permissionNeeded: return "permissionNeeded"
        case .error: return "error"
        case .complete: return "complete"
        case .cancelled: return "cancelled"
        }
    }
}
