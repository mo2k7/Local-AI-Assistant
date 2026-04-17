// GrantStore.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §5.7, §7.6, §6.6.

import Foundation

// MARK: - KeychainBackend protocol

/// Storage backend for persistent `.remember` / `.resource` grants. Extracted as
/// a protocol so unit tests can inject an in-memory mock; production code wires
/// in `RealKeychainBackend` which in turn calls the main app's
/// `IOSKeychainService` (completed in a later wave — see `RealKeychainBackend`
/// below for the contract).
public protocol KeychainBackend: Sendable {
    /// Persist `data` under `key`. Overwrites an existing value.
    func save(_ data: Data, forKey key: String) throws
    /// Load the value previously saved under `key`, or `nil` if absent.
    func load(forKey key: String) throws -> Data?
    /// Remove the value previously saved under `key`. No-op if absent.
    func delete(forKey key: String) throws
    /// Enumerate all keys under a given prefix. Used by `GrantStore` to iterate
    /// persistent grants without holding its own index.
    func allKeys(withPrefix prefix: String) throws -> [String]
}

/// In-memory mock `KeychainBackend` for tests. Thread-safe via an internal lock.
public final class KeychainBackendMock: KeychainBackend, @unchecked Sendable {
    private var storage: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func save(_ data: Data, forKey key: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[key] = data
    }

    public func load(forKey key: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    public func delete(forKey key: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    public func allKeys(withPrefix prefix: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        return storage.keys.filter { $0.hasPrefix(prefix) }
    }

    /// Reset — for isolated tests.
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll()
    }
}

/// Stub implementation that documents the contract the real Keychain impl
/// must satisfy. A later wave will replace this with a wrapper around
/// `IOSKeychainService` that uses `SecItemAdd` / `SecItemCopyMatching` /
/// `SecItemDelete` against `kSecClassGenericPassword` items under an
/// attribute service of `"com.aiagent.grants"`.
///
/// NOTE: kept non-functional (throws on every call) so production code cannot
/// accidentally rely on an untested placeholder.
public final class RealKeychainBackend: KeychainBackend, @unchecked Sendable {
    public init() {}

    public enum UnimplementedError: Error {
        case pendingIntegration
    }

    public func save(_ data: Data, forKey key: String) throws {
        // NOTE: Real impl performs SecItemAdd / SecItemUpdate against
        // kSecClassGenericPassword with kSecAttrService="com.aiagent.grants"
        // and kSecAttrAccount=key. Completed in later wave once
        // IOSKeychainService is wired in.
        throw UnimplementedError.pendingIntegration
    }

    public func load(forKey key: String) throws -> Data? {
        throw UnimplementedError.pendingIntegration
    }

    public func delete(forKey key: String) throws {
        throw UnimplementedError.pendingIntegration
    }

    public func allKeys(withPrefix prefix: String) throws -> [String] {
        throw UnimplementedError.pendingIntegration
    }
}

// MARK: - UserDefaultsBackend

/// Minimal interface the `GrantStore` needs from a UserDefaults-like object.
/// Protocol-injected so tests can sandbox persistence.
public protocol UserDefaultsBackend: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    func removeObject(forKey key: String)
    func dictionaryRepresentation() -> [String: Any]
}

/// Thin adapter over `UserDefaults`.
public final class RealUserDefaultsBackend: UserDefaultsBackend, @unchecked Sendable {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    public func set(_ data: Data?, forKey key: String) { defaults.set(data, forKey: key) }
    public func removeObject(forKey key: String) { defaults.removeObject(forKey: key) }
    public func dictionaryRepresentation() -> [String: Any] { defaults.dictionaryRepresentation() }
}

/// In-memory UserDefaults mock for tests.
public final class UserDefaultsBackendMock: UserDefaultsBackend, @unchecked Sendable {
    private var storage: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func data(forKey key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }
    public func set(_ data: Data?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        if let data { storage[key] = data } else { storage.removeValue(forKey: key) }
    }
    public func removeObject(forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }
    public func dictionaryRepresentation() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return storage.reduce(into: [String: Any]()) { $0[$1.key] = $1.value }
    }
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll()
    }
}

// MARK: - GrantStore

/// Persistent grant storage. Backed by two underlying stores per spec §5.7:
///
/// - `.single` / `.session` grants → `UserDefaultsBackend` (App Group
///   UserDefaults in production; cleared on app uninstall — no encryption
///   needed since they expire with the session).
/// - `.remember` / `.resource` grants → `KeychainBackend` (persistent,
///   encrypted at rest).
///
/// Both processes (main app + Siri intent extension) read from the same
/// underlying stores, so grants created in the extension are visible to the
/// main app when a handoff occurs.
///
/// `GrantStore` is a `final class` so instances can be shared via
/// dependency injection (`GrantStore.shared` is the canonical singleton for
/// production wiring; tests construct their own instance with mocks).
public final class GrantStore: @unchecked Sendable {
    /// Default keyspace prefixes. Keys are flat — we do not maintain a
    /// separate index, instead we scan keys on each listing call. This is
    /// fine given real-world grant counts (low tens) and keeps the store
    /// resilient against partial writes or out-of-band mutations (e.g. the
    /// user revoking a grant from the main app while the extension is
    /// suspended).
    enum Keyspace {
        static let userDefaultsPrefix = "com.aiagent.grant.session."
        static let keychainPrefix = "com.aiagent.grant.persistent."
    }

    private let userDefaults: UserDefaultsBackend
    private let keychain: KeychainBackend
    private let clock: @Sendable () -> Date
    private let lock = NSLock()

    /// Canonical production instance. Uses the App Group UserDefaults
    /// (resolved by `AppGroupIdentifier.defaults` when the AppGroup module is
    /// wired in; falls back to `.standard` otherwise) and the stub
    /// `RealKeychainBackend`.
    public static let shared: GrantStore = {
        // NOTE: AppGroup resolution is implemented in a sibling module
        // (`AIAgentCore/AppGroup/`). Until that is wired in, `.standard`
        // is used — this is still correct for main-app-only testing; the
        // intent extension will receive a properly configured store via
        // dependency injection.
        GrantStore(
            userDefaults: RealUserDefaultsBackend(defaults: .standard),
            keychain: RealKeychainBackend()
        )
    }()

    /// Designated initializer. Tests pass in mocks for both backends and
    /// optionally a fake clock.
    public init(
        userDefaults: UserDefaultsBackend,
        keychain: KeychainBackend,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.userDefaults = userDefaults
        self.keychain = keychain
        self.clock = clock
    }

    // MARK: - Coding

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func encode(_ grant: Grant) throws -> Data {
        try Self.encoder.encode(grant)
    }

    private func decode(_ data: Data) -> Grant? {
        try? Self.decoder.decode(Grant.self, from: data)
    }

    // MARK: - Scope routing

    /// Returns `true` if the given scope should be stored in the Keychain
    /// (persistent) rather than UserDefaults (session-lifetime).
    private func isPersistent(scope: GrantScope) -> Bool {
        switch scope {
        case .remember, .resource: return true
        case .single, .session: return false
        }
    }

    private func key(for grant: Grant) -> String {
        isPersistent(scope: grant.scope)
            ? Keyspace.keychainPrefix + grant.id.uuidString
            : Keyspace.userDefaultsPrefix + grant.id.uuidString
    }

    // MARK: - Creation

    /// Create and persist a grant from the given attestation. The scope is
    /// written verbatim — callers should have already applied
    /// `GrantScope.enforcedScope(requested:tier:)` before reaching here.
    @discardableResult
    public func createGrant(
        reason: PermissionReason,
        source: GrantSource,
        planID: UUID? = nil,
        policyVersion: String = "1"
    ) -> Grant {
        let sessionBinding: UUID? = (reason.scope == .session) ? reason.sessionID : nil
        let grant = Grant(
            id: UUID(),
            reason: reason,
            scope: reason.scope,
            source: source,
            createdAt: clock(),
            lastUsed: nil,
            useCount: 0,
            policyVersion: policyVersion,
            planID: planID,
            sessionID: sessionBinding
        )
        persist(grant)
        return grant
    }

    /// Create a grant using an explicit scope (useful when the grant is
    /// issued from a path that doesn't round-trip through
    /// `PermissionReason.init` — e.g. the onboarding pre-grant flow).
    @discardableResult
    public func createGrant(
        reason: PermissionReason,
        scope: GrantScope,
        source: GrantSource,
        planID: UUID? = nil,
        policyVersion: String = "1"
    ) -> Grant {
        let enforcedScope = GrantScope.enforcedScope(requested: scope, tier: reason.tier)
        let sessionBinding: UUID? = (enforcedScope == .session) ? reason.sessionID : nil
        let grant = Grant(
            id: UUID(),
            reason: reason,
            scope: enforcedScope,
            source: source,
            createdAt: clock(),
            lastUsed: nil,
            useCount: 0,
            policyVersion: policyVersion,
            planID: planID,
            sessionID: sessionBinding
        )
        persist(grant)
        return grant
    }

    private func persist(_ grant: Grant) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? encode(grant) else { return }
        let key = key(for: grant)
        if isPersistent(scope: grant.scope) {
            try? keychain.save(data, forKey: key)
        } else {
            userDefaults.set(data, forKey: key)
        }
    }

    // MARK: - Lookup

    /// Find an active, unexpired grant matching the given tool + resource in
    /// the current session. Session-scoped grants take precedence over
    /// persistent grants (§5.7).
    ///
    /// - Parameters:
    ///   - tool: Tool name (must match `grant.reason.tool`).
    ///   - resource: Resource to act on (must equal `grant.reason.resource`
    ///     by `lookupKey`).
    ///   - sessionID: The current session — session-scoped grants outside
    ///     this session are ignored.
    /// - Returns: The best-matching grant, or `nil` if none exists.
    public func findMatching(
        tool: String,
        resource: ResourceIdentifier,
        sessionID: UUID
    ) -> Grant? {
        let now = clock()
        let resourceKey = resource.lookupKey

        // 1. Session-scoped grants first.
        let session = loadSessionGrants()
            .filter { $0.reason.tool == tool }
            .filter { $0.reason.resource.lookupKey == resourceKey }
            .filter { !$0.isExpired(now: now) }
            .filter { grant in
                switch grant.scope {
                case .single: return true // consumed on use; still matches until recorded
                case .session: return grant.sessionID == sessionID
                case .remember, .resource: return true // persistent but may live in session store transiently
                }
            }
            .sorted(by: { ($0.lastUsed ?? $0.createdAt) > ($1.lastUsed ?? $1.createdAt) })
        if let first = session.first { return first }

        // 2. Persistent grants.
        let persistent = loadPersistentGrants()
            .filter { $0.reason.tool == tool }
            .filter { $0.reason.resource.lookupKey == resourceKey }
            .filter { !$0.isExpired(now: now) }
            .sorted(by: { ($0.lastUsed ?? $0.createdAt) > ($1.lastUsed ?? $1.createdAt) })
        return persistent.first
    }

    // MARK: - Mutation

    /// Record that a grant satisfied a tool call. Increments `useCount`,
    /// updates `lastUsed`, and re-persists. If the grant is now expired
    /// (ceiling hit), the caller should treat the next lookup as a miss.
    public func recordUse(grantID: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard var grant = findGrantLocked(id: grantID) else { return }
        grant.useCount += 1
        grant.lastUsed = clock()
        guard let data = try? encode(grant) else { return }
        let key = key(for: grant)
        if isPersistent(scope: grant.scope) {
            try? keychain.save(data, forKey: key)
        } else {
            userDefaults.set(data, forKey: key)
        }
    }

    /// Revoke a grant — removes it from whichever store it lives in. Idempotent.
    public func revoke(grantID: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard let grant = findGrantLocked(id: grantID) else { return }
        let key = key(for: grant)
        if isPersistent(scope: grant.scope) {
            try? keychain.delete(forKey: key)
        } else {
            userDefaults.removeObject(forKey: key)
        }
    }

    // MARK: - Listing

    /// All grants visible to the given session — session-scoped grants bound
    /// to that session, plus every persistent grant. Excludes expired grants.
    public func activeGrants(for sessionID: UUID) -> [Grant] {
        let now = clock()
        let session = loadSessionGrants().filter {
            guard !$0.isExpired(now: now) else { return false }
            if case .session = $0.scope { return $0.sessionID == sessionID }
            return true
        }
        let persistent = loadPersistentGrants().filter { !$0.isExpired(now: now) }
        return session + persistent
    }

    /// All persistent grants (keychain-backed). Used by the Settings
    /// revocation UI (§6.6). Does not filter expired grants — the UI may
    /// want to show "expired" grants for audit purposes.
    public func allPersistentGrants() -> [Grant] {
        loadPersistentGrants()
    }

    /// All grants (session + persistent) whose resource matches the given
    /// resource. Used by the revocation UI to scope a "revoke for this
    /// folder" action.
    public func grantsForResource(_ resource: ResourceIdentifier) -> [Grant] {
        let target = resource.lookupKey
        let session = loadSessionGrants().filter { $0.reason.resource.lookupKey == target }
        let persistent = loadPersistentGrants().filter { $0.reason.resource.lookupKey == target }
        return session + persistent
    }

    // MARK: - Internal helpers

    /// Loads all grants persisted in the UserDefaults (session) store.
    private func loadSessionGrants() -> [Grant] {
        let all = userDefaults.dictionaryRepresentation()
        var grants: [Grant] = []
        for (k, v) in all where k.hasPrefix(Keyspace.userDefaultsPrefix) {
            if let data = v as? Data, let g = decode(data) {
                grants.append(g)
            }
        }
        return grants
    }

    /// Loads all grants persisted in the Keychain (remember/resource) store.
    private func loadPersistentGrants() -> [Grant] {
        guard let keys = try? keychain.allKeys(withPrefix: Keyspace.keychainPrefix) else {
            return []
        }
        var grants: [Grant] = []
        for k in keys {
            if let data = loadKeychainData(forKey: k), let g = decode(data) {
                grants.append(g)
            }
        }
        return grants
    }

    /// Find by id across both stores. Must be called under `lock`.
    private func findGrantLocked(id: UUID) -> Grant? {
        // Session store first.
        let sessionKey = Keyspace.userDefaultsPrefix + id.uuidString
        if let data = userDefaults.data(forKey: sessionKey), let g = decode(data) {
            return g
        }
        // Keychain store.
        let keychainKey = Keyspace.keychainPrefix + id.uuidString
        if let data = loadKeychainData(forKey: keychainKey), let g = decode(data) {
            return g
        }
        return nil
    }

    /// `try?` on a throwing `-> Data?` yields a single-optional `Data?` in
    /// Swift 6, so we centralise the load-with-suppression here.
    private func loadKeychainData(forKey key: String) -> Data? {
        do { return try keychain.load(forKey: key) } catch { return nil }
    }
}
