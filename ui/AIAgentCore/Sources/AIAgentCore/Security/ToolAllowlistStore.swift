//
//  ToolAllowlistStore.swift
//  AIAgentCore — Phase 2 P2.5 (Per-tool allowlist UI).
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §A.2 P2.5.
//
//  Observable, App Group-persisted owner of the current
//  ``ToolAllowlist``. SwiftUI Settings views bind directly to
//  ``allowlist``; the ``DefaultToolAllowlistChecker`` reads the same
//  source so the Wave 5 broker wiring sees the exact state the user
//  toggled.
//
//  Persistence: JSON-encoded ``ToolAllowlist`` stored in the App Group
//  `UserDefaults` suite under ``ToolAllowlistStore/storageKey``. We
//  reuse the existing ``AppGroupStorage`` abstraction so tests can
//  inject an in-memory backend without touching the real defaults
//  database.
//

import Foundation
#if canImport(Observation)
import Observation
#endif

/// Observable live-store for the per-tool allowlist.
///
/// `@MainActor` + `@Observable` so SwiftUI views can bind `Toggle`s
/// directly. All mutations funnel through ``enable(_:)``,
/// ``disable(_:)``, ``toggle(_:)``, or ``reset()`` so persistence and
/// observer fan-out stay centralised.
@available(iOS 17.0, macOS 14.0, *)
@Observable
@MainActor
public final class ToolAllowlistStore {

    // MARK: Public constants

    /// App Group UserDefaults key storing the JSON-encoded
    /// ``ToolAllowlist``.
    public static let storageKey = "security.toolAllowlist"

    // MARK: Shared instance

    /// Canonical store used by the main app + Wave 5 broker wiring.
    /// Tests should construct their own instance with an injected
    /// backend.
    public static let shared: ToolAllowlistStore = {
        ToolAllowlistStore(storage: AppGroupBridge.shared.storageForAllowlist())
    }()

    // MARK: State

    /// Current live allowlist. Bound to SwiftUI via `@Observable`.
    public private(set) var allowlist: ToolAllowlist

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

    // MARK: Init

    /// Designated init. `storage` is injectable so tests stay
    /// deterministic; `clock` is the source of `updatedAt` timestamps.
    public init(
        storage: AppGroupStorage,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.clock = clock
        if let data = storage.data(forKey: Self.storageKey),
           let loaded = try? JSONDecoder.allowlistDecoder().decode(ToolAllowlist.self, from: data) {
            self.allowlist = loaded
        } else {
            self.allowlist = .default
        }
    }

    // MARK: Mutations

    /// Turn `tool` on. No-op if already enabled.
    public func enable(_ tool: String) {
        setEnabled(tool, true)
    }

    /// Turn `tool` off. No-op if already disabled.
    public func disable(_ tool: String) {
        setEnabled(tool, false)
    }

    /// Flip whichever state `tool` is currently in. Unknown tools flip
    /// from the implicit `true` default to `false`.
    public func toggle(_ tool: String) {
        setEnabled(tool, !allowlist.isEnabled(tool))
    }

    /// Restore ``ToolAllowlist/default`` — every known tool re-enabled.
    public func reset() {
        allowlist = ToolAllowlist(
            version: ToolAllowlist.currentVersion,
            perToolEnabled: ToolAllowlist.default.perToolEnabled,
            updatedAt: clock()
        )
        persist()
    }

    // MARK: Private

    private func setEnabled(_ tool: String, _ enabled: Bool) {
        let next = allowlist.setEnabled(tool, enabled, now: clock())
        guard next != allowlist else { return }
        allowlist = next
        persist()
    }

    private func persist() {
        do {
            let data = try encoder.encode(allowlist)
            storage.setData(data, forKey: Self.storageKey)
        } catch {
            // Intentionally silent — the in-memory copy is the source
            // of truth for the current process. A Console log here
            // could leak PII depending on downstream filters.
        }
    }
}

// MARK: - AppGroupBridge convenience

/// Expose the raw storage the allowlist store needs without forcing
/// every consumer through ``AppGroupBridge``'s session API.
extension AppGroupBridge {
    /// Return the underlying ``AppGroupStorage`` the allowlist store
    /// reads/writes. Defined as an extension so ``AppGroupBridge`` can
    /// stay focused on session I/O.
    public func storageForAllowlist() -> AppGroupStorage {
        // The bridge's `storage` is private; for Phase 2 we route
        // through the shared UserDefaults suite directly when
        // available, falling back to an in-memory store otherwise
        // — matching the bridge's own resolution strategy so a single
        // process sees a consistent backend.
        if let defaults = UserDefaults(suiteName: AppGroupBridge.appGroupIdentifier) {
            return defaults
        }
        return InMemoryAppGroupStorage()
    }
}

// MARK: - Decoder helper

extension JSONDecoder {
    /// Shared decoder configured for the allowlist's ISO-8601 date
    /// encoding. Kept static so the store's init path can decode
    /// without constructing a fresh instance per load.
    fileprivate static func allowlistDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
