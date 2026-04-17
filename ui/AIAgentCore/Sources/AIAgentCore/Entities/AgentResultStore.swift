//
//  AgentResultStore.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  App Group-backed cache of recently-materialized agent-result
//  entities.  Consumed by the four `EntityQuery` conformances
//  (`SearchResultQuery`, `DocumentQuery`, `NoteQuery`,
//  `WebResultQuery`) so Siri can resolve references like
//  "show the third one" after an agent invocation has returned.
//
//  Concurrency model
//  -----------------
//  * Mutations — ``ingest(_:)``, ``purge(olderThan:)`` — flow through
//    the actor so writers cannot race.
//  * Reads — ``lookup(id:)``, ``recent(ofType:limit:)`` — are
//    `nonisolated` because App Intents' `EntityQuery` hooks can be
//    invoked on arbitrary threads and a synchronous return path is
//    friendlier to the Siri overlay timing budget.  Cross-process
//    consistency is provided by an `NSLock`-guarded in-memory cache
//    that is hydrated lazily from App Group `UserDefaults`.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §A.2 P2.2 and the `siri_integration_phase2.md` memory note on
//  materialising entities from `ProgressStore.session.toolResults`.
//

import Foundation

// MARK: - Key prefixes

/// Persistence key prefixes — one per entity type.  We key by
/// `<type-prefix>.<uuid>` so a single `UserDefaults` scan can recover
/// every entity of a given type in O(N_total) without decoding rows
/// of unrelated types.
@available(iOS 16.0, macOS 13.0, *)
fileprivate enum EntityKeyPrefix {
    static let search   = "entity.search."
    static let document = "entity.document."
    static let note     = "entity.note."
    static let webHit   = "entity.web."

    /// Prefix for a given Swift entity type.  Returns `nil` if the
    /// type is not one of the four concrete entities.
    static func prefix<E: AgentResultEntity>(for type: E.Type) -> String? {
        switch ObjectIdentifier(type) {
        case ObjectIdentifier(SearchResultEntity.self): return search
        case ObjectIdentifier(DocumentEntity.self):     return document
        case ObjectIdentifier(NoteEntity.self):         return note
        case ObjectIdentifier(WebResultEntity.self):    return webHit
        default:                                         return nil
        }
    }

    /// Prefix for a concrete (already-erased) entity value.
    static func prefix(for entity: any AgentResultEntity) -> String {
        switch entity {
        case is SearchResultEntity: return search
        case is DocumentEntity:     return document
        case is NoteEntity:         return note
        case is WebResultEntity:    return webHit
        default:                    return "entity.unknown."
        }
    }
}

// MARK: - AgentResultStore

/// Actor-backed App Group-persisted cache of recently-materialized
/// entities.  Writes are serialised through the actor; reads bypass
/// actor isolation via an internal lock so `EntityQuery` resolvers can
/// return synchronously.
@available(iOS 16.0, macOS 13.0, *)
public actor AgentResultStore {

    // MARK: Shared instance

    /// Process-wide store backed by the shared App Group bridge.
    public static let shared: AgentResultStore = AgentResultStore()

    // MARK: Dependencies

    private let storage: AppGroupStorage
    /// Read-side in-memory mirror.  `nonisolated` read methods touch
    /// this directly (under `cacheLock`) so we do not need to hop onto
    /// the actor for every Siri pronoun resolution.
    private let cache: CacheBox

    // MARK: Init

    /// Designated initialiser.
    ///
    /// - Parameter storage: Backing key/value store.  Defaults to the
    ///   App Group suite if available, in-memory otherwise — matching
    ///   the fallback behaviour of ``AppGroupBridge``.
    public init(storage: AppGroupStorage? = nil) {
        let resolved: AppGroupStorage = {
            if let storage { return storage }
            if let defaults = UserDefaults(suiteName: AppGroupBridge.appGroupIdentifier) {
                return defaults
            }
            return InMemoryAppGroupStorage()
        }()
        self.storage = resolved
        self.cache = CacheBox()
        self.cache.hydrate(from: resolved)
    }

    // MARK: Writes

    /// Insert a batch of entities from a session's tool results.
    ///
    /// Existing entries with the same ID are overwritten so repeated
    /// materialisation of the same underlying tool record is
    /// idempotent.
    public func ingest(_ entities: [any AgentResultEntity]) async {
        for entity in entities {
            persist(entity)
        }
    }

    /// Remove every entity whose `capturedAt` is older than `age`
    /// relative to `now`.  Default age is 7 days.
    ///
    /// - Parameters:
    ///   - age: Retention window in seconds.
    ///   - now: Injection point for deterministic tests.
    public func purge(olderThan age: TimeInterval = 7 * 24 * 60 * 60, now: Date = Date()) async {
        let cutoff = now.addingTimeInterval(-age)
        let keysAndDates = cache.snapshotKeysWithCapturedAt()
        for (key, capturedAt) in keysAndDates where capturedAt < cutoff {
            storage.removeObject(forKey: key)
            cache.removeRaw(key: key)
        }
    }

    // MARK: Reads — nonisolated

    /// Look up an entity by its UUID across every registered type.
    /// Returns `nil` if no record exists or the persisted blob cannot
    /// be decoded under any known schema.
    public nonisolated func lookup(id: UUID) -> (any AgentResultEntity)? {
        cache.lookup(id: id)
    }

    /// Recent entities of a specific type, newest first, bounded by
    /// `limit`.
    ///
    /// - Parameters:
    ///   - type: Concrete entity type to filter on.
    ///   - limit: Maximum number of results.
    public nonisolated func recent<E: AgentResultEntity>(ofType type: E.Type, limit: Int) -> [E] {
        cache.recent(ofType: type, limit: limit)
    }

    // MARK: Private — persistence

    private func persist(_ entity: any AgentResultEntity) {
        let key = Self.storageKey(for: entity)
        guard let data = Self.encode(entity) else { return }
        storage.setData(data, forKey: key)
        cache.insert(entity, rawKey: key)
    }

    private static func storageKey(for entity: any AgentResultEntity) -> String {
        EntityKeyPrefix.prefix(for: entity) + entity.id.uuidString
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    fileprivate static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static func encode(_ entity: any AgentResultEntity) -> Data? {
        switch entity {
        case let e as SearchResultEntity: return try? encoder.encode(e)
        case let e as DocumentEntity:     return try? encoder.encode(e)
        case let e as NoteEntity:         return try? encoder.encode(e)
        case let e as WebResultEntity:    return try? encoder.encode(e)
        default:                           return nil
        }
    }

    fileprivate static func decode(key: String, data: Data) -> (any AgentResultEntity)? {
        if key.hasPrefix(EntityKeyPrefix.search) {
            return try? decoder.decode(SearchResultEntity.self, from: data)
        }
        if key.hasPrefix(EntityKeyPrefix.document) {
            return try? decoder.decode(DocumentEntity.self, from: data)
        }
        if key.hasPrefix(EntityKeyPrefix.note) {
            return try? decoder.decode(NoteEntity.self, from: data)
        }
        if key.hasPrefix(EntityKeyPrefix.webHit) {
            return try? decoder.decode(WebResultEntity.self, from: data)
        }
        return nil
    }
}

// MARK: - CacheBox

/// Lock-guarded in-memory projection of the persisted store.
///
/// Held by the actor but deliberately reference-typed so the
/// `nonisolated` read methods on ``AgentResultStore`` can touch it
/// directly without capturing actor state.
@available(iOS 16.0, macOS 13.0, *)
final class CacheBox: @unchecked Sendable {

    private let lock = NSLock()
    /// All entities indexed by UUID — shared across types.
    private var byID: [UUID: any AgentResultEntity] = [:]
    /// Raw storage key → UUID mapping used by purge.
    private var rawKeyToID: [String: UUID] = [:]

    // MARK: Hydration

    func hydrate(from storage: AppGroupStorage) {
        lock.lock(); defer { lock.unlock() }
        byID.removeAll(keepingCapacity: true)
        rawKeyToID.removeAll(keepingCapacity: true)
        for key in storage.allKeys() {
            guard key.hasPrefix("entity.") else { continue }
            guard let data = storage.data(forKey: key) else { continue }
            guard let entity = AgentResultStore.decode(key: key, data: data) else { continue }
            byID[entity.id] = entity
            rawKeyToID[key] = entity.id
        }
    }

    // MARK: Mutation (called by actor)

    func insert(_ entity: any AgentResultEntity, rawKey: String) {
        lock.lock(); defer { lock.unlock() }
        byID[entity.id] = entity
        rawKeyToID[rawKey] = entity.id
    }

    func removeRaw(key: String) {
        lock.lock(); defer { lock.unlock() }
        if let id = rawKeyToID.removeValue(forKey: key) {
            byID.removeValue(forKey: id)
        }
    }

    func snapshotKeysWithCapturedAt() -> [(String, Date)] {
        lock.lock(); defer { lock.unlock() }
        return rawKeyToID.compactMap { key, id -> (String, Date)? in
            guard let entity = byID[id] else { return nil }
            return (key, entity.capturedAt)
        }
    }

    // MARK: Reads

    func lookup(id: UUID) -> (any AgentResultEntity)? {
        lock.lock(); defer { lock.unlock() }
        return byID[id]
    }

    func recent<E: AgentResultEntity>(ofType type: E.Type, limit: Int) -> [E] {
        guard limit > 0 else { return [] }
        lock.lock(); defer { lock.unlock() }
        let filtered = byID.values.compactMap { $0 as? E }
        let sorted = filtered.sorted { $0.capturedAt > $1.capturedAt }
        return Array(sorted.prefix(limit))
    }
}
