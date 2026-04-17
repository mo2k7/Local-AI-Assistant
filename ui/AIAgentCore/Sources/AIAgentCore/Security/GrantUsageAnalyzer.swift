// GrantUsageAnalyzer.swift
// Part of AIAgentCore — Phase 2 P2.6 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §A.2 P2.6.
//
// Analyze historical grant usage (age, useCount, last-used patterns) and
// recommend adjusted expiry defaults. This is a PURE ANALYTICS module — it
// never mutates `GrantStore`. It emits `ExpiryRecommendation` values that a
// future admin / Settings UI consumes.

import Foundation

// MARK: - ExpiryRecommendation

/// An expiry-default recommendation derived from a grant population by
/// `GrantUsageAnalyzer`. The recommendation is never applied automatically —
/// callers (typically a future Settings UI) decide whether to adopt it.
///
/// The two tunable thresholds mirror the live constants in `Grant`:
/// - `recommendedMaxAgeDays` → `Grant.maxAge` (currently 90 days).
/// - `recommendedUseCountCeiling` → `Grant.useCountCeiling` (currently 1000).
public struct ExpiryRecommendation: Codable, Sendable, Equatable {
    /// Recommended `Grant.maxAge` in days. Phase 1 default: 90.
    public let recommendedMaxAgeDays: Int
    /// Recommended `Grant.useCountCeiling`. Phase 1 default: 1000.
    public let recommendedUseCountCeiling: Int
    /// Confidence in the recommendation, driven primarily by sample size.
    public let confidence: Confidence
    /// Human-readable explanation of which heuristics fired. Always
    /// non-empty — a low-confidence recommendation still explains "insufficient
    /// data, returned defaults".
    public let rationale: String
    /// The statistics bundle that produced this recommendation. Carried along
    /// so auditors / UI can display the same numbers that drove the decision.
    public let basedOnStatistics: GrantUsageStatistics

    /// Confidence bucket for the recommendation.
    ///
    /// | Case     | Sample size     |
    /// | -------- | --------------- |
    /// | `.low`    | < 20 grants     |
    /// | `.medium` | 20–100 grants   |
    /// | `.high`   | > 100 grants    |
    public enum Confidence: String, Codable, Sendable {
        /// Insufficient data (<20 grants) — defaults are returned unchanged.
        case low
        /// Moderate sample (20–100 grants) — heuristics may fire but the
        /// adjustments are conservative.
        case medium
        /// Large sample (>100 grants) — full heuristic set applied.
        case high
    }

    /// Designated initializer.
    public init(
        recommendedMaxAgeDays: Int,
        recommendedUseCountCeiling: Int,
        confidence: Confidence,
        rationale: String,
        basedOnStatistics: GrantUsageStatistics
    ) {
        self.recommendedMaxAgeDays = recommendedMaxAgeDays
        self.recommendedUseCountCeiling = recommendedUseCountCeiling
        self.confidence = confidence
        self.rationale = rationale
        self.basedOnStatistics = basedOnStatistics
    }
}

// MARK: - GrantUsageAnalyzer

/// Pure, stateless analyzer that turns a population of `Grant` values into
/// statistics and (conservative) expiry-default recommendations.
///
/// The analyzer is a value type — callers invoke it synchronously, and
/// multiple analyses can proceed in parallel without coordination. It never
/// mutates `GrantStore` or touches persistence.
///
/// ### Default thresholds (mirror `Grant` constants)
///
/// - Max age: **90 days**
/// - Use count ceiling: **1000**
///
/// ### Heuristics
///
/// The heuristics are deliberately conservative: they only tighten on strong
/// signal, and they only loosen when there is a clear usage-pattern reason to
/// do so. All adjustments are clamped to reasonable bounds.
///
/// - `medianDaysBetweenUses > 45` AND `totalGrants >= 50`
///   → increase max age to `min(180, medianDaysBetweenUses * 3.5)` days.
///   *Users clearly use grants sparsely; a 90-day expiry churns too many grants.*
/// - `medianDaysBetweenUses < 3` AND `totalGrants >= 50`
///   → decrease max age to `max(30, medianDaysBetweenUses * 15)` days.
///   *Grants are being exercised frequently; shorter expiry yields a hygiene
///   benefit that outweighs the re-prompt convenience cost.*
/// - `meanUseCount > 500` AND `totalGrants < 100`
///   → increase ceiling to `max(1000, meanUseCount * 3)` with a low-confidence note.
/// - `expiredByUseCount / totalGrants > 0.25`
///   → decrease ceiling by 30% (floor 500).
///   *Too many grants are being retired by count; lowering reduces the blast
///   radius of a compromised grant without meaningfully hurting UX.*
public struct GrantUsageAnalyzer: Sendable {
    /// Starting point for `recommendedMaxAgeDays` — matches `Grant.maxAge`.
    public static let defaultMaxAgeDays: Int = 90
    /// Starting point for `recommendedUseCountCeiling` — matches `Grant.useCountCeiling`.
    public static let defaultUseCountCeiling: Int = 1000

    /// Minimum sample size to promote confidence out of `.low`.
    private static let minSampleForMedium: Int = 20
    /// Minimum sample size to promote confidence to `.high`.
    private static let minSampleForHigh: Int = 100
    /// Minimum sample size before age heuristics fire.
    private static let minSampleForAgeHeuristic: Int = 50
    /// Window (in days) for the "active" active-grant count.
    private static let activeWindowDays: Double = 30

    /// Create an analyzer. Stateless — the initializer is here only to give
    /// the type a stable public API surface.
    public init() {}

    // MARK: - Analysis

    /// Compute statistics for a population of grants.
    ///
    /// - Parameters:
    ///   - grants: The population to analyze. May be empty — the analyzer
    ///     returns `GrantUsageStatistics.empty` in that case.
    ///   - now: Reference time used for age-based computations. Defaults to
    ///     `Date()`; tests should inject a fixed value.
    public func analyze(grants: [Grant], now: Date = Date()) -> GrantUsageStatistics {
        guard !grants.isEmpty else { return .empty }

        let maxAgeSeconds = Grant.maxAge
        let useCeiling = Grant.useCountCeiling
        let activeCutoff = now.addingTimeInterval(-Self.activeWindowDays * 86_400)

        var activeGrants = 0
        var expiredByAge = 0
        var expiredByUseCount = 0
        var totalUseCount: Int = 0
        var betweenUseDays: [Double] = []
        var firstUseAgeDays: [Double] = []
        var toolDistribution: [String: Int] = [:]
        var scopeDistribution: [String: Int] = [:]

        for grant in grants {
            // Active: used at least once AND lastUsed within the window.
            if grant.useCount > 0, let lastUsed = grant.lastUsed, lastUsed >= activeCutoff {
                activeGrants += 1
            }
            // Expiry accounting — use Grant's rules verbatim. Note: a grant
            // can be expired by both rules simultaneously; we attribute to
            // `useCount` first to match `Grant.expiryReason` precedence.
            if grant.useCount > useCeiling {
                expiredByUseCount += 1
            } else if now.timeIntervalSince(grant.createdAt) > maxAgeSeconds {
                expiredByAge += 1
            }
            totalUseCount += grant.useCount

            // Median days between uses — only defined for grants with ≥2 uses.
            if grant.useCount >= 2, let lastUsed = grant.lastUsed {
                let spanSeconds = lastUsed.timeIntervalSince(grant.createdAt)
                // Clamp negatives to 0 in case of clock skew.
                let clampedSpan = max(0, spanSeconds)
                let intervals = Double(grant.useCount - 1)
                let days = (clampedSpan / 86_400) / intervals
                betweenUseDays.append(days)
            }

            // p95 age at first use — we only have `lastUsed`, so for
            // `useCount == 1` this is exact; for multi-use we use the same
            // delta as an upper-bound proxy.
            if grant.useCount >= 1, let lastUsed = grant.lastUsed {
                let span = max(0, lastUsed.timeIntervalSince(grant.createdAt)) / 86_400
                firstUseAgeDays.append(span)
            }

            toolDistribution[grant.reason.tool, default: 0] += 1
            scopeDistribution[grant.scope.rawValue, default: 0] += 1
        }

        let median = Self.median(betweenUseDays)
        let p95 = Self.percentile(firstUseAgeDays, percentile: 0.95)
        let mean = Double(totalUseCount) / Double(grants.count)

        return GrantUsageStatistics(
            totalGrants: grants.count,
            activeGrants: activeGrants,
            expiredByAge: expiredByAge,
            expiredByUseCount: expiredByUseCount,
            medianDaysBetweenUses: median,
            p95AgeAtFirstUse: p95,
            meanUseCount: mean,
            toolDistribution: toolDistribution,
            scopeDistribution: scopeDistribution
        )
    }

    // MARK: - Recommendation

    /// Produce an expiry-default recommendation from a grant population.
    /// Current `Grant` defaults (90 days / 1000 uses) are returned if
    /// confidence is `.low` (fewer than 20 grants).
    ///
    /// - Parameters:
    ///   - grants: Population the recommendation is derived from.
    ///   - now: Reference time — forwarded to `analyze(grants:now:)`.
    public func recommend(grants: [Grant], now: Date = Date()) -> ExpiryRecommendation {
        let stats = analyze(grants: grants, now: now)

        // Low-confidence path: always return defaults with an explicit rationale.
        if stats.totalGrants < Self.minSampleForMedium {
            return ExpiryRecommendation(
                recommendedMaxAgeDays: Self.defaultMaxAgeDays,
                recommendedUseCountCeiling: Self.defaultUseCountCeiling,
                confidence: .low,
                rationale: "Insufficient data (\(stats.totalGrants) grants; need ≥\(Self.minSampleForMedium)). Using defaults.",
                basedOnStatistics: stats
            )
        }

        let confidence: ExpiryRecommendation.Confidence =
            stats.totalGrants > Self.minSampleForHigh ? .high : .medium

        var maxAgeDays = Self.defaultMaxAgeDays
        var ceiling = Self.defaultUseCountCeiling
        var reasons: [String] = []

        // --- Max-age heuristics (require >=50 grants) ---
        if stats.totalGrants >= Self.minSampleForAgeHeuristic,
           let median = stats.medianDaysBetweenUses {
            if median > 45 {
                let suggested = min(180.0, median * 3.5)
                maxAgeDays = Int(suggested.rounded())
                reasons.append("Sparse usage (median \(Self.format(median)) days between uses) → increased max age to \(maxAgeDays) days.")
            } else if median < 3 {
                let suggested = max(30.0, median * 15.0)
                maxAgeDays = Int(suggested.rounded())
                reasons.append("Heavy usage (median \(Self.format(median)) days between uses) → decreased max age to \(maxAgeDays) days for tighter security hygiene.")
            }
        }

        // --- Ceiling heuristics ---
        if stats.meanUseCount > 500, stats.totalGrants < Self.minSampleForHigh {
            let suggested = max(Double(Self.defaultUseCountCeiling), stats.meanUseCount * 3.0)
            ceiling = Int(suggested.rounded())
            reasons.append("Heavy per-grant use (mean \(Self.format(stats.meanUseCount))) in a small population → raised ceiling to \(ceiling) (low-confidence note: small sample).")
        }

        if stats.totalGrants > 0 {
            let expiredCountRatio = Double(stats.expiredByUseCount) / Double(stats.totalGrants)
            if expiredCountRatio > 0.25 {
                let reduced = Int((Double(ceiling) * 0.7).rounded())
                ceiling = max(500, reduced)
                reasons.append("\(Int((expiredCountRatio * 100).rounded()))% of grants expired by use count → reduced ceiling 30% (floor 500) to \(ceiling).")
            }
        }

        if reasons.isEmpty {
            reasons.append("No heuristic fired; returning defaults (\(Self.defaultMaxAgeDays) days / \(Self.defaultUseCountCeiling) uses).")
        }

        return ExpiryRecommendation(
            recommendedMaxAgeDays: maxAgeDays,
            recommendedUseCountCeiling: ceiling,
            confidence: confidence,
            rationale: reasons.joined(separator: " "),
            basedOnStatistics: stats
        )
    }

    // MARK: - Statistics helpers

    /// Median of a sample. Nil for an empty sample.
    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let n = sorted.count
        if n.isMultiple(of: 2) {
            return (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
        } else {
            return sorted[n / 2]
        }
    }

    /// Simple nearest-rank percentile. Nil for an empty sample.
    private static func percentile(_ values: [Double], percentile p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = max(1, Int((p * Double(sorted.count)).rounded(.up)))
        return sorted[min(rank - 1, sorted.count - 1)]
    }

    /// Format a double with one fractional digit for rationale prose.
    private static func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}
