//
//  UserPhrasingLearner.swift
//  AIAgentCore — Services module (Phase 2 P2.3 — IntentDonation feedback loop)
//
//  Actor-wrapped counter that tracks how many times the user has
//  invoked each `(intent, phrasing-signature)` pair.  Powers the
//  `IntentDonor` donation gate: we only donate a phrasing once the
//  user has repeated a similar variant at least `donationThreshold`
//  times, which avoids polluting Siri's learned-shortcuts list with
//  one-off queries.
//
//  Persistence: App Group UserDefaults under
//  `learner.invocations.<intent>` → `[SignatureRecord]`.  Using the
//  existing `AppGroupBridge` infrastructure means data survives
//  extension/main-app process swaps and is wiped cleanly by
//  `IntentDonor.resetLearning()`.
//
//  Spec refs: docs/superpowers/specs/2026-04-16-siri-intents-design.md
//             §A.2 P2.3 "learn user's personal phrasings".
//

import Foundation

// MARK: - SignatureRecord

/// Persistent record kept per `(intent, signature)` pair.  Tracks the
/// count, the most recent raw query (for surfacing to the donor / UI),
/// and the timestamps so future work can age records out.
public struct SignatureRecord: Codable, Sendable, Equatable {
    public var signature: PhrasingSignature
    public var mostRecentQuery: String
    public var count: Int
    public var firstSeen: Date
    public var lastSeen: Date

    public init(
        signature: PhrasingSignature,
        mostRecentQuery: String,
        count: Int,
        firstSeen: Date,
        lastSeen: Date
    ) {
        self.signature = signature
        self.mostRecentQuery = mostRecentQuery
        self.count = count
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }
}

// MARK: - Persistence abstraction

/// Minimal key/value protocol the learner needs from its storage
/// backend.  In production we thread through ``AppGroupStorage`` from
/// `AppGroupBridge`; tests pass `InMemoryAppGroupStorage` directly.
///
/// We deliberately do *not* depend on `AppGroupBridge` itself — the
/// learner needs to be reset to an empty state without nuking the
/// progress-session data sharing the same suite.
public protocol PhrasingLearnerStorage: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func setData(_ data: Data?, forKey key: String)
    func allKeys() -> [String]
    func removeObject(forKey key: String)
}

/// Adapter so the shared ``AppGroupStorage`` conforms without having
/// to import the Progress module's wider API surface.
extension InMemoryAppGroupStorage: PhrasingLearnerStorage {}

// MARK: - Clock

/// Injectable clock so tests can pin timestamps without waiting.
public protocol PhrasingLearnerClock: Sendable {
    func now() -> Date
}

public struct SystemPhrasingLearnerClock: PhrasingLearnerClock {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: - UserPhrasingLearner

/// Actor-wrapped learner keeping per-intent frequency state.
///
/// All mutation + read methods are `async` so the storage access stays
/// serialised on the actor.  Reads are cheap — a single decode and a
/// linear scan of (usually ≤ a handful of) records.
@available(iOS 16.0, macOS 13.0, *)
public actor UserPhrasingLearner {

    // MARK: Shared instance

    /// Production singleton backed by the shared App Group store.
    ///
    /// Falls back to an in-memory store if the App Group is not
    /// available (e.g. package test host on macOS).
    public static let shared: UserPhrasingLearner = {
        let storage: PhrasingLearnerStorage
        if let defaults = UserDefaults(suiteName: AppGroupBridge.appGroupIdentifier) {
            storage = UserDefaultsPhrasingLearnerStorage(defaults: defaults)
        } else {
            storage = InMemoryAppGroupStorage()
        }
        return UserPhrasingLearner(storage: storage)
    }()

    // MARK: Configuration

    /// Key prefix for per-intent records.  Final key is
    /// `learner.invocations.<intent>`.
    public static let storageKeyPrefix: String = "learner.invocations."

    // MARK: State

    private let storage: PhrasingLearnerStorage
    private let clock: PhrasingLearnerClock
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    // MARK: Init

    public init(
        storage: PhrasingLearnerStorage,
        clock: PhrasingLearnerClock = SystemPhrasingLearnerClock()
    ) {
        self.storage = storage
        self.clock = clock
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        self.encoder = e
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        self.decoder = d
    }

    // MARK: - Public API

    /// Record a successful invocation of `intent` with the given
    /// phrasing signature and the raw `query` text.
    ///
    /// If a record with the exact same signature exists its count is
    /// incremented and its `mostRecentQuery` / `lastSeen` updated.
    /// Otherwise a new record is appended.
    public func record(intent: String, signature: PhrasingSignature, query: String) async {
        var records = loadRecords(for: intent)
        let now = clock.now()
        if let idx = records.firstIndex(where: { $0.signature == signature }) {
            records[idx].count += 1
            records[idx].mostRecentQuery = query
            records[idx].lastSeen = now
        } else {
            records.append(
                SignatureRecord(
                    signature: signature,
                    mostRecentQuery: query,
                    count: 1,
                    firstSeen: now,
                    lastSeen: now
                )
            )
        }
        saveRecords(records, for: intent)
    }

    /// Sum of invocation counts across all records whose signature is
    /// "similar enough" to `signature` under Jaccard similarity
    /// ``IntentDonor/signatureSimilarityThreshold``.
    ///
    /// Using *sum* (rather than max) matches the spec's "≥3 successful
    /// invocations … with similar parameters": three distinct but
    /// similar queries should accumulate toward the threshold.
    public func invocationCount(
        for intent: String,
        matching signature: PhrasingSignature
    ) async -> Int {
        let records = loadRecords(for: intent)
        let threshold = IntentDonor.signatureSimilarityThreshold
        return records.reduce(0) { acc, record in
            record.signature.similarity(to: signature) >= threshold
                ? acc + record.count
                : acc
        }
    }

    /// Invocation count matched under a custom similarity threshold —
    /// exposed for tests that need to pin an exact cut-off without
    /// reaching into the donor's static.
    public func invocationCount(
        for intent: String,
        matching signature: PhrasingSignature,
        similarityThreshold: Double
    ) async -> Int {
        let records = loadRecords(for: intent)
        return records.reduce(0) { acc, record in
            record.signature.similarity(to: signature) >= similarityThreshold
                ? acc + record.count
                : acc
        }
    }

    /// Top `limit` raw queries by count for `intent`.  Ties are broken
    /// by `lastSeen` descending (more recent first) so stale but equal
    /// phrasings don't leapfrog fresh ones.
    public func topPhrasings(for intent: String, limit: Int) async -> [(query: String, count: Int)] {
        guard limit > 0 else { return [] }
        let records = loadRecords(for: intent)
        let sorted = records.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.lastSeen > b.lastSeen
        }
        return sorted.prefix(limit).map { ($0.mostRecentQuery, $0.count) }
    }

    /// Remove every persisted record across all intents.  Called by
    /// ``IntentDonor/resetLearning()`` when the user disables
    /// personalization.
    public func resetAll() async {
        for key in storage.allKeys() where key.hasPrefix(Self.storageKeyPrefix) {
            storage.removeObject(forKey: key)
        }
    }

    /// Diagnostic helper: full record list for an intent.  Exposed so
    /// tests can assert on persistence without knowing the key scheme.
    public func records(for intent: String) async -> [SignatureRecord] {
        loadRecords(for: intent)
    }

    // MARK: - Persistence helpers

    private func storageKey(for intent: String) -> String {
        Self.storageKeyPrefix + intent
    }

    private func loadRecords(for intent: String) -> [SignatureRecord] {
        guard let data = storage.data(forKey: storageKey(for: intent)) else { return [] }
        return (try? decoder.decode([SignatureRecord].self, from: data)) ?? []
    }

    private func saveRecords(_ records: [SignatureRecord], for intent: String) {
        let key = storageKey(for: intent)
        if records.isEmpty {
            storage.setData(nil, forKey: key)
            return
        }
        guard let data = try? encoder.encode(records) else { return }
        storage.setData(data, forKey: key)
    }
}

// MARK: - UserDefaults-backed storage

/// Thin adapter wrapping `UserDefaults` so it fits the narrower
/// ``PhrasingLearnerStorage`` surface without widening
/// `AppGroupStorage` itself.
public final class UserDefaultsPhrasingLearnerStorage: PhrasingLearnerStorage, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    public func setData(_ data: Data?, forKey key: String) {
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    public func allKeys() -> [String] {
        Array(defaults.dictionaryRepresentation().keys)
    }

    public func removeObject(forKey key: String) {
        defaults.removeObject(forKey: key)
    }
}
