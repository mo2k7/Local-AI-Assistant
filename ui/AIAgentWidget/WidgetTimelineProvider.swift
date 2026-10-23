//
//  WidgetTimelineProvider.swift
//  AIAgentWidget
//
//  Timeline provider for Home Screen and Lock Screen widgets.
//
//  Phase 2 P2.4 — Widget integration refresh:
//  entries now carry a `WidgetProgressSnapshot`-shaped payload that
//  reflects real-time agent state (recent queries, last response,
//  active tool, status bucket).  The data flow logic (snapshot
//  construction + next-update scheduling) is tested in AIAgentCore's
//  WidgetsTests — see `WidgetBridge.swift` / `WidgetProgressSnapshot.swift`
//  under `ui/AIAgentCore/Sources/AIAgentCore/Widgets/`.
//
//  The widget target does not currently link AIAgentCore as a module
//  (it would require adding a framework dependency + the
//  `group.com.aiagent` App Group entitlement), so this file carries a
//  widget-local mirror of the canonical snapshot shape.  The mirror
//  stays bit-for-bit aligned with the Core type; when the widget
//  target is migrated to link AIAgentCore we drop this mirror and
//  import the real one.
//

import WidgetKit
import Foundation

// MARK: - Widget-local mirror of WidgetAgentStatus

/// Widget-local mirror of ``AIAgentCore.WidgetAgentStatus``.
///
/// - Important: raw values MUST match the Core type so a future
///   migration to `import AIAgentCore` is source-compatible.
enum WidgetAgentStatus: String, Codable, Sendable {
    case idle, working, complete, error
}

// MARK: - Widget-local mirror of WidgetProgressSnapshot

/// Widget-local mirror of ``AIAgentCore.WidgetProgressSnapshot``.
///
/// Sourced from `AppGroupStorage.shared` (legacy `group.com.aiagent.shared`
/// suite) in the interim until the widget target links AIAgentCore and
/// the `group.com.aiagent` entitlement is added.
struct WidgetProgressSnapshot: Sendable, Equatable {
    let sessionID: UUID?
    let status: WidgetAgentStatus
    let lastQuery: String?
    let lastAction: String?
    let lastResponsePreview: String?
    let recentQueries: [String]
    let timestamp: Date

    static var empty: WidgetProgressSnapshot {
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

    static var placeholder: WidgetProgressSnapshot {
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

    /// Read the most-recent widget snapshot from the legacy App Group
    /// store.  Mirrors the shape of `WidgetBridge.snapshot(...)` in
    /// AIAgentCore; see the canonical definition + tests there.
    static func fromAppGroup(
        storage: AppGroupStorage = .shared,
        now: Date = Date()
    ) -> WidgetProgressSnapshot {
        let recents = storage.recentQueries
        let lastQuery = recents.first

        // Derive a bucketed status from the legacy flags.
        let status: WidgetAgentStatus
        if storage.agentIsExecuting {
            status = .working
        } else if storage.siriHasError {
            status = .error
        } else if storage.lastResponse?.isEmpty == false {
            status = .complete
        } else {
            status = .idle
        }

        // "Last action" prefers the currently-executing tool name,
        // falling back to a static "Done." when the session completed.
        let lastAction: String?
        if storage.agentIsExecuting, let toolName = storage.currentToolName, !toolName.isEmpty {
            lastAction = humanAction(for: toolName)
        } else if status == .complete {
            lastAction = "Done."
        } else if status == .error {
            lastAction = storage.siriErrorMessage ?? "Something went wrong."
        } else {
            lastAction = nil
        }

        let preview = storage.lastResponse
            .flatMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if trimmed.count <= 200 { return trimmed }
                return String(trimmed.prefix(200)) + "…"
            }

        return WidgetProgressSnapshot(
            sessionID: nil, // legacy store doesn't carry session IDs
            status: status,
            lastQuery: lastQuery,
            lastAction: lastAction,
            lastResponsePreview: preview,
            recentQueries: Array(recents.prefix(3)),
            timestamp: storage.lastQueryTime ?? now
        )
    }

    /// Map tool identifiers into the same short human-readable action
    /// lines `ProgressStore.actionLine(...)` produces for Siri Live
    /// Activities.  Keeps the widget's "last action" text consistent
    /// with what the user sees in the Dynamic Island.
    private static func humanAction(for toolName: String) -> String {
        switch toolName {
        case "files":                return "Working on your files…"
        case "browser", "web_search": return "Looking online…"
        case "create_note":          return "Jotting that down…"
        case "open_file":            return "Opening file…"
        default:                     return "Working on it…"
        }
    }
}

// MARK: - Timeline refresh hints

/// Widget-local mirror of `WidgetBridge.nextUpdateDate(...)`.
/// Intervals MUST match the canonical definition in AIAgentCore.
enum WidgetRefreshPolicy {
    static let workingInterval: TimeInterval = 30
    static let idleInterval: TimeInterval = 30 * 60
    static let completeInterval: TimeInterval = 5 * 60
    static let errorInterval: TimeInterval = 2 * 60

    static func nextUpdateDate(
        for snapshot: WidgetProgressSnapshot,
        referenceDate: Date = Date()
    ) -> Date {
        let interval: TimeInterval
        switch snapshot.status {
        case .working:  interval = workingInterval
        case .idle:     interval = idleInterval
        case .complete: interval = completeInterval
        case .error:    interval = errorInterval
        }
        return referenceDate.addingTimeInterval(interval)
    }
}

// MARK: - Timeline Entry

/// Data snapshot for a single widget timeline entry.
///
/// The legacy `recentQueries` / `lastResponse` properties are kept as
/// computed mirrors so any existing call-sites in the widget views
/// keep working — they now pull from the Progress-aware `snapshot`.
struct AgentWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetProgressSnapshot

    var recentQueries: [String] { snapshot.recentQueries }
    var lastResponse: String? { snapshot.lastResponsePreview }
}

// MARK: - Timeline Provider

/// Provides timeline entries for the AI Agent Home Screen widget.
/// Refresh cadence is driven by `WidgetRefreshPolicy` so working
/// sessions update quickly and idle widgets back off gracefully.
struct AgentTimelineProvider: TimelineProvider {
    typealias Entry = AgentWidgetEntry

    func placeholder(in context: Context) -> AgentWidgetEntry {
        AgentWidgetEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (AgentWidgetEntry) -> Void) {
        let snapshot = WidgetProgressSnapshot.fromAppGroup()
        let entry = AgentWidgetEntry(date: .now, snapshot: snapshot)
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgentWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetProgressSnapshot.fromAppGroup(now: now)
        let entry = AgentWidgetEntry(date: now, snapshot: snapshot)
        let refreshDate = WidgetRefreshPolicy.nextUpdateDate(for: snapshot, referenceDate: now)
        let timeline = Timeline(entries: [entry], policy: .after(refreshDate))
        completion(timeline)
    }
}
