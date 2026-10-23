// Grant.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.7, §7.6.

import Foundation

/// Where a grant came from. Used by the revocation UI (§6.6) and the audit
/// trail so the user can see *why* each grant exists.
public enum GrantSource: String, Codable, Sendable, CaseIterable {
    /// The user approved a live permission card during an agent session.
    case userConfirmed
    /// The grant was pre-granted during first-launch onboarding (§6.2).
    case onboardingPreGrant
    /// The grant came from an inline `IntentFile` folder picker (§6.3).
    case inlinePicker
    /// The grant was produced by approving a plan in Plan Mode (§7.5).
    case planModeApproval
    /// The grant was auto-issued for a T0 call — no user interaction.
    case autoT0
}

/// Persisted grant record. Satisfies permission checks by `PermissionBroker`
/// when it `findMatching(...)` for a pending tool call.
///
/// Grants may expire automatically (§7.6):
/// - `useCount > 1000` → expired
/// - `age > 90 days` → expired
/// - Tool schema `policyVersion` mismatch → `update_required`; re-prompt with
///   updated reason. (The policy-bump check is applied by the broker at
///   consumption time, not by `GrantStore` itself.)
public struct Grant: Codable, Identifiable, Sendable, Equatable, Hashable {
    /// Stable grant identifier.
    public let id: UUID
    /// The structured attestation that produced this grant.
    public let reason: PermissionReason
    /// Effective scope after any T3/T4 enforcement.
    public let scope: GrantScope
    /// How this grant was obtained.
    public let source: GrantSource
    /// When the grant was first issued.
    public let createdAt: Date
    /// Last time the grant satisfied a tool call. `nil` before first consumption.
    public var lastUsed: Date?
    /// Number of tool calls this grant has satisfied. Used by the expiry rule.
    public var useCount: Int
    /// Tool schema version at the time of granting. The broker re-prompts when
    /// this doesn't match the current schema version (spec §7.6).
    public let policyVersion: String
    /// If the grant was produced by Plan Mode approval, the plan it binds to
    /// (§7.5). When set, the grant is only valid for `files` apply calls carrying
    /// the same plan ID.
    public let planID: UUID?
    /// If the grant is `.session`-scoped, the session it belongs to. `nil` for
    /// persistent scopes.
    public let sessionID: UUID?

    public init(
        id: UUID = UUID(),
        reason: PermissionReason,
        scope: GrantScope,
        source: GrantSource,
        createdAt: Date = Date(),
        lastUsed: Date? = nil,
        useCount: Int = 0,
        policyVersion: String,
        planID: UUID? = nil,
        sessionID: UUID? = nil
    ) {
        self.id = id
        self.reason = reason
        self.scope = scope
        self.source = source
        self.createdAt = createdAt
        self.lastUsed = lastUsed
        self.useCount = useCount
        self.policyVersion = policyVersion
        self.planID = planID
        self.sessionID = sessionID
    }

    // MARK: - Expiry

    /// Reasons a grant can be considered expired. Mirrors `grant_expired` audit
    /// event variants in §5.8.
    public enum ExpiryReason: String, Codable, Sendable {
        case useCount
        case age
        case policyBump
    }

    /// Maximum allowed `useCount` before a grant is treated as expired.
    public static let useCountCeiling: Int = 1000
    /// Maximum allowed age before a grant is treated as expired.
    public static let maxAge: TimeInterval = 90 * 24 * 60 * 60 // 90 days

    /// Whether this grant is expired relative to `now`. Does not cover the
    /// `policyBump` case — that check depends on the current tool schema
    /// version, which is the broker's responsibility.
    public func isExpired(now: Date = Date()) -> Bool {
        expiryReason(now: now) != nil
    }

    /// Returns the reason the grant is expired, or `nil` if still valid.
    public func expiryReason(now: Date = Date()) -> ExpiryReason? {
        if useCount > Grant.useCountCeiling { return .useCount }
        if now.timeIntervalSince(createdAt) > Grant.maxAge { return .age }
        return nil
    }
}
