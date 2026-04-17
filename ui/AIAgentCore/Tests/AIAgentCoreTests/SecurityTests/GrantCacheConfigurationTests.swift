// GrantCacheConfigurationTests.swift
// Tests for AIAgentCore/Security/GrantCacheConfiguration.swift — Phase 2 P2.6.

import XCTest
@testable import AIAgentCore

/// Thread-safe clock box for tests — `GrantCacheConfiguration`'s clock
/// closure is `@Sendable`, so we can't capture a MainActor-isolated
/// `var` directly.  Mirrors the helper used by
/// `ToolAllowlistStoreTests`.
private final class ClockBox: @unchecked Sendable {
    private var value: Date
    private let lock = NSLock()
    init(_ value: Date) { self.value = value }
    func set(_ date: Date) {
        lock.lock(); defer { lock.unlock() }
        value = date
    }
    func read() -> Date {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

@available(iOS 17.0, macOS 14.0, *)
@MainActor
final class GrantCacheConfigurationTests: XCTestCase {

    private var storage: InMemoryAppGroupStorage!
    private var clock: ClockBox!
    private var config: GrantCacheConfiguration!

    override func setUp() async throws {
        try await super.setUp()
        storage = InMemoryAppGroupStorage()
        clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        config = makeConfig(storage: storage)
    }

    override func tearDown() async throws {
        storage = nil
        clock = nil
        config = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func makeConfig(storage: AppGroupStorage) -> GrantCacheConfiguration {
        let box = clock!
        return GrantCacheConfiguration(
            storage: storage,
            clock: { box.read() }
        )
    }

    private func makeRecommendation(
        maxAgeDays: Int = 120,
        useCountCeiling: Int = 1500,
        confidence: ExpiryRecommendation.Confidence = .medium,
        rationale: String = "Test rationale."
    ) -> ExpiryRecommendation {
        let stats = GrantUsageStatistics(
            totalGrants: 50,
            activeGrants: 30,
            expiredByAge: 2,
            expiredByUseCount: 1,
            medianDaysBetweenUses: 50.0,
            p95AgeAtFirstUse: 7.0,
            meanUseCount: 12.4,
            toolDistribution: ["search_files": 40, "browse_web": 10],
            scopeDistribution: ["single": 20, "session": 20, "resource": 10]
        )
        return ExpiryRecommendation(
            recommendedMaxAgeDays: maxAgeDays,
            recommendedUseCountCeiling: useCountCeiling,
            confidence: confidence,
            rationale: rationale,
            basedOnStatistics: stats
        )
    }

    // MARK: - Defaults

    func test_default_values() {
        XCTAssertEqual(config.maxAgeDays, 90)
        XCTAssertEqual(config.useCountCeiling, 1000)
        XCTAssertNil(config.appliedAt)
        XCTAssertNil(config.appliedRecommendationSummary)
    }

    // MARK: - apply()

    func test_apply_updatesFields() {
        let rec = makeRecommendation(
            maxAgeDays: 120,
            useCountCeiling: 1500,
            rationale: "Sparse usage → extended."
        )
        config.apply(rec)

        XCTAssertEqual(config.maxAgeDays, 120)
        XCTAssertEqual(config.useCountCeiling, 1500)
        XCTAssertEqual(config.appliedRecommendationSummary, "Sparse usage → extended.")
        XCTAssertNotNil(config.appliedAt)
    }

    func test_apply_recordsTimestamp() {
        let fixed = Date(timeIntervalSince1970: 2_000_000_000)
        clock.set(fixed)
        let rec = makeRecommendation()
        config.apply(rec)
        XCTAssertEqual(config.appliedAt, fixed)
    }

    func test_apply_overwritesPrevious() {
        config.apply(makeRecommendation(maxAgeDays: 120, useCountCeiling: 1500))
        config.apply(makeRecommendation(maxAgeDays: 60, useCountCeiling: 500))

        XCTAssertEqual(config.maxAgeDays, 60)
        XCTAssertEqual(config.useCountCeiling, 500)
    }

    // MARK: - reset()

    func test_reset_restoresDefaults() {
        config.apply(makeRecommendation(maxAgeDays: 120, useCountCeiling: 1500))
        XCTAssertNotNil(config.appliedAt)

        config.reset()

        XCTAssertEqual(config.maxAgeDays, 90)
        XCTAssertEqual(config.useCountCeiling, 1000)
        XCTAssertNil(config.appliedAt)
        XCTAssertNil(config.appliedRecommendationSummary)
    }

    // MARK: - Persistence

    func test_persistence_roundTrip() {
        let fixed = Date(timeIntervalSince1970: 2_500_000_000)
        clock.set(fixed)
        let rec = makeRecommendation(
            maxAgeDays: 150,
            useCountCeiling: 2000,
            rationale: "Round-trip rationale."
        )
        config.apply(rec)

        // Fresh instance sharing the same backend — the stored
        // snapshot must drive the loaded fields.
        let reloaded = makeConfig(storage: storage)
        XCTAssertEqual(reloaded.maxAgeDays, 150)
        XCTAssertEqual(reloaded.useCountCeiling, 2000)
        XCTAssertEqual(reloaded.appliedAt, fixed)
        XCTAssertEqual(reloaded.appliedRecommendationSummary, "Round-trip rationale.")
    }

    func test_persistence_reset_isPersisted() {
        config.apply(makeRecommendation(maxAgeDays: 120, useCountCeiling: 1500))
        config.reset()

        let reloaded = makeConfig(storage: storage)
        XCTAssertEqual(reloaded.maxAgeDays, 90)
        XCTAssertEqual(reloaded.useCountCeiling, 1000)
        XCTAssertNil(reloaded.appliedAt)
        XCTAssertNil(reloaded.appliedRecommendationSummary)
    }

    func test_persistence_corruptData_fallsBackToDefaults() {
        // Inject nonsense bytes so the JSON decoder rejects them.
        storage.setData(Data([0xDE, 0xAD, 0xBE, 0xEF]), forKey: GrantCacheConfiguration.storageKey)

        let reloaded = makeConfig(storage: storage)
        XCTAssertEqual(reloaded.maxAgeDays, 90)
        XCTAssertEqual(reloaded.useCountCeiling, 1000)
        XCTAssertNil(reloaded.appliedAt)
        XCTAssertNil(reloaded.appliedRecommendationSummary)
    }

    func test_persistence_emptyStorage_fallsBackToDefaults() {
        // Fresh storage, no prior data.
        let freshStorage = InMemoryAppGroupStorage()
        let fresh = GrantCacheConfiguration(
            storage: freshStorage,
            clock: { [box = clock!] in box.read() }
        )
        XCTAssertEqual(fresh.maxAgeDays, 90)
        XCTAssertEqual(fresh.useCountCeiling, 1000)
        XCTAssertNil(fresh.appliedAt)
    }
}
