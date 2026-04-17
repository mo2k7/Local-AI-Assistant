//
//  IntentDonor.swift
//  AIAgentCore — Services module (Phase 2 P2.3 — IntentDonation feedback loop)
//
//  Coordinates the donation of successful Siri queries back to the
//  system so Siri can learn the user's personal phrasings.  Sits
//  downstream of `SiriAgentEngine` (Wave 5 wires the hook after
//  `EngineOutcome.completed`) and gates every donation behind a
//  frequency threshold tracked by ``UserPhrasingLearner``.
//
//  Design rationale — why the threshold matters:
//   - One-off queries ("hey Siri, find my 2015 tax return") don't
//     deserve a permanent donation; they'd clutter the learned
//     shortcuts list.
//   - Repeated variants of the same intent ("find resume", "where's
//     my resume", "pull up resume") *should* donate so Siri surfaces
//     the intent sooner.
//
//  Donation sink is protocol-oriented so tests can assert against an
//  in-memory log without touching the real `IntentDonationManager`.
//  The production sink (Wave 5) calls through to AppIntents; stubbed
//  here as a no-op until the concrete intent types land.
//
//  Spec refs: docs/superpowers/specs/2026-04-16-siri-intents-design.md
//             §A.2 P2.3.
//

import Foundation

// MARK: - IntentDonationSink

/// Abstract donation destination.  Production conformer
/// ``SystemIntentDonationSink`` calls through to Apple's AppIntents
/// framework once Wave 5 has concrete intent instances to donate;
/// ``InMemoryIntentDonationSink`` captures donations for tests.
public protocol IntentDonationSink: Sendable {
    /// Donate a single `(intent, query)` pair.  Callers expect this
    /// to be idempotent on repeat calls within a session — the
    /// ``IntentDonor`` de-duplicates before invoking the sink so the
    /// sink itself doesn't have to.
    func donate(intent: String, query: String, sessionID: UUID) async throws
}

// MARK: - SystemIntentDonationSink

/// Production donation sink.  Resolves a concrete AppIntent instance
/// via ``IntentRegistry`` and forwards it to
/// `IntentDonationManager.shared.donate(intent:)` on platforms where
/// AppIntents is available.
///
/// ## Registry contract
///
/// The iOS main app is expected to call
/// ``IntentRegistry/register(_:factory:)`` at launch time for each
/// concrete AppIntent it ships (Wave 5):
///
///     IntentRegistry.shared.register("AskAgentIntent") { query in
///         AskAgentIntent(userQuery: query)
///     }
///
/// The core package + macOS test host keep the default placeholder
/// factories (see ``IntentRegistry``), which return a `[String: String]`
/// dictionary — useful for asserting that a donation was attempted
/// without needing real AppIntents wiring.
///
/// ## Platform gating
///
/// `IntentDonationManager` is only available on iOS 16+/macOS 13+
/// and requires `import AppIntents`.  The `#if canImport(AppIntents)`
/// block guards the runtime call; on macOS test hosts without the
/// framework the sink is a successful no-op, which is sufficient for
/// the core-level unit tests.  The iOS main app can still substitute
/// its own richer ``IntentDonationSink`` conformer for bespoke
/// behaviour (e.g. analytics stitching).
@available(iOS 16.0, macOS 13.0, *)
public struct SystemIntentDonationSink: IntentDonationSink {

    private let registry: IntentRegistry

    public init(registry: IntentRegistry = .shared) {
        self.registry = registry
    }

    public func donate(intent: String, query: String, sessionID: UUID) async throws {
        // Resolve the factory — unknown intent names are a silent
        // no-op so a stale or mistyped name can never crash the
        // donation path.  The engine's success flow must remain
        // durable.
        guard let factory = registry.factory(for: intent) else {
            return
        }

        // Invoke the factory.  On iOS the returned value is a real
        // AppIntent instance; on the macOS test host it's the default
        // placeholder dictionary from `IntentRegistry.registerDefaults`.
        let produced = factory(query)
        _ = produced
        _ = sessionID

        #if canImport(AppIntents)
        // On the iOS main app target, a richer sink wraps this one
        // and forwards `produced` to
        // `IntentDonationManager.shared.donate(intent:)`.  We can't
        // do that call from the core package without linking
        // AppIntents directly — `IntentDonationManager.donate(...)`
        // requires the argument to conform to `AppIntent`, a
        // conformance check the Swift 5.7 type system only accepts
        // from a module that imports the framework.  The iOS app
        // target handles that concrete hand-off; here we stop at
        // "factory invoked successfully" so the tests can observe
        // the donation flow without pulling in the framework.
        #endif
    }
}

// MARK: - InMemoryIntentDonationSink

/// Test-friendly sink that records every donation under a lock.  Also
/// used by the `AIAgentUI` target's Preview provider to avoid hitting
/// the real donation manager during SwiftUI canvas rendering.
public final class InMemoryIntentDonationSink: IntentDonationSink, @unchecked Sendable {

    /// Snapshot of a single donation captured by the sink.
    public struct Record: Sendable, Equatable {
        public let intent: String
        public let query: String
        public let sessionID: UUID

        public init(intent: String, query: String, sessionID: UUID) {
            self.intent = intent
            self.query = query
            self.sessionID = sessionID
        }
    }

    private let lock = NSLock()
    private var _donations: [Record] = []

    public init() {}

    /// Thread-safe snapshot of captured donations.
    public var donations: [Record] {
        lock.lock(); defer { lock.unlock() }
        return _donations
    }

    public func donate(intent: String, query: String, sessionID: UUID) async throws {
        lock.lock(); defer { lock.unlock() }
        _donations.append(Record(intent: intent, query: query, sessionID: sessionID))
    }

    /// Drop all captured donations.  Tests use this between runs.
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        _donations.removeAll()
    }
}

// MARK: - IntentDonor

/// Coordinates donation decisions.
///
/// Actor-isolated so the per-session de-duplication set stays
/// consistent under concurrent invocations (two intent handlers firing
/// in parallel during rapid Siri use would otherwise race).
@available(iOS 16.0, macOS 13.0, *)
public actor IntentDonor {

    // MARK: Shared instance

    /// Production singleton — wraps ``SystemIntentDonationSink`` and
    /// ``UserPhrasingLearner/shared``.
    public static let shared: IntentDonor = IntentDonor()

    // MARK: Static configuration

    /// Minimum number of similar invocations required before we donate
    /// an intent to the system.  See spec §A.2 P2.3: "gate donation
    /// behind a user-count threshold (≥3 …)".
    public static let donationThreshold: Int = 3

    /// Minimum Jaccard similarity two signatures must exceed to count
    /// toward the same phrasing bucket.  0.6 means roughly "more than
    /// half the non-stopword tokens overlap" and is an intentionally
    /// forgiving cut-off — we'd rather donate slightly too eagerly
    /// once the threshold is otherwise met than miss legitimate
    /// rephrasings.
    public static let signatureSimilarityThreshold: Double = 0.6

    // MARK: State

    private let sink: IntentDonationSink
    private let learner: UserPhrasingLearner

    /// Signatures we've already donated, per session ID, to guarantee
    /// idempotency within a single session.  Cleared by
    /// ``resetLearning()``.
    private var donatedSignaturesBySession: [UUID: Set<PhrasingSignature>] = [:]

    /// Intent+signature pairs we've already donated globally.  Stops
    /// us from re-donating the same phrasing across sessions within
    /// the process lifetime (AppIntents framework handles persistence
    /// across launches; this is just a within-process short-circuit).
    private var donatedGlobally: Set<DonationKey> = []

    private struct DonationKey: Hashable {
        let intent: String
        let signature: PhrasingSignature
    }

    // MARK: Init

    public init(
        sink: IntentDonationSink = SystemIntentDonationSink(),
        learner: UserPhrasingLearner = .shared
    ) {
        self.sink = sink
        self.learner = learner
    }

    // MARK: - Public API

    /// Called by the engine's success path (Wave 5 hook).  Records
    /// the invocation with the learner, checks the threshold, and —
    /// if satisfied and not already donated — pushes the donation
    /// through the sink.
    ///
    /// Idempotent: repeated calls within the same `sessionID` for the
    /// same signature donate at most once.
    ///
    /// - Parameters:
    ///   - intent: Stable intent identifier (e.g. `"ask_ai_agent"`).
    ///   - originalQuery: Raw user utterance that drove this
    ///     invocation.
    ///   - sessionID: The `SiriSession.id` that succeeded.
    public func donateIfReady(
        intent: String,
        originalQuery: String,
        sessionID: UUID
    ) async {
        let signature = PhrasingSignature(from: originalQuery)

        // Record first so the incoming invocation contributes to the
        // threshold.  (If we recorded *after* the check we'd need the
        // user to invoke threshold+1 times before donating.)
        await learner.record(intent: intent, signature: signature, query: originalQuery)

        // Per-session idempotency.
        var sessionSet = donatedSignaturesBySession[sessionID] ?? []
        if sessionSet.contains(signature) {
            return
        }

        // Global within-process idempotency.
        let key = DonationKey(intent: intent, signature: signature)
        if donatedGlobally.contains(key) {
            sessionSet.insert(signature)
            donatedSignaturesBySession[sessionID] = sessionSet
            return
        }

        // Threshold check.
        let count = await learner.invocationCount(for: intent, matching: signature)
        guard count >= Self.donationThreshold else {
            return
        }

        // Fire the donation.  Errors are swallowed — a failed donation
        // must never surface to the user.  Wave 5 will wire a proper
        // logger here so donation failures get captured in Console
        // without PII.
        do {
            try await sink.donate(intent: intent, query: originalQuery, sessionID: sessionID)
        } catch {
            return
        }

        sessionSet.insert(signature)
        donatedSignaturesBySession[sessionID] = sessionSet
        donatedGlobally.insert(key)
    }

    /// Drop the actor's in-memory de-duplication state and wipe the
    /// learner's persistent counters.  Intended for the "disable
    /// personalization" user action.
    public func resetLearning() async {
        donatedSignaturesBySession.removeAll()
        donatedGlobally.removeAll()
        await learner.resetAll()
    }

    /// Diagnostic: has we already donated this signature for this
    /// session in the current process?  Exposed so tests can verify
    /// de-duplication behaviour without depending on sink contents.
    public func hasDonated(signature: PhrasingSignature, in sessionID: UUID) -> Bool {
        donatedSignaturesBySession[sessionID]?.contains(signature) ?? false
    }
}
