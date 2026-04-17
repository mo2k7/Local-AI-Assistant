//
//  DispositionRouter.swift
//  AIAgentCore — Errors module (Wave 1 Agent C)
//
//  Decides how the agent session should transition in response to an
//  ``AgentError``.  This is the sole source of truth for "error →
//  session state" — the orchestrator applies the returned
//  ``SessionDisposition`` verbatim.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §10.3.
//
//  Forward-reference note
//  ----------------------
//  The Progress module (Wave 1 Agent A) already declares
//  ``SuspendReason`` and ``ArchiveReason`` in
//  `AIAgentCore/Progress/SiriSession.swift`.  Because both modules
//  compile into the same Swift module we reuse those types directly —
//  redeclaring them here would cause a name collision.
//
//  The remaining "bridge type" in this file is ``AbortReason``; no
//  other agent has claimed it yet.  When the orchestrator lands we may
//  unify these into a single `SessionDisposition` namespace — the
//  mapping below makes that migration mechanical.
//

import Foundation

// MARK: - Bridge types

/// Why the orchestrator must abort the session outright (no suspend,
/// no resume, no archive — hard stop with audit trail).
///
/// Currently only ``policyViolation`` — triggered by a permission
/// bypass attempt (§10.3).  Separate from ``ArchiveReason`` because
/// aborts imply a security event rather than a graceful wrap-up.
public enum AbortReason: String, Codable, Sendable, CaseIterable, Equatable {
    /// The permission-bypass detector fired.  The session is torn
    /// down, audit logger records a `permission_bypass_attempt`
    /// event, and no partial state is persisted.
    case policyViolation
}

// MARK: - SessionDisposition

/// The five-way decision the orchestrator makes when an error arrives.
///
/// Every ``AgentError`` maps to exactly one disposition — see
/// ``DispositionRouter/route(_:)``.
public enum SessionDisposition: Sendable, Equatable {

    /// Pause the session, keep its state around, offer to resume.  The
    /// carried ``SuspendReason`` feeds the Siri "I'll pick up"
    /// conversational-resume branch.
    case suspend(reason: SuspendReason)

    /// Keep executing — the error was recoverable in-band (e.g. a
    /// permission denial the LLM can work around).
    case continueExecuting

    /// Move the session to archived / history state.  User must open
    /// the main app to retry.
    case archive(reason: ArchiveReason)

    /// Session is alive but has migrated to the main app (Live
    /// Activity) — the Siri extension returns a completion dialog
    /// while work continues elsewhere.  Only emitted for
    /// ``AgentError/siriCeilingReached(partialState:)``.
    case remainExecuting

    /// Tear the session down immediately with no resume path.  Used
    /// only for security events — see ``AbortReason``.
    case abort(reason: AbortReason)
}

// MARK: - SuspendReason / ArchiveReason bridges

// `SuspendReason.from(_:)` and `ArchiveReason.needsUserConfiguration`,
// `.llmRefused`, `.userCancelled` already exist in the Progress module
// (`SiriSession.swift`).  We extend only the bits our router needs.

extension SuspendReason {
    /// Map a transient ``AgentError`` to the most faithful
    /// ``SuspendReason``.  Non-transient errors trigger a fatalError in
    /// debug builds — callers must gate via ``DispositionRouter/route(_:)``
    /// which performs exhaustive variant matching first.
    ///
    /// This lives in the Errors module rather than the Progress module
    /// so the `AgentError → SuspendReason` coupling stays with the
    /// Errors contract.
    public static func from(_ error: AgentError) -> SuspendReason {
        switch error {
        case .networkUnreachable:
            return .networkUnreachable
        case .toolInternalError, .toolTimeout:
            // The Progress module's SuspendReason surface does not
            // include a dedicated `toolFailure`; we bucket both into
            // `.timeout` because the user-visible effect (session
            // paused, "try again?") is identical.  When Progress
            // expands its enum we can split these.
            return .timeout
        case .handoffFailed:
            return .handoffFailed
        case .apiQuotaExceeded, .apiKeyMissing, .apiAuthFailed,
             .llmRefused, .permissionDenied, .permissionBypassAttempt,
             .siriCeilingReached, .userCancelled:
            // Caller bug — these aren't transient.  Fall back to a
            // benign reason so release builds don't crash.
            assertionFailure("SuspendReason.from called with non-transient \(error)")
            return .timeout
        }
    }
}

// MARK: - DispositionRouter

/// Maps ``AgentError`` values to ``SessionDisposition`` decisions.
/// Pure, stateless — safe to call from any thread.
///
/// Spec §10.3 defines the mapping authoritatively; this enum is a
/// one-to-one transliteration.  Exhaustive `switch` means any future
/// ``AgentError`` variant forces a deliberate decision here at compile
/// time.
public enum DispositionRouter {

    /// Route an error to its session disposition.
    ///
    /// - Parameter error: The error raised by the agent engine.
    /// - Returns: The lifecycle action the orchestrator must perform.
    public static func route(_ error: AgentError) -> SessionDisposition {
        switch error {

        // Transient — retry via conversational resume.
        case .networkUnreachable,
             .toolInternalError,
             .toolTimeout,
             .handoffFailed:
            return .suspend(reason: .from(error))

        // In-band recoverable.
        case .permissionDenied:
            return .continueExecuting

        // Needs user action in Settings / main app.
        case .apiKeyMissing, .apiAuthFailed, .apiQuotaExceeded:
            return .archive(reason: .needsUserConfiguration)

        case .llmRefused:
            return .archive(reason: .llmRefused)

        case .userCancelled:
            // Progress module's `ArchiveReason` names this `.cancelled`;
            // the spec text "archive(reason: .userCancelled)" refers to
            // the user-cancelled terminal state, which that bucket
            // represents here.
            return .archive(reason: .cancelled)

        // Work continues in the main app — Siri extension exits
        // cleanly with "I'm on it" dialog.
        case .siriCeilingReached:
            return .remainExecuting

        // Security event — hard abort.
        case .permissionBypassAttempt:
            return .abort(reason: .policyViolation)
        }
    }
}
