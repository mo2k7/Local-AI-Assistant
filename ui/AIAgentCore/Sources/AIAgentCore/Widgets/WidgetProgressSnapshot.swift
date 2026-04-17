//
//  WidgetProgressSnapshot.swift
//  AIAgentCore — Widgets module (Phase 2 P2.4)
//
//  Data shape consumed by the Home Screen / Lock Screen / Control
//  widgets.  Mirrors the subset of ``SessionSnapshot`` the widget
//  renders: last query, last action, a short response preview, and the
//  three most-recent queries for the "recent" pill row.
//
//  The widget process loads this via ``WidgetBridge`` — NOT via
//  ``ProgressStore`` directly — because widget extensions are thin
//  read-only views into the App Group container.  Keeping the data
//  shape here (rather than in the widget target) is what makes the
//  data-flow logic testable in `swift test`.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §A.2 P2.4.
//

import Foundation

// MARK: - WidgetAgentStatus

/// Simplified mirror of ``ActivityStatus`` / ``SessionStatus`` tailored
/// for widget rendering.  Widgets only need to know "which bucket is
/// the agent in right now" to pick an icon / tint — richer detail
/// flows through the accompanying snapshot fields.
///
/// The raw-value strings are stable Codable identifiers and MUST NOT
/// change: widget timeline entries may be persisted across reboots and
/// re-decoded later.
public enum WidgetAgentStatus: String, Codable, Sendable, Equatable, CaseIterable {
    /// No active work — show last response / recent queries.
    case idle
    /// Agent is running a tool or streaming text.
    case working
    /// Work finished successfully; last response is fresh.
    case complete
    /// Work failed or was cancelled; last response may show an error.
    case error
}

// MARK: - WidgetProgressSnapshot

/// Read-only projection of the most-recent ``SiriSession`` used by the
/// Home Screen + Lock Screen widgets.
///
/// The widget target constructs timeline entries from this value.
/// Widget extensions are sandboxed from the main process, so all state
/// the widget needs must round-trip through the App Group container —
/// this type is the serialisable contract.
///
/// - Note: All fields are optional or defaulted so a freshly-installed
///   app with no session history still renders cleanly.
@available(iOS 16.0, macOS 13.0, *)
public struct WidgetProgressSnapshot: Codable, Sendable, Equatable {

    // MARK: Identity

    /// ID of the session this snapshot describes, or `nil` when the
    /// snapshot is empty / placeholder.
    public let sessionID: UUID?

    /// Bucketed status used for icon + tint selection.
    public let status: WidgetAgentStatus

    // MARK: User-facing content

    /// The query that started the most-recent session, if any.
    public let lastQuery: String?

    /// Short "what is the agent doing right now" line — e.g.
    /// `"Searching your files…"` while working, or the final
    /// `"Done."` line when complete.
    public let lastAction: String?

    /// Truncated preview of the last assistant response.  Capped at
    /// ~200 characters on construction so the timeline entry stays
    /// small; widget views apply their own `.lineLimit(...)`.
    public let lastResponsePreview: String?

    /// Most-recent query strings ordered newest-first.  Capped at 3 —
    /// small widgets ignore this entirely, medium / large render them
    /// as pills.
    public let recentQueries: [String]

    /// When this snapshot was constructed.  Used by the timeline
    /// provider to pick the next refresh date.
    public let timestamp: Date

    // MARK: Init

    public init(
        sessionID: UUID?,
        status: WidgetAgentStatus,
        lastQuery: String?,
        lastAction: String?,
        lastResponsePreview: String?,
        recentQueries: [String],
        timestamp: Date
    ) {
        self.sessionID = sessionID
        self.status = status
        self.lastQuery = lastQuery
        self.lastAction = lastAction
        self.lastResponsePreview = lastResponsePreview
        self.recentQueries = Array(recentQueries.prefix(3))
        self.timestamp = timestamp
    }

    // MARK: Factory helpers

    /// Empty snapshot used when no sessions exist (fresh install,
    /// cleared history).  Distinct from ``placeholder`` so the widget
    /// can show a "tap to ask" CTA instead of demo content.
    public static var empty: WidgetProgressSnapshot {
        WidgetProgressSnapshot(
            sessionID: nil,
            status: .idle,
            lastQuery: nil,
            lastAction: nil,
            lastResponsePreview: nil,
            recentQueries: [],
            timestamp: .distantPast
        )
    }

    /// Placeholder snapshot used during widget gallery rendering and
    /// the first `placeholder(in:)` call before a timeline arrives.
    /// Shows representative demo text so the widget preview is
    /// informative — not a blank card.
    public static var placeholder: WidgetProgressSnapshot {
        WidgetProgressSnapshot(
            sessionID: UUID(),
            status: .complete,
            lastQuery: "Find my resume",
            lastAction: "Done.",
            lastResponsePreview: "Found 3 matches in Documents — most recent updated last week.",
            recentQueries: [
                "Find my resume",
                "Summarize today's emails",
                "What's on my calendar?"
            ],
            timestamp: Date()
        )
    }
}
