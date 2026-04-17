// AuthorizationToken.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.4.

import Foundation

/// Token returned by `PermissionBroker.authorize(...)` when a tool call is
/// cleared to proceed. Tools receive the token via the thread-local runtime
/// guard (§5.10) — a missing token is treated as a bypass attempt and causes
/// a fatal-error in DEBUG / a `policy_violation_bypass_attempt` audit event
/// in Release.
///
/// `grantID` is `nil` for T0 auto-approved calls, since no grant record is
/// persisted for them.
public struct AuthorizationToken: Sendable, Equatable, Hashable {
    /// Session that issued this authorization.
    public let sessionID: UUID
    /// Grant backing this token — `nil` for T0 auto-approved calls.
    public let grantID: UUID?
    /// Tool name this token authorizes. Tools compare against their own name
    /// as a defense-in-depth check against accidentally handing the wrong
    /// token to a different tool.
    public let tool: String
    /// Wall-clock timestamp the authorization was granted. Used by the audit
    /// trail and by tools that need to enforce freshness.
    public let authorizedAt: Date

    public init(
        sessionID: UUID,
        grantID: UUID?,
        tool: String,
        authorizedAt: Date = Date()
    ) {
        self.sessionID = sessionID
        self.grantID = grantID
        self.tool = tool
        self.authorizedAt = authorizedAt
    }
}
