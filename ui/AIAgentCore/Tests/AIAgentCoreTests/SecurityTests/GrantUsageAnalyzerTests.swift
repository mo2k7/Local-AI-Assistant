// GrantUsageAnalyzerTests.swift
// Tests for AIAgentCore/Security/GrantUsageAnalyzer.swift
// Phase 2 P2.6 — grant cache auto-tune analyzer.

import XCTest
@testable import AIAgentCore

final class GrantUsageAnalyzerTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let analyzer = GrantUsageAnalyzer()

    // MARK: - Helpers

    /// Build a `PermissionReason` that satisfies the 20–500 / 10–300 /
    /// 3–40 character validators without introducing test-time randomness.
    private func makeReason(
        tool: String = "read_document",
        resource: ResourceIdentifier = .folder("/Users/me/Documents"),
        scope: GrantScope = .remember,
        tier: SecurityTier = .t2,
        sessionID: UUID = UUID()
    ) -> PermissionReason {
        // swiftlint:disable:next force_try
        return try! PermissionReason(
            tool: tool,
            action: "Read",
            resource: resource,
            purpose: String(repeating: "p", count: 40),
            consequence: String(repeating: "c", count: 20),
            scope: scope,
            tier: tier,
            sessionID: sessionID
        )
    }

    /// Factory for grants with deterministic age/useCount/lastUsed shapes.
    ///
    /// - Parameters:
    ///   - age: Days since creation (relative to `now`).
    ///   - useCount: Number of times the grant has satisfied a tool call.
    ///   - lastUsedDaysAgo: `nil` means never used; otherwise days since
    ///     `lastUsed` relative to `now`.
    ///   - tool: Tool name to embed in the grant's `reason.tool`.
    ///   - scope: Persisted scope (note: T3/T4 are downgraded to `.single`).
    private func makeGrant(
        age: Double,
        useCount: Int,
        lastUsedDaysAgo: Double? = nil,
        tool: String = "read_document",
        scope: GrantScope = .remember,
        tier: SecurityTier = .t2
    ) -> Grant {
        let createdAt = now.addingTimeInterval(-age * 86_400)
        let lastUsed: Date? = lastUsedDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
        let reason = makeReason(tool: tool, scope: scope, tier: tier)
        return Grant(
            id: UUID(),
            reason: reason,
            scope: reason.scope,
            source: .userConfirmed,
            createdAt: createdAt,
            lastUsed: lastUsed,
            useCount: useCount,
            policyVersion: "1"
        )
    }

    // MARK: - analyze

    func test_analyze_emptyInput_zeroStats() {
        let stats = analyzer.analyze(grants: [], now: now)
        XCTAssertEqual(stats, .empty)
        XCTAssertEqual(stats.totalGrants, 0)
        XCTAssertNil(stats.medianDaysBetweenUses)
        XCTAssertNil(stats.p95AgeAtFirstUse)
        XCTAssertEqual(stats.meanUseCount, 0)
    }

    func test_analyze_computesMedianBetweenUses() {
        // Build grants with known spans and useCount ≥ 2 so each one
        // contributes a per-grant days-between-uses value.
        //
        // days = (lastUsed - createdAt) / 86400 / (useCount - 1)
        //
        // Grant A: createdAt = now-10d, lastUsed = now-0d, useCount = 2 → 10 days
        // Grant B: createdAt = now-20d, lastUsed = now-0d, useCount = 2 → 20 days
        // Grant C: createdAt = now-30d, lastUsed = now-0d, useCount = 2 → 30 days
        // Median of {10, 20, 30} = 20.
        let grants: [Grant] = [
            makeGrant(age: 10, useCount: 2, lastUsedDaysAgo: 0),
            makeGrant(age: 20, useCount: 2, lastUsedDaysAgo: 0),
            makeGrant(age: 30, useCount: 2, lastUsedDaysAgo: 0),
        ]
        let stats = analyzer.analyze(grants: grants, now: now)
        XCTAssertEqual(stats.medianDaysBetweenUses ?? -1, 20.0, accuracy: 0.01)
        XCTAssertEqual(stats.totalGrants, 3)
        // All three were used within the last 30 days → active.
        XCTAssertEqual(stats.activeGrants, 3)
    }

    func test_analyze_toolDistribution() {
        let grants: [Grant] = [
            makeGrant(age: 1, useCount: 1, lastUsedDaysAgo: 0, tool: "search_files"),
            makeGrant(age: 1, useCount: 1, lastUsedDaysAgo: 0, tool: "search_files"),
            makeGrant(age: 1, useCount: 1, lastUsedDaysAgo: 0, tool: "search_files"),
            makeGrant(age: 1, useCount: 1, lastUsedDaysAgo: 0, tool: "apply_ops"),
        ]
        let stats = analyzer.analyze(grants: grants, now: now)
        XCTAssertEqual(stats.toolDistribution["search_files"], 3)
        XCTAssertEqual(stats.toolDistribution["apply_ops"], 1)
        XCTAssertEqual(stats.toolDistribution.values.reduce(0, +), 4)
    }

    func test_analyze_expiredByAge_and_useCount() {
        // One grant old enough to be age-expired (>90 days).
        // One grant with useCount > ceiling (use-count expired).
        // One grant that satisfies neither.
        let grants: [Grant] = [
            makeGrant(age: 120, useCount: 1, lastUsedDaysAgo: 100),
            makeGrant(age: 1, useCount: Grant.useCountCeiling + 5, lastUsedDaysAgo: 0),
            makeGrant(age: 5, useCount: 3, lastUsedDaysAgo: 1),
        ]
        let stats = analyzer.analyze(grants: grants, now: now)
        XCTAssertEqual(stats.expiredByAge, 1)
        XCTAssertEqual(stats.expiredByUseCount, 1)
        XCTAssertEqual(stats.totalGrants, 3)
    }

    func test_analyze_scopeDistribution() {
        let grants: [Grant] = [
            makeGrant(age: 1, useCount: 0, scope: .remember, tier: .t2),
            makeGrant(age: 1, useCount: 0, scope: .remember, tier: .t2),
            makeGrant(age: 1, useCount: 0, scope: .session, tier: .t2),
        ]
        let stats = analyzer.analyze(grants: grants, now: now)
        XCTAssertEqual(stats.scopeDistribution["remember"], 2)
        XCTAssertEqual(stats.scopeDistribution["session"], 1)
    }

    // MARK: - recommend — confidence buckets

    func test_recommend_fewerThan20Grants_lowConfidence() {
        let grants = (0..<10).map { _ in
            makeGrant(age: 5, useCount: 1, lastUsedDaysAgo: 0)
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertEqual(rec.confidence, .low)
        XCTAssertEqual(rec.recommendedMaxAgeDays, GrantUsageAnalyzer.defaultMaxAgeDays)
        XCTAssertEqual(rec.recommendedUseCountCeiling, GrantUsageAnalyzer.defaultUseCountCeiling)
        XCTAssertFalse(rec.rationale.isEmpty)
        XCTAssertTrue(rec.rationale.lowercased().contains("insufficient"))
    }

    func test_recommend_defaultStats_returnsDefaults() {
        // 25 grants → medium confidence but below the 50-grant bar for age
        // heuristics AND below the heavy-use mean cutoff AND no count-expirations.
        let grants = (0..<25).map { _ in
            makeGrant(age: 5, useCount: 1, lastUsedDaysAgo: 0)
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertEqual(rec.confidence, .medium)
        XCTAssertEqual(rec.recommendedMaxAgeDays, GrantUsageAnalyzer.defaultMaxAgeDays)
        XCTAssertEqual(rec.recommendedUseCountCeiling, GrantUsageAnalyzer.defaultUseCountCeiling)
        XCTAssertFalse(rec.rationale.isEmpty)
    }

    // MARK: - recommend — heuristics

    func test_recommend_sparseUsage_increasesMaxAge() {
        // 60 grants, each with useCount=2, span = 60 days → median = 60 (> 45).
        // Expected: min(180, 60*3.5) = min(180, 210) = 180 days.
        let grants = (0..<60).map { _ in
            makeGrant(age: 60, useCount: 2, lastUsedDaysAgo: 0)
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertEqual(rec.recommendedMaxAgeDays, 180)
        XCTAssertTrue(rec.rationale.lowercased().contains("sparse"))
        XCTAssertNotEqual(rec.confidence, .low)
    }

    func test_recommend_heavyUsage_decreasesMaxAge() {
        // 60 grants, each with useCount=2, span = 1 day → median = 1 (< 3).
        // Expected: max(30, 1*15) = 30 days.
        let grants = (0..<60).map { _ in
            makeGrant(age: 1, useCount: 2, lastUsedDaysAgo: 0)
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertEqual(rec.recommendedMaxAgeDays, 30)
        XCTAssertTrue(rec.rationale.lowercased().contains("heavy"))
    }

    func test_recommend_heavyCountUsers_increasesCeiling() {
        // 30 grants, each useCount=600, age=5d → mean=600, totalGrants<100.
        // Expected ceiling: max(1000, 600*3) = 1800.
        let grants = (0..<30).map { _ in
            makeGrant(age: 5, useCount: 600, lastUsedDaysAgo: 1)
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertEqual(rec.recommendedUseCountCeiling, 1800)
        XCTAssertTrue(rec.rationale.lowercased().contains("heavy per-grant use"))
    }

    func test_recommend_manyCountExpirations_decreasesCeiling() {
        // 100 grants: 30 expired-by-count (>1000), 70 low-use (useCount=5).
        // meanUseCount = (30*1500 + 70*5)/100 = (45_000 + 350)/100 = 453.5 → NOT > 500,
        // so the heavy-use ceiling branch does not fire.
        // expiredByUseCount/total = 30/100 = 0.3 > 0.25 → reduce ceiling 30% → 700.
        var grants: [Grant] = []
        for _ in 0..<30 {
            grants.append(makeGrant(age: 5, useCount: Grant.useCountCeiling + 500, lastUsedDaysAgo: 1))
        }
        for _ in 0..<70 {
            grants.append(makeGrant(age: 5, useCount: 5, lastUsedDaysAgo: 1))
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertEqual(rec.recommendedUseCountCeiling, 700)
        XCTAssertTrue(rec.rationale.lowercased().contains("expired by use count"))
    }

    func test_recommend_countExpirationsFloor500_notBelow() {
        // Same pattern but tuned so 30% reduction would drop below 500 — the
        // floor must clamp to 500.
        // Start from default 1000 → 1000 * 0.7 = 700 (above floor).
        // To actually hit the floor the prior ceiling would need to be < 714.
        // We simulate by stacking: first raise ceiling via heavy use so the
        // 30% reduction lands just above 500 and confirm the floor never
        // produces a value below 500. This is an invariant check.
        let grants = (0..<60).map { _ in
            makeGrant(age: 5, useCount: Grant.useCountCeiling + 10, lastUsedDaysAgo: 1)
        }
        let rec = analyzer.recommend(grants: grants, now: now)
        XCTAssertGreaterThanOrEqual(rec.recommendedUseCountCeiling, 500)
    }

    // MARK: - rationale & Codable

    func test_rationale_alwaysNonEmpty() {
        // Cover every path: empty, small, medium-default, sparse, heavy, mixed.
        let corpora: [[Grant]] = [
            [],
            (0..<5).map { _ in makeGrant(age: 1, useCount: 1, lastUsedDaysAgo: 0) },
            (0..<25).map { _ in makeGrant(age: 1, useCount: 1, lastUsedDaysAgo: 0) },
            (0..<60).map { _ in makeGrant(age: 60, useCount: 2, lastUsedDaysAgo: 0) },
            (0..<60).map { _ in makeGrant(age: 1, useCount: 2, lastUsedDaysAgo: 0) },
            (0..<30).map { _ in makeGrant(age: 5, useCount: 600, lastUsedDaysAgo: 0) },
        ]
        for grants in corpora {
            let rec = analyzer.recommend(grants: grants, now: now)
            XCTAssertFalse(rec.rationale.isEmpty, "rationale empty for sample of \(grants.count)")
        }
    }

    func test_codableRoundTrip_ExpiryRecommendation() throws {
        let grants = (0..<25).map { _ in
            makeGrant(age: 5, useCount: 1, lastUsedDaysAgo: 0)
        }
        let original = analyzer.recommend(grants: grants, now: now)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try encoder.encode(original)
        let round = try decoder.decode(ExpiryRecommendation.self, from: data)
        XCTAssertEqual(round, original)
        XCTAssertEqual(round.basedOnStatistics, original.basedOnStatistics)
    }
}
