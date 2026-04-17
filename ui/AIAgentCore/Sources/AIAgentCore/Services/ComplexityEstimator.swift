//
//  ComplexityEstimator.swift
//  AIAgentCore — Services module (Wave 3 Agent H)
//
//  Pre-flight complexity heuristic from spec §4.9.  Scores a query
//  before the Gemini request is issued; when the score tips into
//  ``Verdict/likelyLong``, ``SiriAgentEngine`` prepends a short nudge
//  to the system prompt so the LLM prefers a partial-useful response
//  over a perfect full one within the 8 s budget.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §4.9.
//

import Foundation

/// Pure, stateless complexity estimator.  Zero dependencies; safe to
/// call from any thread.
public enum ComplexityEstimator {

    // MARK: - Verdict

    /// Coarse likelihood of the query exceeding the Siri 10 s budget.
    public enum Verdict: Sendable, Equatable, CaseIterable {
        /// Expected to finish comfortably within 10 s.  No nudge applied.
        case likelyShort
        /// Likely to exceed 10 s.  Engine adds a system-prompt nudge
        /// asking the LLM to return a useful partial response at 8 s.
        case likelyLong
    }

    // MARK: - Scoring

    /// Score threshold at which the estimator returns ``Verdict/likelyLong``.
    /// Exposed internally so tests can pin the exact boundary.
    internal static let longVerdictThreshold: Int = 2

    /// Canonical nudge text prepended to the system instruction for
    /// ``Verdict/likelyLong`` queries.  Matches spec §4.9 verbatim.
    internal static let longQueryNudge: String = """
        Tight Siri budget. Return a useful partial response within 8 seconds \
        even if the task isn't complete. Partial answers should be honest \
        about what's done vs. pending, and the user will see continued \
        progress in the Dynamic Island.
        """

    /// Score and classify a query.
    ///
    /// - Parameters:
    ///   - query: The raw user text.  Empty strings classify as
    ///     ``Verdict/likelyShort`` (zero score, no signals).
    ///   - historyLength: Number of prior chat turns in the session.
    ///     Counts toward the score when > 3.
    /// - Returns: The classified verdict.
    public static func estimate(query: String, historyLength: Int) -> Verdict {
        var score = 0
        let lowered = query.lowercased()

        // (1) Compound verbs — "X and Y", "X then Y" signal that the
        //     user expects more than one operation.
        let compoundRegex = #"\b(and|then|also|after that|followed by|as well)\b"#
        if lowered.range(of: compoundRegex, options: .regularExpression) != nil {
            score += 1
        }

        // (2) Complex actions — destructive / bulk verbs weight
        //     heavier because they usually involve tool chains.
        let complexRegex = #"\b(organize|move|delete|rename|apply|execute|transform|batch|bulk)\b"#
        if lowered.range(of: complexRegex, options: .regularExpression) != nil {
            score += 2
        }

        // (3) History depth — deep threads tend to come with deeper
        //     context the LLM must read + synthesise before answering.
        if historyLength > 3 {
            score += 1
        }

        // (4) Raw query length.  Long prompts usually encode multiple
        //     constraints even without compound keywords.
        if query.count > 200 {
            score += 1
        }

        return score >= longVerdictThreshold ? .likelyLong : .likelyShort
    }

    // MARK: - System-prompt nudge

    /// Nudge text to append to the engine's system instruction for a
    /// given verdict.
    ///
    /// - Returns: A non-empty string for ``Verdict/likelyLong``; `nil`
    ///   for ``Verdict/likelyShort`` so callers can add-conditionally.
    public static func systemPromptNudge(for verdict: Verdict) -> String? {
        switch verdict {
        case .likelyShort: return nil
        case .likelyLong:  return longQueryNudge
        }
    }
}
