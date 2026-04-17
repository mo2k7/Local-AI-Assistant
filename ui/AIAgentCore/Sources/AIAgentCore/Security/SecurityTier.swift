// SecurityTier.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.2.

import Foundation

/// The 5-tier security model governing how the agent's tool calls are attested
/// and surfaced to the user.
///
/// Tiers are ordered strictly increasing — `t0 < t1 < t2 < t3 < t4`. Comparison
/// is used throughout the broker (e.g. "force `.single` scope when `tier >= .t3`").
///
/// | Tier | Attestation | UI treatment |
/// | ---- | ----------- | ------------ |
/// | `t0` — Auto      | None required; audit-log only. | Silent. |
/// | `t1` — Notice    | Required; auto-approved after 3s unless denied. | Single-line banner; non-blocking. |
/// | `t2` — Confirm   | Required; `[Allow] [Deny]` buttons. | Permission card; blocks progress. |
/// | `t3` — Destructive | Required; action-verb button (e.g. "Delete 3 files") with red accent. | Prominent warning card. |
/// | `t4` — Critical  | Required; two-tap confirmation. | Full-overlay warning + affected-paths list. |
public enum SecurityTier: String, Codable, Comparable, Sendable, CaseIterable {
    /// No attestation required. Used for read-only, non-sensitive calls.
    case t0
    /// Notice-only tier: the user sees what's happening but does not have to block to confirm.
    case t1
    /// Confirmation tier: the user must tap [Allow] before the call proceeds.
    case t2
    /// Destructive tier: the user must tap an action-verb button; card is red-accented.
    case t3
    /// Critical tier: two-tap confirm + full overlay with affected paths.
    case t4

    /// Strict ordering used by `<`. Private to keep the public API focused on the semantic names.
    private var ordinal: Int {
        switch self {
        case .t0: return 0
        case .t1: return 1
        case .t2: return 2
        case .t3: return 3
        case .t4: return 4
        }
    }

    public static func < (lhs: SecurityTier, rhs: SecurityTier) -> Bool {
        lhs.ordinal < rhs.ordinal
    }

    /// Human-readable label for UI / logging. Use `displayName` instead of the raw value
    /// when presenting the tier to users or in audit logs.
    public var displayName: String {
        switch self {
        case .t0: return "T0 — Auto"
        case .t1: return "T1 — Notice"
        case .t2: return "T2 — Confirm"
        case .t3: return "T3 — Destructive"
        case .t4: return "T4 — Critical"
        }
    }
}
