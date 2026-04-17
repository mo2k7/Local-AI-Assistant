//
//  GrantCacheConfiguration.swift
//  AIAgentCore — Phase 2 P2.6 admin-surface companion.
//
//  Persistent, Observable store for the tunable `Grant` expiry defaults
//  surfaced by `GrantUsageAnalyzer.recommend(grants:)`.  The analyzer
//  itself is pure analytics (see `GrantUsageAnalyzer.swift`); this
//  object is the mutable side — a SwiftUI `@Observable` config the
//  admin UI writes to when the user taps "Apply recommendation".
//
//  ### Scope
//
//  The `GrantStore` currently uses hard-coded constants
//  (`Grant.maxAge` = 90 days, `Grant.useCountCeiling` = 1000).  This
//  config object holds the user-tunable version of those defaults so
//  the admin surface has somewhere to land the recommendation; a
//  follow-up refactor (out-of-scope for this task) will have
//  `GrantStore` read its expiry thresholds from here instead of from
//  the compile-time constants.  Until then the config acts as an
//  applied-recommendation record: the user sees what recommendation
//  was applied and when, and can reset to defaults at any time.
//
//  ### Persistence
//
//  The configuration is persisted to an ``AppGroupStorage`` under
//  ``storageKey``.  In production the shared App Group defaults suite
//  is used (same backend as `ToolAllowlistStore`); tests inject
//  ``InMemoryAppGroupStorage`` for determinism.
//

import Foundation
#if canImport(Observation)
import Observation
#endif

/// Observable, App Group-persisted owner of the tunable grant-cache
/// expiry defaults.
///
/// `@MainActor` + `@Observable` so the admin SwiftUI surface can bind
/// directly to the exposed fields.  All mutations funnel through
/// ``apply(_:)`` or ``reset()`` so persistence and observer fan-out
/// stay centralised.
@available(iOS 17.0, macOS 14.0, *)
@Observable
@MainActor
public final class GrantCacheConfiguration {

    // MARK: - Constants

    /// App Group UserDefaults key storing the JSON-encoded config
    /// snapshot.
    public static let storageKey = "security.grantCache.config"

    /// Shipping default for `maxAgeDays` — mirrors
    /// `GrantUsageAnalyzer.defaultMaxAgeDays`.
    public static let defaultMaxAgeDays: Int = 90

    /// Shipping default for `useCountCeiling` — mirrors
    /// `GrantUsageAnalyzer.defaultUseCountCeiling`.
    public static let defaultUseCountCeiling: Int = 1000

    // MARK: - Shared instance

    /// Canonical configuration used by the admin UI + future
    /// `GrantStore` consumers.  Tests should construct their own
    /// instance with an injected backend.
    public static let shared: GrantCacheConfiguration = {
        GrantCacheConfiguration(
            storage: AppGroupBridge.shared.storageForAllowlist()
        )
    }()

    // MARK: - State

    /// Currently effective max-age (in days) before a grant expires.
    public private(set) var maxAgeDays: Int = GrantCacheConfiguration.defaultMaxAgeDays

    /// Currently effective use-count ceiling.
    public private(set) var useCountCeiling: Int = GrantCacheConfiguration.defaultUseCountCeiling

    /// Wall-clock timestamp of the most recent ``apply(_:)`` call.
    /// `nil` when the current configuration is the shipping default.
    public private(set) var appliedAt: Date?

    /// The `rationale` string of the most recently applied
    /// recommendation.  Displayed in the admin UI's "Last applied"
    /// row so the user remembers why they changed the defaults.
    public private(set) var appliedRecommendationSummary: String?

    // MARK: - Dependencies

    private let storage: AppGroupStorage
    private let clock: @Sendable () -> Date
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: - Init

    /// Designated initializer.
    ///
    /// - Parameters:
    ///   - storage: Backend used for cross-process persistence.  Pass
    ///     ``InMemoryAppGroupStorage`` in tests.
    ///   - clock: Closure used to stamp ``appliedAt``.  Tests inject a
    ///     fixed clock for determinism.
    public init(
        storage: AppGroupStorage,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.clock = clock
        load()
    }

    // MARK: - Mutations

    /// Apply an ``ExpiryRecommendation`` from
    /// ``GrantUsageAnalyzer/recommend(grants:now:)``.
    ///
    /// Copies the recommended thresholds into the live config,
    /// stamps ``appliedAt`` to "now" (per the injected clock), and
    /// persists the snapshot.
    public func apply(_ recommendation: ExpiryRecommendation) {
        self.maxAgeDays = recommendation.recommendedMaxAgeDays
        self.useCountCeiling = recommendation.recommendedUseCountCeiling
        self.appliedAt = clock()
        self.appliedRecommendationSummary = recommendation.rationale
        persist()
    }

    /// Restore the shipping defaults (90 days / 1000 uses).
    ///
    /// Clears ``appliedAt`` and ``appliedRecommendationSummary`` so
    /// the admin UI shows "Last applied: never" again.
    public func reset() {
        self.maxAgeDays = Self.defaultMaxAgeDays
        self.useCountCeiling = Self.defaultUseCountCeiling
        self.appliedAt = nil
        self.appliedRecommendationSummary = nil
        persist()
    }

    // MARK: - Persistence

    /// On-disk wire format.  Flat struct so adding fields later is a
    /// backwards-compatible change (missing fields decode to `nil`).
    private struct Snapshot: Codable {
        let maxAgeDays: Int
        let useCountCeiling: Int
        let appliedAt: Date?
        let appliedRecommendationSummary: String?
    }

    private func persist() {
        let snap = Snapshot(
            maxAgeDays: maxAgeDays,
            useCountCeiling: useCountCeiling,
            appliedAt: appliedAt,
            appliedRecommendationSummary: appliedRecommendationSummary
        )
        do {
            let data = try encoder.encode(snap)
            storage.setData(data, forKey: Self.storageKey)
        } catch {
            // Intentional silence — the in-memory copy remains the
            // source of truth for the current process.  A logger
            // could leak PII via rationale strings depending on
            // downstream filters.
        }
    }

    private func load() {
        guard
            let data = storage.data(forKey: Self.storageKey),
            let snap = try? decoder.decode(Snapshot.self, from: data)
        else {
            // No data OR corrupt data — fall back to defaults silently.
            // `maxAgeDays` / `useCountCeiling` already hold defaults
            // via the property initializers; leave `appliedAt`
            // unchanged at `nil`.
            return
        }
        self.maxAgeDays = snap.maxAgeDays
        self.useCountCeiling = snap.useCountCeiling
        self.appliedAt = snap.appliedAt
        self.appliedRecommendationSummary = snap.appliedRecommendationSummary
    }
}
