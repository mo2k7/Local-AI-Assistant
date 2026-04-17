// ResumeDecision.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §4.9 (session
// resume semantics) and §3.7.
//
// Given a new user query and the state of the previously-suspended session,
// decides whether the new invocation should resume that session or start
// clean. This is intentionally a small, pure, deterministic rule set — no
// LLM; runs synchronously inside `perform()` to stay under Siri's budget.

import Foundation

/// Decides whether an incoming Siri query should resume a suspended session
/// or start a fresh one.
///
/// The rules (spec §4.9) are, in priority order:
/// 1. No suspended session → clean start.
/// 2. Suspended session is older than `maxAgeSeconds` → clean start.
/// 3. Query is *continuation-like* (one of a small set of filler phrases,
///    or very short) → resume, appending the new message.
/// 4. Query's content tokens share no overlap with the last action
///    description → clean start.
/// 5. Otherwise (similar topic, within the time window) → resume.
public enum ResumeDecision {

    /// Outcome of a resume decision.
    public enum Verdict: Sendable, Equatable {
        /// Resume the existing session, optionally appending the new query as
        /// a chat message.
        ///
        /// - Parameters:
        ///   - sessionID: The suspended session to resume.
        ///   - newMessageAppends: `true` if the caller should add the user's
        ///     query to the thread; `false` if this invocation was pure
        ///     continuation filler ("continue", "keep going").
        case resumeExisting(sessionID: UUID, newMessageAppends: Bool)

        /// Ignore the suspended session; start a brand-new one.
        case cleanStartNew
    }

    /// Input bundle for `decide(_:)`. Using a struct keeps call sites
    /// explicit and future-proofs the API against new inputs (e.g. session
    /// fingerprints or per-user resume preferences).
    public struct Context: Sendable, Equatable {
        /// The raw text the user just uttered / typed.
        public let newQuery: String
        /// ID of the currently-suspended session, if any.
        public let suspendedSessionID: UUID?
        /// Seconds since the session was suspended. `nil` when no session.
        public let suspendedSessionAge: TimeInterval?
        /// Human-readable summary of what the suspended session was doing
        /// (e.g. "searching for resume"). Used for topic overlap.
        public let suspendedSessionLastAction: String?
        /// Maximum age (seconds) at which we still consider resume. Sessions
        /// older than this are always clean-started.
        public let maxAgeSeconds: TimeInterval

        /// The spec-recommended default (5 minutes).
        public static let defaultMaxAgeSeconds: TimeInterval = 300

        public init(
            newQuery: String,
            suspendedSessionID: UUID?,
            suspendedSessionAge: TimeInterval?,
            suspendedSessionLastAction: String?,
            maxAgeSeconds: TimeInterval = Context.defaultMaxAgeSeconds
        ) {
            self.newQuery = newQuery
            self.suspendedSessionID = suspendedSessionID
            self.suspendedSessionAge = suspendedSessionAge
            self.suspendedSessionLastAction = suspendedSessionLastAction
            self.maxAgeSeconds = maxAgeSeconds
        }
    }

    /// Decides whether to resume or clean-start.
    ///
    /// - Parameter ctx: All inputs needed for the decision.
    /// - Returns: `.resumeExisting(…)` or `.cleanStartNew`.
    public static func decide(_ ctx: Context) -> Verdict {
        // Rule 1: no suspended session → clean start.
        guard let sessionID = ctx.suspendedSessionID else {
            return .cleanStartNew
        }

        // Rule 2: too old → clean start.
        if let age = ctx.suspendedSessionAge, age > ctx.maxAgeSeconds {
            return .cleanStartNew
        }

        // Rule 3: continuation-like → resume without appending a user message
        // (the filler itself is not worth storing as a distinct turn).
        if isContinuationLike(ctx.newQuery) {
            return .resumeExisting(sessionID: sessionID, newMessageAppends: false)
        }

        // Rule 4: topic overlap test — only applied when we have a last
        // action to compare against. No last action ⇒ we can't prove
        // divergence, so fall through to resume.
        if let last = ctx.suspendedSessionLastAction,
           !last.isEmpty,
           !sharesTopicWith(ctx.newQuery, lastAction: last) {
            return .cleanStartNew
        }

        // Rule 5: similar topic (or we can't disprove it) → resume with
        // append, so the new query is visible in the thread history.
        return .resumeExisting(sessionID: sessionID, newMessageAppends: true)
    }

    // MARK: - Heuristic helpers (exposed `internal` for tests)

    /// Returns `true` when `query` looks like conversational filler that
    /// should continue the prior session rather than start a new topic.
    ///
    /// Rules:
    /// * Empty / whitespace-only → continuation (Siri sometimes yields "" on
    ///   a brief "hmm" before the user speaks).
    /// * Case-insensitive match against a short list of canonical filler
    ///   phrases; either exact match *or* the query *begins* with the phrase
    ///   (so "continue please" still counts).
    internal static func isContinuationLike(_ query: String) -> Bool {
        let normalized = query
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { return true }

        let continuationPhrases = [
            "continue", "keep going", "keep doing that", "go on", "proceed",
            "that", "it", "yes", "ok", "okay", "sure", "do it",
            "what about", "and also", "also"
        ]
        for phrase in continuationPhrases where normalized == phrase || normalized.hasPrefix(phrase + " ") {
            return true
        }
        return false
    }

    /// Returns `true` if `newQuery` and `lastAction` share at least one
    /// meaningful (>3 chars, not a stopword) word.
    ///
    /// Intentionally cheap: no stemming, no synonym expansion. Good enough
    /// for the Siri happy-path where users tend to reuse nouns from the
    /// task description ("keep searching the budget folder").
    internal static func sharesTopicWith(_ newQuery: String, lastAction: String?) -> Bool {
        guard let lastAction, !lastAction.isEmpty else { return false }
        let a = contentTokens(newQuery)
        let b = contentTokens(lastAction)
        return !a.intersection(b).isEmpty
    }

    /// Tokens longer than 3 characters, lowercased, with common stopwords
    /// removed. Exposed internally so tests can assert the stopword filter.
    internal static func contentTokens(_ text: String) -> Set<String> {
        let stopwords: Set<String> = [
            "the", "and", "for", "with", "your", "from",
            "that", "this", "into", "onto", "what", "when",
            "where", "about", "have", "been", "were", "will"
        ]
        let separators = CharacterSet.alphanumerics.inverted
        let pieces = text
            .lowercased()
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }
        return Set(pieces.filter { $0.count > 3 && !stopwords.contains($0) })
    }
}
