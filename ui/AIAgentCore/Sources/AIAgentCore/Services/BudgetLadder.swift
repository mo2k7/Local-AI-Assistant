//
//  BudgetLadder.swift
//  AIAgentCore — Services module (Wave 3 Agent H)
//
//  The 5-milestone budget ladder from spec §4.2 reified as pure
//  predicates.  ``SiriAgentEngine`` consults these static helpers on
//  every tick of its budget-watch task to decide whether to inject a
//  `.thinking` event, escalate to the main app, or hard-cut.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §4.2.
//

import Foundation

/// Pure, stateless predicates that encode the 5-milestone Siri budget.
///
/// The values live as `static` constants so tests can pin them without
/// reaching into engine internals.  All times are in seconds from the
/// engine-start moment (T=0).
public enum BudgetLadder {

    // MARK: - Milestones (§4.2)

    /// T=3s — liveness probe.  If the engine hasn't emitted any event
    /// by this point, it should inject a `.thinking` so the Siri
    /// snippet shows activity rather than a stalled header.
    public static let livenessProbeAt: TimeInterval = 3.0

    /// T=5s — heartbeat.  When ``shouldPreferEarlyExit(elapsed:lastProgressAt:)``
    /// later returns `true`, the engine flips its internal "prefer an
    /// early useful partial answer over a perfect full answer" flag.
    public static let heartbeatAt: TimeInterval = 5.0

    /// T=8s — escalation point.  The engine captures a
    /// ``HandoffSnapshot``, calls ``HandoffCoordinator/escalate(sessionID:snapshot:)``,
    /// and returns an escalated/suspended outcome so Siri sees a
    /// dialog before the 10 s hard cut.
    public static let escalationAt: TimeInterval = 8.0

    /// T=10s — hard return to Siri.  The engine force-exits its stream
    /// consumption and produces a fallback dialog; any in-flight work
    /// is either migrated (escalation succeeded) or suspended.
    public static let hardCutAt: TimeInterval = 10.0

    /// T=12s — Siri's hard kill.  Never reached under normal flow;
    /// exposed only so telemetry can flag the diagnostic if it is.
    public static let siriCeilingAt: TimeInterval = 12.0

    // MARK: - Predicates

    /// Whether the engine should flip to "prefer early exit" — i.e.
    /// stop waiting for a complete answer and return whatever partial
    /// progress exists.
    ///
    /// Fires only after ``heartbeatAt`` (T=5s) *and* when the last
    /// progress event is at least 2 s stale.
    ///
    /// - Parameters:
    ///   - elapsed: Seconds since engine start.
    ///   - lastProgressAt: Seconds (from engine start) at which the
    ///     last observable progress event was emitted.  `nil` means
    ///     *no* progress event has fired yet.
    public static func shouldPreferEarlyExit(
        elapsed: TimeInterval,
        lastProgressAt: TimeInterval?
    ) -> Bool {
        guard elapsed >= heartbeatAt else { return false }
        // No progress at all after heartbeat → definitely prefer early
        // exit (we're already stalled).
        guard let last = lastProgressAt else { return true }
        return (elapsed - last) >= 2.0
    }

    /// Whether the engine should escalate to the main app at T=8s.
    ///
    /// Returns `true` only when time is up *and* the session is not
    /// already complete.  Any completed stream short-circuits
    /// escalation entirely — no point migrating work that's done.
    public static func shouldEscalate(
        elapsed: TimeInterval,
        isComplete: Bool
    ) -> Bool {
        return elapsed >= escalationAt && !isComplete
    }

    /// Whether the engine must hard-cut back to Siri at T=10s.
    ///
    /// Hard cut is independent of completion state — if we are still
    /// executing at 10s, Siri will kill us at 12s anyway; a clean exit
    /// with a fallback dialog preserves UX.
    public static func shouldHardCut(elapsed: TimeInterval) -> Bool {
        return elapsed >= hardCutAt
    }
}
