// FallbackDialog.swift
// Part of AIAgentCore — Phase 1 of the Siri App Intents redesign.
// See docs/superpowers/specs/2026-04-16-siri-intents-design.md §4.9 and §10.4.
//
// Composes the short dialog returned by `perform()` when the Siri budget is
// about to expire and we need to hand the user a sensible sentence before
// control transfers to the main app (or the session is archived).

import Foundation

/// Composes the timeout / last-resort dialog Siri reads aloud when the agent
/// can no longer continue in-extension and needs to tell the user what
/// happens next.
///
/// The dialog is *partial-state aware*: the caller picks the right `Style`
/// based on what the agent managed to accumulate (escalation success,
/// partial text, tool artifact, only an action verb, or nothing at all).
///
/// All strings are verbatim from §4.9; do not reword without updating the spec.
public enum FallbackDialog {

    /// The six canonical dialog shapes, keyed on which partial state the
    /// agent has on hand at timeout.
    public enum Style: Sendable, Equatable {
        /// The Live-Activity escalation succeeded and the main app is now
        /// driving the task. Copy points the user at the Dynamic Island.
        case timeoutWithEscalationSucceeded
        /// Escalation path failed; we fall back to a local notification.
        case timeoutWithEscalationFailed
        /// We have usable partial text from the LLM — include it (truncated
        /// to 300 characters to stay within Siri's dialog budget).
        case timeoutWithPartialResponse(String)
        /// We have a tool artifact (e.g. a filename). `summary` is
        /// interpolated into "I found `<summary>`."
        case timeoutWithToolArtifact(summary: String)
        /// We only know *what* the agent was doing. `actionPhrase` should be
        /// a gerund fragment like "searching your files".
        case timeoutWithOnlyAction(actionPhrase: String)
        /// We have absolutely no useful partial state. Pure apology.
        case timeoutWithNothing
    }

    /// Cap used by `timeoutWithPartialResponse` before truncation.
    ///
    /// Exposed as `internal` so tests can assert on the exact threshold.
    internal static let partialResponseCap: Int = 300

    /// Composes a fallback dialog for a given style.
    ///
    /// - Parameter style: Which of the six canonical shapes applies.
    /// - Returns: A user-facing sentence suitable for `.result(dialog:)`.
    public static func compose(style: Style) -> String {
        switch style {
        case .timeoutWithEscalationSucceeded:
            return "I'm on it — watch the Dynamic Island. I'll let you know when it's done."

        case .timeoutWithEscalationFailed:
            return "Still working on this. I'll notify you when I'm done."

        case .timeoutWithPartialResponse(let partial):
            let truncated = truncate(partial, to: partialResponseCap)
            return "\(truncated) — I'll keep going when you ask again."

        case .timeoutWithToolArtifact(let summary):
            return "I found \(summary). Ask me again and I'll keep working on it."

        case .timeoutWithOnlyAction(let actionPhrase):
            return "I was \(actionPhrase). Ask me again in a moment to continue."

        case .timeoutWithNothing:
            return "Still thinking on that — ask me again and I'll pick up."
        }
    }

    /// The last-resort catastrophic-failure dialog (§10.4).
    ///
    /// Returned by `LastResortFallback.emergencyHandle(...)` — the only place
    /// the user ever sees a generic "something went wrong" phrasing.
    public static var lastResortGeneric: String {
        "Something went wrong. Open AI Agent to continue."
    }

    // MARK: - Internal helpers

    /// Truncates `text` to at most `limit` characters, appending an ellipsis
    /// (`…`) when truncation occurred. Pure; safe to call on empty strings.
    internal static func truncate(_ text: String, to limit: Int) -> String {
        guard limit > 0 else { return "" }
        if text.count <= limit { return text }
        return String(text.prefix(limit)) + "…"
    }
}
