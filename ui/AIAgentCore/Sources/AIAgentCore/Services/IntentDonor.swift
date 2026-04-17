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

/// Production donation sink.  Forwards to AppIntents when available.
///
/// - Note: The actual `IntentDonationManager.shared.donate(...)` call
///   requires a concrete `AppIntent` instance — Wave 5 constructs
///   those from the intent-name string and wires them here.  The body
///   stays a no-op on platforms that don't import AppIntents (macOS
///   test host < 13) so the learner + donor logic can still be
///   exercised end-to-end.
@available(iOS 16.0, macOS 13.0, *)
public struct SystemIntentDonationSink: IntentDonationSink {

    public init() {}

    public func donate(intent: String, query: String, sessionID: UUID) async throws {
        #if canImport(AppIntents)
        // TODO(Wave 5 hook): instantiate the concrete AppIntent for
        // `intent` (e.g. AskAIAgentIntent, SearchIntent, …) and call
        // `IntentDonationManager.shared.donate(intent:)` with it.  The
        // intent's parameters are hydrated from `query` and — where
        // available — the session's structured parameter record
        // (`SessionContext.preferences` is not sufficient; Wave 5 will
        // add a per-intent parameter accessor).
        //
        // Example sketch (requires the concrete intent wiring):
        //
        //     guard let appIntent = IntentRegistry.instantiate(name: intent, query: query)
        //     else { return }
        //     try await IntentDonationManager.shared.donate(intent: appIntent)
        //
        // For now we no-op so compilation + tests stay green without
        // the Wave 5 registry.
        _ = (intent, query, sessionID)
        #else
        _ = (intent, query, sessionID)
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
