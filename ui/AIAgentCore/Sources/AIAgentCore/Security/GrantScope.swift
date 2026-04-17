// GrantScope.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.6.

import Foundation

/// How long a grant remains valid once the user has approved it.
///
/// Per spec §5.6:
///
/// | Scope | Duration | Availability |
/// | ----- | -------- | ------------ |
/// | `.single` | This tool call only | All tiers |
/// | `.session` | Active Siri session | T1, T2 only |
/// | `.remember` | Persistent until revoked | T1, T2 only |
/// | `.resource` | For this specific resource, forever | T1, T2 only |
///
/// T3/T4 calls always force `.single` regardless of what the LLM requests.
/// Use `GrantScope.enforcedScope(requested:tier:)` to compute the effective scope.
public enum GrantScope: String, Codable, Sendable, CaseIterable {
    /// This specific tool call only — the grant is consumed on use.
    case single
    /// Valid for the duration of the active Siri session.
    case session
    /// Persistent — survives app relaunches until the user revokes it in Settings.
    case remember
    /// Persistent, bound to a specific resource — survives until the user revokes it.
    case resource

    /// Human-readable label for UI / logging.
    public var displayName: String {
        switch self {
        case .single: return "Just this time"
        case .session: return "For this session"
        case .remember: return "Remember"
        case .resource: return "For this resource"
        }
    }
}

public extension GrantScope {
    /// Enforces the spec §5.6 rule: T3/T4 tiers force `.single` scope regardless
    /// of what the LLM requested. This downgrade is silent — callers should still
    /// log an audit event (`grant_scope_downgraded`) when the returned scope
    /// differs from the requested scope.
    ///
    /// - Parameters:
    ///   - requested: The scope the LLM asked for via `request_permission`.
    ///   - tier: The resolved security tier of the call.
    /// - Returns: `.single` if `tier >= .t3`; otherwise the requested scope.
    static func enforcedScope(requested: GrantScope, tier: SecurityTier) -> GrantScope {
        tier >= .t3 ? .single : requested
    }
}
