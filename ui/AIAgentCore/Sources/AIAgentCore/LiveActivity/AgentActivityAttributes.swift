//
//  AgentActivityAttributes.swift
//  AIAgentCore — LiveActivity module (Wave 1 Agent D)
//
//  `ActivityAttributes`-conforming type that describes the Live
//  Activity shown on the Lock Screen + Dynamic Island once a Siri
//  session has escalated to the main app at T=8s (spec §4.6).
//
//  The UI surface (lock screen view + dynamic island regions) lives
//  in the Widget target — `ui/AIAgentWidget/AgentLiveActivityWidget.swift`
//  — and is wired in Wave 3.  This file owns only the data contract.
//
//  Module layout
//  -------------
//  * ``AgentActivityAttributes``        — static attributes (immutable
//                                         for the lifetime of the
//                                         Activity: session ID + original
//                                         query).
//  * ``AgentActivityAttributes/ContentState`` — per-update dynamic state
//                                         streamed into the Activity by
//                                         `Activity.update(...)`.
//  * ``ActivityStatus``                 — simplified mirror of the
//                                         Progress module's `SessionStatus`,
//                                         flattened into a string-raw enum
//                                         so it stays `Hashable` (required
//                                         by ``ActivityAttributes.ContentState``).
//
//  ActivityKit is iOS 16.1+.  The package targets iOS 17, so the
//  import is unconditionally available — but to keep the file usable
//  in macOS-only test hosts during Wave 1, the ActivityKit-specific
//  conformance is gated behind `#if canImport(ActivityKit)`.  When
//  ActivityKit is not available the type still compiles and tests as
//  a plain `Codable` / `Hashable` value.
//

import Foundation

#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - ActivityStatus

/// Simplified mirror of the Progress module's ``SessionStatus``,
/// tailored for Live Activity rendering.
///
/// ``SessionStatus`` carries associated values (permission prompts,
/// suspend reasons, archive reasons) that the Activity surface
/// doesn't need.  The Activity's ``ContentState`` only cares about
/// *which phase* the session is in; richer detail flows through the
/// sibling ``AgentActivityAttributes/ContentState/currentAction``,
/// ``AgentActivityAttributes/ContentState/activeToolName`` and
/// ``AgentActivityAttributes/ContentState/needsPermissionPromptID``
/// fields.
///
/// The raw-value strings are stable persistence identifiers and
/// MUST NOT change — once a Live Activity is started they may be
/// re-encoded by the system on every update.
public enum ActivityStatus: String, Codable, Hashable, Sendable, CaseIterable {
    /// Activity just started; engine hasn't produced an event yet.
    case initializing
    /// LLM is thinking — no tool running, no text streaming.
    case thinking
    /// A tool call is in flight (`activeToolName` populated).
    case toolRunning
    /// A permission prompt is blocking progress; the Activity shows a
    /// "Continue in app" affordance that deep-links via
    /// `OpenAgentIntent`.
    case awaitingPermission
    /// LLM is streaming the final response.
    case responding
    /// Work finished successfully; Activity should dismiss shortly.
    case complete
    /// Work was cancelled (by user or system).
    case cancelled
    /// Work failed.  The sibling response text carries the composed
    /// error message.
    case failed
}

// MARK: - AgentActivityAttributes

/// Static attributes for the Live Activity representing an in-flight
/// Siri agent session.
///
/// `ActivityAttributes` values are immutable for the lifetime of an
/// Activity — only the nested ``ContentState`` is updated.  So we
/// stuff here exactly the fields the UI layer needs but which never
/// change: the ``sessionID`` (used by Live Activity buttons to
/// invoke `OpenAgentIntent` / `CancelAgentTaskIntent`) and the
/// ``originalQuery`` (rendered in the banner header).
///
/// When `ActivityKit` is unavailable (e.g. macOS tests), this type
/// still compiles as a plain `Codable` / `Hashable` / `Sendable`
/// value.  The `ActivityAttributes` conformance is only added on
/// platforms where the framework is present.
public struct AgentActivityAttributes: Codable, Hashable, Sendable {

    /// Identifier of the underlying `SiriSession`.  Buttons embedded
    /// in the Activity UI (`OpenAgentIntent`, `CancelAgentTaskIntent`)
    /// use this to target the correct engine instance.
    public let sessionID: UUID

    /// The user's original natural-language query, used as the
    /// banner header and as a reminder in the Dynamic Island expanded
    /// region.
    public let originalQuery: String

    /// Memberwise initialiser.
    ///
    /// - Parameters:
    ///   - sessionID: Underlying session ID.
    ///   - originalQuery: The user's original query text.
    public init(sessionID: UUID, originalQuery: String) {
        self.sessionID = sessionID
        self.originalQuery = originalQuery
    }

    /// Dynamic state streamed into the Activity by
    /// `Activity.update(using:)` on every `ProgressStore` flush.
    ///
    /// All fields must be `Codable` + `Hashable` per the
    /// `ActivityAttributes.ContentState` requirement (the system
    /// diffs state values to decide whether to push a new frame).
    public struct ContentState: Codable, Hashable, Sendable {

        /// Coarse lifecycle phase of the session.  Mapped from
        /// ``SessionStatus`` by the Progress module's Activity
        /// observer.
        public let status: ActivityStatus

        /// Short "what is the agent doing right now" status line —
        /// e.g. `"Finding your resume…"`.  Rendered as the Activity's
        /// primary label.
        public let currentAction: String

        /// Accumulated assistant response text at the latest flush.
        /// The Widget UI typically truncates this to 2–3 lines.
        public let responseText: String

        /// Name of the tool currently executing, if any.  Used by the
        /// Dynamic Island leading region to pick an SF Symbol.
        public let activeToolName: String?

        /// Optional human-readable summary of what the active tool is
        /// doing — mirrors the Progress module's
        /// ``ToolProgress/lastDetail``.
        public let activeToolSummary: String?

        /// If a permission prompt is blocking progress, the ID of the
        /// active `PermissionReason`.  The Widget uses this to decide
        /// whether to show the "Continue in app" affordance.  `nil`
        /// when no prompt is active.
        public let needsPermissionPromptID: UUID?

        /// Optional 0.0–1.0 progress fraction for determinate work
        /// (bulk tool calls, long-running downloads).  `nil` when the
        /// progress is indeterminate — the Widget then renders a
        /// spinner.
        public let progressFraction: Double?

        /// Memberwise initialiser.
        ///
        /// - Parameters:
        ///   - status: Coarse lifecycle phase.
        ///   - currentAction: Short "doing right now" label.
        ///   - responseText: Accumulated response text.
        ///   - activeToolName: Tool currently running, if any.
        ///   - activeToolSummary: Last status line from the active tool.
        ///   - needsPermissionPromptID: `PermissionReason.id` if a
        ///     permission prompt is active, otherwise `nil`.
        ///   - progressFraction: `0.0`…`1.0` determinate progress, or
        ///     `nil` for indeterminate.
        public init(
            status: ActivityStatus,
            currentAction: String,
            responseText: String,
            activeToolName: String? = nil,
            activeToolSummary: String? = nil,
            needsPermissionPromptID: UUID? = nil,
            progressFraction: Double? = nil
        ) {
            self.status = status
            self.currentAction = currentAction
            self.responseText = responseText
            self.activeToolName = activeToolName
            self.activeToolSummary = activeToolSummary
            self.needsPermissionPromptID = needsPermissionPromptID
            self.progressFraction = progressFraction
        }
    }
}

#if canImport(ActivityKit) && os(iOS)
// Gated ActivityKit conformance — `ActivityAttributes` itself is
// declared `@available(macOS, unavailable)` / `(tvOS, unavailable)` /
// `(watchOS, unavailable)` in ActivityKit, so we must gate on
// `os(iOS)` in addition to `canImport`.  The data shape above is
// identical on platforms without ActivityKit, so tests on macOS
// hosts can still round-trip the values.
extension AgentActivityAttributes: ActivityAttributes {}
#endif
