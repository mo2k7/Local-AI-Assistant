// GrantUsageStatistics.swift
// Part of AIAgentCore — Phase 2 P2.6 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §A.2 P2.6.
//
// Summary statistics over a population of `Grant` values. Produced by
// `GrantUsageAnalyzer.analyze(grants:now:)` en route to the recommendation
// stage. This is a pure value type — no persistence, no I/O.
//
// Phase 1 uses static defaults for grant cache expiry (90 days / 1000 uses,
// see `Grant.maxAge` / `Grant.useCountCeiling`). Phase 2 P2.6 is an
// analytics-only layer: these statistics feed a recommendation that a future
// admin / Settings UI can apply; the analyzer never mutates `GrantStore`.

import Foundation

/// A summary bundle of statistics over the grant population, produced by
/// `GrantUsageAnalyzer`. Values are independent of the current expiry
/// thresholds, so the same statistics can drive different recommendations as
/// tuning heuristics evolve.
public struct GrantUsageStatistics: Codable, Sendable, Equatable {
    /// Total number of grants in the analyzed population.
    public let totalGrants: Int
    /// Grants that have been exercised at least once in the last 30 days
    /// (`useCount > 0` AND `lastUsed >= now - 30d`).
    public let activeGrants: Int
    /// Grants that are currently expired because `age > Grant.maxAge`.
    public let expiredByAge: Int
    /// Grants that are currently expired because `useCount > Grant.useCountCeiling`.
    public let expiredByUseCount: Int
    /// Median number of days between uses for grants with at least 2 uses —
    /// approximated as `(lastUsed - createdAt) / (useCount - 1)` per grant, then
    /// the median across that set. `nil` when no grant has `useCount >= 2`.
    public let medianDaysBetweenUses: Double?
    /// 95th-percentile age (in days) between `createdAt` and the grant's first
    /// use. Indicates how long grants sit unused before they are first
    /// exercised — a large p95 suggests sparse initial use. `nil` when no
    /// grant has been used at least once.
    ///
    /// Implementation note: because only `lastUsed` (not first-use) is
    /// tracked on `Grant`, this value is `(lastUsed - createdAt)` for
    /// `useCount == 1` grants and falls back to the same delta for
    /// multi-use grants (representing an upper-bound on first-use age).
    public let p95AgeAtFirstUse: Double?
    /// Mean `useCount` across the population. `0` for an empty population.
    public let meanUseCount: Double
    /// Distribution of grants by tool name (`grant.reason.tool`).
    public let toolDistribution: [String: Int]
    /// Distribution of grants by scope (`grant.scope.rawValue`).
    public let scopeDistribution: [String: Int]

    /// Designated initializer. All fields are required so the bundle is
    /// deterministic and the analyzer is the single authority for population.
    public init(
        totalGrants: Int,
        activeGrants: Int,
        expiredByAge: Int,
        expiredByUseCount: Int,
        medianDaysBetweenUses: Double?,
        p95AgeAtFirstUse: Double?,
        meanUseCount: Double,
        toolDistribution: [String: Int],
        scopeDistribution: [String: Int]
    ) {
        self.totalGrants = totalGrants
        self.activeGrants = activeGrants
        self.expiredByAge = expiredByAge
        self.expiredByUseCount = expiredByUseCount
        self.medianDaysBetweenUses = medianDaysBetweenUses
        self.p95AgeAtFirstUse = p95AgeAtFirstUse
        self.meanUseCount = meanUseCount
        self.toolDistribution = toolDistribution
        self.scopeDistribution = scopeDistribution
    }

    /// Zero-valued statistics, used for empty populations and as a
    /// conservative baseline for the low-confidence recommendation path.
    public static let empty = GrantUsageStatistics(
        totalGrants: 0,
        activeGrants: 0,
        expiredByAge: 0,
        expiredByUseCount: 0,
        medianDaysBetweenUses: nil,
        p95AgeAtFirstUse: nil,
        meanUseCount: 0,
        toolDistribution: [:],
        scopeDistribution: [:]
    )
}
