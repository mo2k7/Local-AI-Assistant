//
//  AppGroupBridge.swift
//  AIAgentCore — Progress module (Wave 1 Agent A)
//
//  Cross-process storage + notification for ``SiriSession`` state.
//  Serialises sessions to App Group `UserDefaults` and posts Darwin
//  notifications so the snippet view (in the Siri overlay) can observe
//  updates from the extension process.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §3.5.
//

import Foundation

#if canImport(Darwin)
import Darwin
#endif

// MARK: - Storage backend abstraction

/// Abstract key/value storage the bridge writes sessions into.
///
/// The production backend is `UserDefaults(suiteName: "group.com.aiagent")`;
/// tests inject an in-memory implementation so they stay deterministic
/// and don't touch the real defaults database.
public protocol AppGroupStorage: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func setData(_ data: Data?, forKey key: String)
    func string(forKey key: String) -> String?
    func setString(_ value: String?, forKey key: String)
    func removeObject(forKey key: String)
    /// All keys currently stored.  Used for LRU enumeration on load.
    func allKeys() -> [String]
}

/// `UserDefaults` conformance to ``AppGroupStorage``.
///
/// `UserDefaults` is documented thread-safe by Apple.
extension UserDefaults: @retroactive @unchecked Sendable, AppGroupStorage {
    public func setData(_ data: Data?, forKey key: String) {
        if let data {
            set(data, forKey: key)
        } else {
            removeObject(forKey: key)
        }
    }

    public func setString(_ value: String?, forKey key: String) {
        if let value {
            set(value, forKey: key)
        } else {
            removeObject(forKey: key)
        }
    }

    public func allKeys() -> [String] {
        Array(dictionaryRepresentation().keys)
    }
}

/// In-memory ``AppGroupStorage`` used by tests and as the fallback
/// when no App Group entitlement is present.
public final class InMemoryAppGroupStorage: AppGroupStorage, @unchecked Sendable {
    private var store: [String: Any] = [:]
    private let lock = NSLock()

    public init() {}

    public func data(forKey key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return store[key] as? Data
    }

    public func setData(_ data: Data?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        if let data { store[key] = data } else { store.removeValue(forKey: key) }
    }

    public func string(forKey key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return store[key] as? String
    }

    public func setString(_ value: String?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        if let value { store[key] = value } else { store.removeValue(forKey: key) }
    }

    public func removeObject(forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        store.removeValue(forKey: key)
    }

    public func allKeys() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return Array(store.keys)
    }
}

// MARK: - Darwin notification token

/// Opaque token returned from
/// ``AppGroupBridge/addDarwinObserver(_:)``.  Retain to keep the
/// subscription alive; invalidation happens on deinit or via
/// ``invalidate()``.
public final class DarwinObserverToken: @unchecked Sendable {
    private let _invalidate: () -> Void
    private var _didInvalidate = false
    private let lock = NSLock()

    init(invalidate: @escaping () -> Void) {
        self._invalidate = invalidate
    }

    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        guard !_didInvalidate else { return }
        _didInvalidate = true
        _invalidate()
    }

    deinit {
        invalidate()
    }
}

// MARK: - AppGroupBridge

/// Thread-safe gateway to the App Group suite and Darwin notification
/// center used by ``ProgressStore`` and ``ProgressStoreObserver``.
///
/// - Note: Not `@MainActor`.  Observer callbacks may be invoked on an
///   arbitrary CFRunLoop thread; callers are responsible for hopping
///   back to the main actor when touching UI state.
public final class AppGroupBridge: @unchecked Sendable {

    // MARK: Public constants

    /// Canonical App Group identifier used by all targets.
    public static let appGroupIdentifier = "group.com.aiagent"

    /// Darwin notification name posted after every session flush.
    public static let darwinNotificationName = "com.aiagent.siri.progress.updated"

    /// Key prefix for per-session records.  Final key is
    /// `"progress.session.<uuid>"`.
    public static let sessionKeyPrefix = "progress.session."

    /// Key storing the UUID string of the currently active session.
    public static let activeSessionIDKey = "progress.activeSessionID"

    // MARK: State

    private let storage: AppGroupStorage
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
    private let observerLock = NSLock()
    private var observers: [ObjectIdentifier: () -> Void] = [:]

    // MARK: Shared instance

    /// Shared bridge backed by the App Group UserDefaults suite.
    ///
    /// Falls back to an in-memory store if the App Group is
    /// unavailable (most common: running unit tests on macOS, or a
    /// target missing the entitlement).
    public static let shared: AppGroupBridge = {
        if let defaults = UserDefaults(suiteName: appGroupIdentifier) {
            return AppGroupBridge(storage: defaults)
        } else {
            return AppGroupBridge(storage: InMemoryAppGroupStorage())
        }
    }()

    /// Designated init.  Injectable storage makes the type testable
    /// without touching the real defaults database.
    public init(storage: AppGroupStorage) {
        self.storage = storage
    }

    // MARK: Session I/O

    /// Serialise `session` into the App Group under its UUID-scoped
    /// key.  Silently drops on encoder failure — we'd rather miss a
    /// frame than crash the extension.
    public func save(_ session: SiriSession) {
        let key = Self.sessionKey(for: session.id)
        do {
            let data = try encoder.encode(session)
            storage.setData(data, forKey: key)
        } catch {
            // NOTE: Intentionally swallowed.  `ProgressStore` retains
            // an in-memory copy; cross-process reflection is
            // best-effort.  A Console log here would be PII-unsafe.
        }
    }

    /// Load a persisted ``SiriSession`` by ID.  `nil` if absent or
    /// undecodable (e.g. schema drift during a migration).
    public func load(id: UUID) -> SiriSession? {
        let key = Self.sessionKey(for: id)
        guard let data = storage.data(forKey: key) else { return nil }
        return try? decoder.decode(SiriSession.self, from: data)
    }

    /// Remove a session from the App Group store.
    public func remove(id: UUID) {
        storage.removeObject(forKey: Self.sessionKey(for: id))
    }

    /// Identifier of the currently active session (written by
    /// ``ProgressStore``).  Nil when no session is in flight.
    public var activeSessionID: UUID? {
        get { storage.string(forKey: Self.activeSessionIDKey).flatMap(UUID.init(uuidString:)) }
        set { storage.setString(newValue?.uuidString, forKey: Self.activeSessionIDKey) }
    }

    /// All session IDs currently persisted.  Used by ``ProgressStore``
    /// to rehydrate on launch.
    public func allSessionIDs() -> [UUID] {
        storage.allKeys()
            .compactMap { key -> UUID? in
                guard key.hasPrefix(Self.sessionKeyPrefix) else { return nil }
                let uuidString = String(key.dropFirst(Self.sessionKeyPrefix.count))
                return UUID(uuidString: uuidString)
            }
    }

    /// All persisted sessions ordered by `lastUpdated` ascending
    /// (oldest first).  Used by rehydration.
    public func allSessions() -> [SiriSession] {
        allSessionIDs()
            .compactMap { load(id: $0) }
            .sorted { $0.lastUpdated < $1.lastUpdated }
    }

    // MARK: Darwin notifications

    /// Post the progress-updated Darwin notification.
    ///
    /// In-process observers registered via
    /// ``addDarwinObserver(_:)`` also receive the callback so tests
    /// stay deterministic without needing the real CFNotificationCenter.
    public func postDarwinNotification() {
        // 1. Cross-process Darwin post.
        #if canImport(Darwin)
        if let center = CFNotificationCenterGetDarwinNotifyCenter() {
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(Self.darwinNotificationName as CFString),
                nil,
                nil,
                true
            )
        }
        #endif

        // 2. In-process fan-out (tests + same-process observers).
        let callbacks: [() -> Void] = {
            observerLock.lock(); defer { observerLock.unlock() }
            return Array(observers.values)
        }()
        for cb in callbacks { cb() }
    }

    /// Subscribe to progress-updated notifications.
    ///
    /// The returned ``DarwinObserverToken`` must be retained for the
    /// lifetime of the subscription.  On release the subscription is
    /// cancelled automatically.
    public func addDarwinObserver(_ handler: @escaping @Sendable () -> Void) -> DarwinObserverToken {
        let box = ObserverBox(handler: handler)
        let id = ObjectIdentifier(box)

        observerLock.lock()
        observers[id] = { box.handler() }
        observerLock.unlock()

        #if canImport(Darwin)
        if let center = CFNotificationCenterGetDarwinNotifyCenter() {
            CFNotificationCenterAddObserver(
                center,
                Unmanaged.passUnretained(box).toOpaque(),
                AppGroupBridge.darwinCallback,
                Self.darwinNotificationName as CFString,
                nil,
                .deliverImmediately
            )
        }
        #endif

        let bridgeRef = self
        return DarwinObserverToken { [weak bridgeRef] in
            #if canImport(Darwin)
            if let center = CFNotificationCenterGetDarwinNotifyCenter() {
                CFNotificationCenterRemoveObserver(
                    center,
                    Unmanaged.passUnretained(box).toOpaque(),
                    CFNotificationName(Self.darwinNotificationName as CFString),
                    nil
                )
            }
            #endif
            bridgeRef?.observerLock.lock()
            bridgeRef?.observers.removeValue(forKey: id)
            bridgeRef?.observerLock.unlock()
            _ = box // keep alive
        }
    }

    // MARK: Internal

    static func sessionKey(for id: UUID) -> String {
        sessionKeyPrefix + id.uuidString
    }

    /// Boxed handler — Darwin callbacks take an opaque pointer we can
    /// round-trip back to a closure invocation.
    final class ObserverBox {
        let handler: @Sendable () -> Void
        init(handler: @escaping @Sendable () -> Void) {
            self.handler = handler
        }
    }

    #if canImport(Darwin)
    private static let darwinCallback: CFNotificationCallback = { _, observer, _, _, _ in
        guard let observer else { return }
        let box = Unmanaged<ObserverBox>.fromOpaque(observer).takeUnretainedValue()
        box.handler()
    }
    #endif
}
