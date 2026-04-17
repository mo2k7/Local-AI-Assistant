//
//  IntentRegistry.swift
//  AIAgentCore — Services module (Phase 2 P2.3 — IntentDonation wiring)
//
//  Name -> factory lookup used by ``SystemIntentDonationSink`` to turn
//  an intent identifier string (carried through the engine's
//  ``SessionContext/intentName``) back into a concrete object that the
//  AppIntents framework can donate.
//
//  Why type-erase the factory output to `Any`?
//  -------------------------------------------
//  `AppIntent` only exists on iOS 16+/macOS 13+ via the AppIntents
//  framework, and the `AIAgentCore` package is built against the
//  macOS test host where `import AppIntents` is conditional.  A
//  strongly-typed `@Sendable (String) -> some AppIntent` return type
//  therefore can't appear in this file without forcing the whole
//  package to import AppIntents.  We erase to `Any` so the iOS app
//  target can register real `AppIntent`-returning factories at launch
//  time, while the core package + macOS tests keep using string
//  dictionaries as the default payload.
//
//  Usage contract
//  --------------
//  The iOS main app is expected to override the default factories at
//  app-launch time, e.g.:
//
//      IntentRegistry.shared.register("AskAgentIntent") { query in
//          AskAgentIntent(userQuery: query)
//      }
//
//  `SystemIntentDonationSink.donate(...)` calls the factory and — when
//  the returned value conforms to `AppIntent` on the current platform
//  — forwards it to `IntentDonationManager.shared.donate(intent:)`.
//  On the macOS test host the factory's output is simply discarded.
//
//  Spec refs: docs/superpowers/specs/2026-04-16-siri-intents-design.md
//             §A.2 P2.3.
//

import Foundation

/// Name -> factory map used by ``SystemIntentDonationSink`` to
/// reconstruct AppIntents from the engine's ``SessionContext/intentName``.
///
/// `@unchecked Sendable` because all mutation paths are serialised via
/// `NSLock`; the dictionary itself never leaks without the lock held.
public final class IntentRegistry: @unchecked Sendable {

    // MARK: Shared instance

    /// Process-wide default registry.  Tests generally construct a
    /// fresh instance rather than mutating the shared one to avoid
    /// cross-test state bleed.
    public static let shared = IntentRegistry()

    // MARK: Types

    /// Closure that produces an intent object from the raw user query
    /// string.  Return type is `Any` so this file doesn't require
    /// `import AppIntents`; the production donation sink narrows the
    /// returned value back to a concrete AppIntent at the call site.
    public typealias IntentFactory = @Sendable (_ query: String) -> Any

    // MARK: State

    private let lock = NSLock()
    private var factories: [String: IntentFactory] = [:]

    // MARK: Known intents

    /// The eight Siri App Intents shipped by `AIAgentIntents.appex`.
    /// Kept as a public constant so tests + `SystemIntentDonationSink`
    /// can reference the canonical list without hard-coding it twice.
    public static let knownIntentNames: [String] = [
        "AskAgentIntent",
        "SendQueryIntent",
        "LaunchAgentIntent",
        "GrantFolderAccessIntent",
        "QuickFileSearchIntent",
        "WebSearchIntent",
        "CreateNoteIntent",
        "ViewDocumentIntent",
    ]

    // MARK: Init

    public init() {
        registerDefaults()
    }

    // MARK: Public API

    /// Register — or overwrite — a factory for `name`.  The iOS main
    /// app calls this at launch for each concrete AppIntent it ships.
    public func register(_ name: String, factory: @escaping IntentFactory) {
        lock.lock(); defer { lock.unlock() }
        factories[name] = factory
    }

    /// Look up a factory by name.  Returns `nil` when no factory is
    /// registered; callers treat that as "unknown intent, skip donation".
    public func factory(for name: String) -> IntentFactory? {
        lock.lock(); defer { lock.unlock() }
        return factories[name]
    }

    /// Sorted list of every registered factory name.  Useful for
    /// diagnostics + the `test_defaults_registers8KnownIntents` check.
    public func registeredNames() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return Array(factories.keys).sorted()
    }

    /// Drop every factory and reinstall the default placeholder set.
    /// Tests use this between runs to restore a known baseline.
    public func resetToDefaults() {
        lock.lock()
        factories.removeAll()
        lock.unlock()
        registerDefaults()
    }

    // MARK: Default registrations

    /// Install placeholder factories for the 8 known intents.  The
    /// placeholders return a typed dictionary so the macOS test host
    /// can still exercise lookup + invocation end-to-end without
    /// linking AppIntents.  The iOS main app replaces these via
    /// ``register(_:factory:)`` at launch time with factories that
    /// construct real `AppIntent` instances.
    private func registerDefaults() {
        for name in Self.knownIntentNames {
            let captured = name
            lock.lock()
            factories[captured] = { query in
                // Placeholder payload — iOS-side override replaces
                // this with an actual AppIntent instance.
                return [
                    "intent": captured,
                    "query": query,
                ] as [String: String]
            }
            lock.unlock()
        }
    }
}
