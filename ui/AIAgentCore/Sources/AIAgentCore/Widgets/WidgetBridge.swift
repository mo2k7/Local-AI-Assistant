//
//  WidgetBridge.swift
//  AIAgentCore — Widgets module (Phase 2 P2.4)
//
//  Read-side adapter between ``AppGroupBridge`` and the widget target.
//  Pulls the most-recent ``SiriSession`` out of App Group storage and
//  projects it into a ``WidgetProgressSnapshot`` tuned for widget
//  rendering.
//
//  Widget extensions can't link this module's XCTest target, so all
//  the data-flow logic lives here in `AIAgentCore` where it can be
//  unit-tested; the widget target becomes a thin consumer that just
//  calls ``WidgetBridge/snapshot(storage:)``.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §A.2 P2.4.
//

import Foundation

// MARK: - WidgetBridge

/// Stateless helper that converts the most-recent persisted session
/// into a ``WidgetProgressSnapshot``, plus a timeline-refresh hint
/// tuned to the session's status.
///
/// - Important: This type does NOT observe Darwin notifications — the
///   widget process is short-lived and WidgetKit reloads timelines on
///   its own schedule.  We only give WidgetKit a hint via
///   ``nextUpdateDate(for:)``.
@available(iOS 16.0, macOS 13.0, *)
public enum WidgetBridge {

    // MARK: Refresh intervals (seconds)

    /// Refresh cadence while a session is actively working.  Short
    /// enough that the widget feels live, long enough to stay within
    /// WidgetKit's per-day refresh budget.
    public static let workingRefreshInterval: TimeInterval = 30

    /// Refresh cadence when no work is in flight.  Widgets with
    /// no visible state change rarely need faster updates — WidgetKit
    /// will also force refresh on user interaction.
    public static let idleRefreshInterval: TimeInterval = 30 * 60

    /// Refresh cadence just after completion so the "Done." banner
    /// stays visible for a while before the widget transitions back
    /// to its idle layout.
    public static let completeRefreshInterval: TimeInterval = 5 * 60

    /// Refresh cadence after an error — somewhere between working
    /// and complete so the user sees the state resolve quickly if a
    /// retry lands.
    public static let errorRefreshInterval: TimeInterval = 2 * 60

    // MARK: Snapshot

    /// Read the most-recent session snapshot from App Group storage.
    ///
    /// - Parameter storage: optional storage override (tests pass
    ///   an ``InMemoryAppGroupStorage``).  When `nil`, the shared
    ///   App Group UserDefaults suite is used.
    /// - Returns: a ``WidgetProgressSnapshot`` describing the most
    ///   recently-updated session, or ``WidgetProgressSnapshot/empty``
    ///   when no sessions are persisted.
    public static func snapshot(storage: AppGroupStorage? = nil) -> WidgetProgressSnapshot {
        let bridge: AppGroupBridge
        if let storage {
            bridge = AppGroupBridge(storage: storage)
        } else {
            bridge = AppGroupBridge.shared
        }
        return snapshot(bridge: bridge)
    }

    /// Same as ``snapshot(storage:)`` but takes a pre-built bridge so
    /// the widget target can inject the process-wide shared instance
    /// without allocating a new wrapper on every timeline call.
    public static func snapshot(bridge: AppGroupBridge) -> WidgetProgressSnapshot {
        // `allSessions()` is sorted ascending by `lastUpdated`, so the
        // last element is the most-recently-updated session.
        let sessions = bridge.allSessions()
        guard let latest = sessions.last else {
            return .empty
        }

        // Recent queries: walk newest-first across up to three most
        // recently-updated sessions, pulling each session's
        // originalQuery.  Empty queries (the zero-value placeholder
        // `ProgressStore` uses on `apply(...)` with no active session)
        // are filtered out.
        let recentQueries: [String] = sessions
            .reversed()
            .prefix(8)
            .map(\.originalQuery)
            .filter { !$0.isEmpty }

        // Deduplicate preserving order — a session that was resumed
        // may appear twice.
        var seen: Set<String> = []
        let dedupedRecents = recentQueries.filter { query in
            if seen.contains(query) { return false }
            seen.insert(query)
            return true
        }

        return WidgetProgressSnapshot(
            sessionID: latest.id,
            status: widgetStatus(for: latest.status),
            lastQuery: latest.originalQuery.isEmpty ? nil : latest.originalQuery,
            lastAction: latest.currentAction.isEmpty ? nil : latest.currentAction,
            lastResponsePreview: truncatedPreview(of: latest.responseText),
            recentQueries: Array(dedupedRecents.prefix(3)),
            timestamp: latest.lastUpdated
        )
    }

    // MARK: Timeline refresh

    /// Next-update hint for the widget timeline provider.  The widget
    /// provider passes this to `Timeline(entries:policy: .after(...))`.
    ///
    /// - Parameter snapshot: the snapshot just returned from
    ///   ``snapshot(storage:)``.  The refresh interval is chosen
    ///   based on the snapshot's status.
    /// - Returns: the earliest date at which the snapshot should be
    ///   considered stale.
    public static func nextUpdateDate(for snapshot: WidgetProgressSnapshot) -> Date {
        nextUpdateDate(for: snapshot, referenceDate: Date())
    }

    /// Same as ``nextUpdateDate(for:)`` but with an injectable
    /// reference date for deterministic tests.
    public static func nextUpdateDate(
        for snapshot: WidgetProgressSnapshot,
        referenceDate: Date
    ) -> Date {
        let interval: TimeInterval
        switch snapshot.status {
        case .working:
            interval = workingRefreshInterval
        case .idle:
            interval = idleRefreshInterval
        case .complete:
            interval = completeRefreshInterval
        case .error:
            interval = errorRefreshInterval
        }
        return referenceDate.addingTimeInterval(interval)
    }

    // MARK: - Helpers

    /// Fold ``SessionStatus`` into the 4-case widget bucket.
    static func widgetStatus(for status: SessionStatus) -> WidgetAgentStatus {
        switch status {
        case .idle:
            return .idle
        case .executing, .resuming:
            return .working
        case .awaitingPermission:
            // Awaiting-permission is still "working" from the widget's
            // point of view: a tap into the app will resolve it.
            return .working
        case .suspended:
            // Suspended sessions are paused but not failed; widget
            // shows them as idle so the user sees last response
            // rather than a scary error banner.
            return .idle
        case .complete, .archived:
            return .complete
        case .aborted:
            return .error
        }
    }

    /// 200-character truncation (plus ellipsis) for the response
    /// preview.  Widgets have hard size budgets — longer strings
    /// waste bytes in the timeline entry encoding.
    static func truncatedPreview(of text: String, limit: Int = 200) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= limit { return trimmed }
        let prefix = trimmed.prefix(limit)
        return String(prefix) + "…"
    }
}
