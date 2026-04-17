//
//  ErrorComposer.swift
//  AIAgentCore — Errors module (Wave 1 Agent C)
//
//  Maps an ``AgentError`` (+ optional ``PartialState``) into a
//  user-facing dialog string.  Every user-visible error string in the
//  Siri agent surface originates here — there is no ad-hoc error copy
//  anywhere else.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §10.2.
//
//  Design note: the canonical spec uses `LocalizedStringResource` so
//  the strings are Strings Catalog–friendly.  For Phase 1 we return
//  plain `String` — the copy is still authoritative and centralised,
//  and a later pass can swap the return type without changing any
//  call-site semantics (callers always forward the composed dialog to
//  AppIntents `IntentDialog`, which accepts both forms).
//

import Foundation

// MARK: - ErrorComposer

/// Translates errors into user-facing dialog copy.
///
/// Call sites:
///
/// - Snippet / Live Activity / IntentDialog renderers call
///   ``dialog(for:partial:)`` when producing the human-readable
///   response to an ``AgentError``.
/// - Unit tests exercise every variant for exact-string matching; the
///   copy is treated as part of the module's public contract (§11.2).
///
/// All copy lives as literal strings in this file.  Do *not* inline
/// new error strings in engine / intent code — add a case here.
public enum ErrorComposer {

    // MARK: - Dialog entry point

    /// Compose the user-facing dialog for `error`, optionally augmented
    /// with in-flight progress from `partial`.
    ///
    /// - Parameters:
    ///   - error: The error being reported.
    ///   - partial: Snapshot of work already done, if any.  When
    ///     `hasUsefulContent == true` *and* `error` is transient (see
    ///     ``isTransient(_:)``), the dialog is prefixed with a sentence
    ///     describing what was accomplished before the failure.
    /// - Returns: The spoken / on-screen dialog string.  May be empty
    ///   for ``AgentError/permissionBypassAttempt`` which is never
    ///   surfaced to the user.
    public static func dialog(for error: AgentError, partial: PartialState? = nil) -> String {
        let base = baseDialog(for: error)

        // Partial-state augmentation (§10.2 rule 2).
        guard
            let partial,
            partial.hasUsefulContent,
            isTransient(error),
            !base.isEmpty
        else {
            return base
        }

        return prepend(progress: partial, to: base)
    }

    // MARK: - Base variant copy (§10.1)

    /// Per-variant dialog **without** partial-state augmentation.
    /// Factored out so augmentation logic stays isolated.
    private static func baseDialog(for error: AgentError) -> String {
        switch error {
        case .networkUnreachable:
            return "I can't reach the network right now. Want to try again?"

        case .apiQuotaExceeded:
            return "The AI service hit its limit. Check your API settings."

        case .apiKeyMissing:
            return "Open AI Agent and add your Gemini API key."

        case .apiAuthFailed:
            return "AI service rejected the key. Check the app's settings."

        case .llmRefused:
            // NB: `reason` is logged by the caller via `AgentError.message`
            // and never exposed to the user (§10.2).
            return "I can't help with that request."

        case .toolInternalError(let tool, _):
            return "Something went wrong while \(toolActionVerb(tool: tool)). The app has the details."

        case .toolTimeout(let tool):
            return "That \(toolActionVerb(tool: tool)) took too long. Want me to try a quicker version?"

        case .permissionDenied:
            return "Okay, skipping that. I'll try without."

        case .permissionBypassAttempt:
            // Deliberately empty — never shown, internal-only.
            return ""

        case .siriCeilingReached:
            return "I'm on it — watch the Dynamic Island. I'll let you know when done."

        case .handoffFailed:
            return "I got interrupted — ask me again and I'll pick up."

        case .userCancelled:
            return "Stopped."
        }
    }

    // MARK: - Transient-error classification

    /// Whether `error` is a transient failure that benefits from
    /// partial-progress context in the dialog.  Mirrors the spec §10.2
    /// rule: `.networkUnreachable`, `.toolInternalError`,
    /// `.toolTimeout`, `.handoffFailed`.
    ///
    /// Exposed as an internal helper so tests can pin the exact set.
    static func isTransient(_ error: AgentError) -> Bool {
        switch error {
        case .networkUnreachable,
             .toolInternalError,
             .toolTimeout,
             .handoffFailed:
            return true
        case .apiQuotaExceeded, .apiKeyMissing, .apiAuthFailed,
             .llmRefused, .permissionDenied, .permissionBypassAttempt,
             .siriCeilingReached, .userCancelled:
            return false
        }
    }

    // MARK: - Partial-state prepend

    /// Build the "I found X but Y" sentence.
    ///
    /// The `base` dialog starts with a capital letter; we lower-case
    /// the first character when inlining it after the "but" clause so
    /// the joined sentence reads naturally.
    private static func prepend(progress partial: PartialState, to base: String) -> String {
        let progressClause = progressClause(for: partial)
        let suffix = decapitalisedFirstSentence(base)
        return "\(progressClause) but \(suffix)"
    }

    /// Produce the leading "I found X" / "I <last action>" clause.
    private static func progressClause(for partial: PartialState) -> String {
        if !partial.responseText.isEmpty {
            let trimmed = partial.responseText.trimmingCharacters(in: .whitespacesAndNewlines)
            // Strip trailing punctuation so we can attach "but …".
            return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        }
        if let action = partial.lastCompletedAction, !action.isEmpty {
            return action.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        }
        // `hasUsefulContent` guarantees we don't reach here, but
        // fall back conservatively.
        return "I made some progress"
    }

    /// Lower-case the first character of `text` so it flows after
    /// "but".  Preserves the rest of the casing.
    private static func decapitalisedFirstSentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    // MARK: - Tool-action verb helper

    /// Minimal per-tool action-verb lookup.
    ///
    /// The canonical source for this mapping will live in
    /// `IntentCopy.actionVerb(for:)` (Wave 1 Agent E, Intents module).
    /// Until that module lands we keep a local table covering the
    /// 12-tool schema set and fall back to a humanised form of the
    /// tool name for anything unrecognised.
    ///
    /// - Parameter tool: Tool identifier (e.g. `"search_files"`).
    /// - Returns: A verb phrase suitable for "Something went wrong
    ///   while <phrase>." sentence construction (e.g. "searching your
    ///   files").
    static func toolActionVerb(tool: String) -> String {
        switch tool {
        case "search_files":
            return "searching your files"
        case "read_file":
            return "reading the file"
        case "write_file":
            return "writing the file"
        case "browse_web":
            return "searching the web"
        case "create_note":
            return "creating the note"
        case "read_note":
            return "reading the note"
        case "update_note":
            return "updating the note"
        case "list_calendar_events":
            return "checking your calendar"
        case "create_calendar_event":
            return "adding the event"
        case "list_contacts":
            return "looking up contacts"
        case "list_reminders":
            return "checking your reminders"
        case "create_reminder":
            return "creating the reminder"
        default:
            return humanise(toolIdentifier: tool)
        }
    }

    /// Fallback humaniser: `"some_tool_name"` → `"running some tool name"`.
    private static func humanise(toolIdentifier tool: String) -> String {
        let parts = tool
            .split(whereSeparator: { $0 == "_" || $0 == "-" })
            .map(String.init)
        guard !parts.isEmpty else { return "running that tool" }
        return "running " + parts.joined(separator: " ")
    }
}
