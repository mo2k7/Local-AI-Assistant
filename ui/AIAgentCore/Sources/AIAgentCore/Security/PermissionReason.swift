// PermissionReason.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.3, §5.5.

import Foundation

/// Cross-module contract consumed by `AgentEvent.permissionNeeded` (owned by
/// Agent A in Wave 1). Any type that represents a permission attestation — the
/// structured reason produced by the LLM's `request_permission` pseudo-tool —
/// must conform to this protocol.
///
/// Kept as a protocol (rather than a concrete type) so the progress event
/// taxonomy can reference permission attestations without pulling in the full
/// concrete `PermissionReason` value type, breaking the module-level cyclic
/// dependency between `Progress` and `Security`.
public protocol PermissionReasonProtocol: Codable, Sendable {
    /// Stable identifier — used by `PermissionBroker` to correlate the
    /// request with the user's response and by the audit trail.
    var id: UUID { get }
    /// Tool name that is about to be invoked (e.g. `"apply_ops"`).
    var tool: String { get }
    /// Verb phrase describing what will happen (e.g. `"Delete"`, `"Move"`).
    var action: String { get }
    /// LLM-authored prose explaining *why* the user benefits. Shown verbatim
    /// on the permission card.
    var purpose: String { get }
    /// LLM-authored prose explaining what happens if the user denies the call.
    var consequence: String { get }
    /// Resolved security tier governing how the card is surfaced.
    var tier: SecurityTier { get }
}

/// Errors thrown by `PermissionReason.init` when the LLM's attestation fails
/// server-side validation (mirrors the JSON schema validation in
/// `schemas/request_permission.json`, spec §5.5).
public enum PermissionReasonError: Error, Equatable, Sendable {
    /// Purpose length is outside the 20–500 char window.
    case purposeLength(Int)
    /// Consequence length is outside the 10–300 char window.
    case consequenceLength(Int)
    /// Action length is outside the 3–40 char window.
    case actionLength(Int)
    /// Tool name is empty.
    case toolEmpty
    /// A heuristic detected a prompt-injection attempt in the LLM prose.
    case injectionDetected(reason: String)
}

/// The canonical structured reason the LLM must produce before any T1+ tool
/// call. Validation in the initializer mirrors the JSON schema at
/// `schemas/request_permission.json` — "just allow it" and empty prose are
/// rejected up-front.
public struct PermissionReason: PermissionReasonProtocol, Identifiable, Equatable, Hashable {
    /// Stable identifier used by broker + audit trail to correlate the lifecycle.
    public let id: UUID
    /// Tool name (e.g. `"apply_ops"`). Must be non-empty.
    public let tool: String
    /// Verb phrase, 3-40 chars (e.g. `"Delete"`, `"Move to Trash"`).
    public let action: String
    /// Typed target of the tool call.
    public let resource: ResourceIdentifier
    /// LLM-authored prose explaining why. 20-500 chars.
    public let purpose: String
    /// LLM-authored prose explaining what happens if denied. 10-300 chars.
    public let consequence: String
    /// Requested grant scope — may be downgraded to `.single` for T3/T4; see
    /// `GrantScope.enforcedScope(requested:tier:)`.
    public let scope: GrantScope
    /// Resolved security tier driving the card's visual treatment.
    public let tier: SecurityTier
    /// Wall-clock timestamp the LLM issued the attestation.
    public let requestedAt: Date
    /// Session in which this attestation was created.
    public let sessionID: UUID

    /// Throwing initializer that enforces the schema constraints from §5.5.
    ///
    /// - Throws: `PermissionReasonError` if any field violates the constraints.
    public init(
        id: UUID = UUID(),
        tool: String,
        action: String,
        resource: ResourceIdentifier,
        purpose: String,
        consequence: String,
        scope: GrantScope,
        tier: SecurityTier,
        sessionID: UUID,
        requestedAt: Date = Date()
    ) throws {
        let trimmedTool = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTool.isEmpty else {
            throw PermissionReasonError.toolEmpty
        }
        let actionChars = action.count
        guard actionChars >= 3 && actionChars <= 40 else {
            throw PermissionReasonError.actionLength(actionChars)
        }
        let purposeChars = purpose.count
        guard purposeChars >= 20 && purposeChars <= 500 else {
            throw PermissionReasonError.purposeLength(purposeChars)
        }
        let consequenceChars = consequence.count
        guard consequenceChars >= 10 && consequenceChars <= 300 else {
            throw PermissionReasonError.consequenceLength(consequenceChars)
        }

        self.id = id
        self.tool = trimmedTool
        self.action = action
        self.resource = resource
        self.purpose = purpose
        self.consequence = consequence
        // Enforce §5.6 scope downgrade at construction time too, so the broker
        // cannot accidentally persist a T3/T4 grant with a wider scope.
        self.scope = GrantScope.enforcedScope(requested: scope, tier: tier)
        self.tier = tier
        self.requestedAt = requestedAt
        self.sessionID = sessionID
    }
}
