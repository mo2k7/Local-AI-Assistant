//
//  AgentActivityContentState.swift
//  AIAgentCore — LiveActivity module (Wave 1 Agent D)
//
//  Factory helpers for ``AgentActivityAttributes/ContentState``.
//
//  These helpers take primitive parameters (strings, UUIDs, doubles)
//  rather than importing Progress-module session types.  This keeps
//  the LiveActivity module's public API surface narrow and avoids
//  tangling the two modules — the Progress module's Activity
//  observer is responsible for mapping a ``SessionSnapshot`` onto
//  these primitives.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §4.6.
//

import Foundation

public extension AgentActivityAttributes.ContentState {

    /// Content state for a freshly started Activity that has not yet
    /// observed any engine events.
    ///
    /// Produces a state with ``ActivityStatus/initializing`` phase and
    /// an empty action / response / tool metadata.  Intended as the
    /// `contentState:` argument to the very first
    /// `Activity<AgentActivityAttributes>.request(...)` call in the
    /// escalation path (spec §4.3 step 3).
    static func initial() -> Self {
        .init(
            status: .initializing,
            currentAction: "",
            responseText: "",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionPromptID: nil,
            progressFraction: nil
        )
    }

    /// Build a content state from primitive fields captured elsewhere.
    ///
    /// The Progress-module Activity observer calls this on every
    /// `ProgressStore` flush, passing values extracted from the
    /// session snapshot.  Primitives-only so the LiveActivity module
    /// stays decoupled from the Progress module's richer runtime
    /// types.
    ///
    /// - Parameters:
    ///   - sessionStatus: Coarse lifecycle phase mapped from
    ///     ``SessionStatus``.
    ///   - currentAction: Short "doing right now" label (e.g.
    ///     `"Finding your resume…"`).
    ///   - responseText: Accumulated assistant response text.
    ///   - activeToolName: Tool currently running, if any.
    ///   - activeToolSummary: Last status line from the active tool,
    ///     if any.
    ///   - needsPermissionID: `PermissionReason.id` when a permission
    ///     prompt is active; `nil` otherwise.
    ///   - progressFraction: `0.0`…`1.0` determinate progress, or `nil`
    ///     for indeterminate.  Defaults to `nil`.
    /// - Returns: A `ContentState` ready to hand to
    ///   `Activity.update(using:)`.
    static func from(
        sessionStatus: ActivityStatus,
        currentAction: String,
        responseText: String,
        activeToolName: String?,
        activeToolSummary: String?,
        needsPermissionID: UUID?,
        progressFraction: Double? = nil
    ) -> Self {
        .init(
            status: sessionStatus,
            currentAction: currentAction,
            responseText: responseText,
            activeToolName: activeToolName,
            activeToolSummary: activeToolSummary,
            needsPermissionPromptID: needsPermissionID,
            progressFraction: progressFraction
        )
    }
}
