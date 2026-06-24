//
//  SiriAgentView.swift
//  AIAgentUI
//
//  Siri Interactive Snippet — display surface for AI Agent results.
//  Design-system pass: Agent Y (2026-04-17).
//
//  This view now has two initializers:
//
//  1. `SiriAgentView(sessionID:)` — the canonical path.  Subscribes to
//     `ProgressStoreObserver` for live, cross-process updates from the
//     `ProgressStore` (populated by `SiriAgentEngine` in either the
//     extension or the main app).  See spec §3.6.
//
//  2. `SiriAgentView(snapshot:)` — legacy initializer kept for
//     backward compatibility with the current intent implementations
//     (`AskAgentIntent`, `LaunchAgentIntent`, `SendQueryIntent`,
//     `ViewDocumentIntent`, `GrantFolderAccessIntent`).  Those intents
//     pass a frozen `AgentSnapshot` produced by the legacy
//     `SiriAgentEngine`.  Wave 5 swaps the intents over to the
//     observer-based path and this shim is retired.
//
//  ### Layout note (Agent Y pass)
//
//  Siri's `ShowsSnippetView` host renders the snippet inside its own
//  rounded, materialised frame.  The earlier revision wrapped the body
//  in a second `Color(.systemBackground)` + `cornerRadius(22)` shell —
//  that produced the "double-framed, funky layout" the user reported.
//  The body now paints on `.clear` and relies on the Siri host for the
//  outer shell.  Internal padding is preserved so the content breathes.
//
//  ### Interactive-button caveat (unchanged from legacy)
//
//  `Button(intent:)` does NOT work inside `ShowsSnippetView`.  Siri's
//  snippet host renders buttons visually but never dispatches taps to
//  App Intents.  The live observer path therefore uses `Link` for
//  follow-ups and relies on `PermissionCard`'s
//  `NotificationCenter`-based response channel for permission prompts.
//

#if os(iOS)

import SwiftUI
import AIAgentCore

/// Shared, non-isolated tool name formatter. Lives at file scope so both
/// `SiriAgentView` (@MainActor) and `SiriAgentEngine` (Sendable) can call
/// it without actor-isolation conflicts.
func siriToolDisplayName(_ name: String) -> String {
    switch name {
    case "search_files":       return "Searching files"
    case "read_document":      return "Reading document"
    case "browse_web":         return "Browsing web"
    case "manage_notes":       return "Managing notes"
    case "generate_image":     return "Generating image"
    case "open_item":          return "Opening item"
    case "read_screen":        return "Reading screen"
    case "create_directory":   return "Creating directory"
    case "grant_folder_access": return "Accessing folder"
    case "ai_agent":           return "AI Agent"
    default:                   return "Running \(name)"
    }
}

// MARK: - Display source (legacy snapshot vs live observer)

/// Flattened view-model shared by both initializers.  The `init(snapshot:)`
/// path fills this from `AgentSnapshot`; `init(sessionID:)` fills it on
/// every observer update.
///
/// NOTE: Legacy `AgentSnapshot` fields do not 1:1 match `SessionSnapshot`.
/// Specifically:
///   - `AgentSnapshot.status` is a 5-case enum; `SessionSnapshot.status`
///     is the 8-case `SessionStatus`.  We flatten both into the booleans
///     below.
///   - `AgentSnapshot.permissionPrompt` is a `PermissionPromptInfo`
///     (title/message/buttonTitle strings) while `SessionSnapshot`
///     carries a `PermissionReasonBridge` (tier-aware).  The flattened
///     model tracks both so the view can choose the richer card when
///     available.
private struct SiriDisplayState {
    var currentAction: String
    var responseText: String
    var hasError: Bool
    var errorMessage: String?
    var isExecuting: Bool
    var suggestedFollowUps: [String]

    /// Rich reason if available (from `SessionSnapshot.permissionPrompt`).
    var permissionReason: (any PermissionReasonProtocol)?

    /// Legacy prompt info when the intent is still using `AgentSnapshot`.
    var legacyPermissionPrompt: PermissionPromptInfo?

    /// Legacy document preview (only used by the snapshot path).
    var documentPreview: DocumentInfo?

    /// Current query text (snapshot path) or `originalQuery` (observer
    /// path).
    var currentQuery: String?

    /// Only the snapshot path knows whether the agent is idle vs
    /// working; observer-path derives this from the snapshot status.
    var isCompleted: Bool

    static var empty: SiriDisplayState {
        let empty: (any PermissionReasonProtocol)? = nil
        return SiriDisplayState(
            currentAction: "",
            responseText: "",
            hasError: false,
            errorMessage: nil,
            isExecuting: false,
            suggestedFollowUps: [],
            permissionReason: empty,
            legacyPermissionPrompt: nil,
            documentPreview: nil,
            currentQuery: nil,
            isCompleted: false
        )
    }
}

// MARK: - SiriAgentView

struct SiriAgentView: View {

    /// The session identifier used by the live-observer path.  When the
    /// view is constructed from a snapshot this is `nil` — we never
    /// spin up a `ProgressStoreObserver` in that case because the
    /// legacy engine does not write to `ProgressStore`.
    private let observedSessionID: UUID?

    /// Lazily constructed observer — present only on the observer path.
    /// Wrapped in `@State` so the lifetime matches the SwiftUI view,
    /// not the enclosing struct.
    @State private var observer: ProgressStoreObserver? = nil

    /// Snapshot carried into the view when the legacy intents fall
    /// through to `init(snapshot:)`.  `nil` for the observer path.
    private let legacySnapshot: AgentSnapshot?

    // MARK: Initializers

    /// Canonical init — subscribes to `ProgressStore` for live updates.
    ///
    /// Constructing the observer eagerly here (rather than lazily on
    /// `.task`) matches the Wave 1 Agent A spec: the observer's
    /// `init` wires the Darwin notification + polling fallback, which
    /// must be active before the first `body` eval so the initial
    /// snapshot is up to date.
    @available(iOS 17.0, *)
    init(sessionID: UUID) {
        self.observedSessionID = sessionID
        self.legacySnapshot = nil
        // `State(initialValue:)` constructs the observer in the main
        // actor isolation we're already in (caller is @MainActor by
        // virtue of being in a SwiftUI init).
        self._observer = State(initialValue: ProgressStoreObserver(sessionID: sessionID))
    }

    /// Legacy init — keeps every existing intent call site compiling.
    ///
    /// The body branches on which initializer was used; the snapshot
    /// path never touches the observer, and the observer path never
    /// touches the snapshot.
    init(snapshot: AgentSnapshot) {
        self.observedSessionID = nil
        self.legacySnapshot = snapshot
        self._observer = State(initialValue: nil)
    }

    // MARK: Body

    var body: some View {
        let display = resolveDisplay()
        VStack(alignment: .leading, spacing: 12) {
            header(display)

            if let query = display.currentQuery, !query.isEmpty {
                queryCard(query)
            }

            // Permission card: prefer rich reason (observer path) over
            // legacy prompt info.
            if let reason = display.permissionReason,
               #available(iOS 17.0, *) {
                richPermissionCard(reason: reason)
                    .accessibilityIdentifier("siriAgentView.permissionCard")
            } else if let legacy = display.legacyPermissionPrompt {
                legacyPermissionCard(legacy)
                    .accessibilityIdentifier("siriAgentView.permissionCard")
            }

            contentArea(display)

            if let doc = display.documentPreview {
                SiriDocumentPreview(document: doc)
                    .accessibilityIdentifier("siriAgentView.documentPreview")
            }

            if showActions(display) {
                actionsArea(display)
            }

            if display.hasError, let msg = display.errorMessage {
                ErrorBanner(message: msg)
                    .accessibilityIdentifier("siriAgentView.errorBanner")
            }
        }
        .padding(14)
        // Paint on .clear — Siri's snippet host provides the outer
        // rounded frame + material.  Stacking another .systemBackground
        // + cornerRadius here produced the "double-frame" look the user
        // reported.
        .background(Color.clear)
        .accessibilityIdentifier("siriAgentView.root")
    }

    // MARK: Display resolution

    private func resolveDisplay() -> SiriDisplayState {
        if let snapshot = legacySnapshot {
            return displayFromSnapshot(snapshot)
        }
        if let observer = observer {
            return displayFromObserver(observer)
        }
        return .empty
    }

    private func displayFromSnapshot(_ snapshot: AgentSnapshot) -> SiriDisplayState {
        let noReason: (any PermissionReasonProtocol)? = nil
        return SiriDisplayState(
            currentAction: currentActionFromLegacy(snapshot: snapshot),
            responseText: snapshot.responseText,
            hasError: snapshot.hasError,
            errorMessage: snapshot.errorMessage,
            isExecuting: snapshot.status == .thinking || snapshot.status == .toolRunning,
            suggestedFollowUps: snapshot.suggestedFollowUps,
            permissionReason: noReason,
            legacyPermissionPrompt: snapshot.permissionPrompt,
            documentPreview: snapshot.documentPreview,
            currentQuery: snapshot.currentQuery,
            isCompleted: snapshot.status == .complete
        )
    }

    @available(iOS 17.0, *)
    private func displayFromObserver(_ observer: ProgressStoreObserver) -> SiriDisplayState {
        let snap = observer.snapshot
        let isExecuting: Bool = {
            switch snap.status {
            case .executing, .resuming, .awaitingPermission: return true
            case .idle, .suspended, .complete, .aborted, .archived: return false
            }
        }()
        let isCompleted: Bool = {
            if case .complete = snap.status { return true }
            return false
        }()
        return SiriDisplayState(
            currentAction: snap.currentAction,
            responseText: snap.responseText,
            hasError: false,
            errorMessage: nil,
            isExecuting: isExecuting,
            suggestedFollowUps: [],
            permissionReason: snap.permissionPrompt,
            legacyPermissionPrompt: nil,
            documentPreview: nil,
            currentQuery: snap.originalQuery.isEmpty ? nil : snap.originalQuery,
            isCompleted: isCompleted
        )
    }

    private func currentActionFromLegacy(snapshot: AgentSnapshot) -> String {
        switch snapshot.status {
        case .idle: return ""
        case .thinking: return "Thinking\u{2026}"
        case .toolRunning:
            return snapshot.activeToolCall.map { siriToolDisplayName($0.name) } ?? "Working\u{2026}"
        case .complete: return ""
        case .error: return ""
        }
    }

    // MARK: Sub-views

    private func header(_ display: SiriDisplayState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.primaryBlue)

            Text("AI Agent")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundColor(.textPrimary)

            Spacer(minLength: 8)

            // Design-system StatusPill replaces the ad-hoc capsule.
            if display.hasError {
                StatusPill(
                    kind: .error,
                    label: "Error"
                )
                .accessibilityIdentifier("siriAgentView.statusPill")
            } else if display.isExecuting {
                StatusPill(
                    kind: pillKind(for: display),
                    label: display.currentAction.isEmpty ? nil : display.currentAction
                )
                .accessibilityIdentifier("siriAgentView.statusPill")
                .accessibilityIdentifier("siriAgentView.currentAction")
            } else if display.isCompleted {
                StatusPill(kind: .complete, label: "Done")
                    .accessibilityIdentifier("siriAgentView.statusPill")
            }
        }
    }

    /// Picks the most accurate `StatusPillKind` for the current working
    /// state.  A non-empty `currentAction` that mentions a tool maps to
    /// `.tool`; otherwise we fall back to `.thinking`.
    private func pillKind(for display: SiriDisplayState) -> StatusPillKind {
        let action = display.currentAction.lowercased()
        if action.isEmpty || action.hasPrefix("thinking") { return .thinking }
        if !display.responseText.isEmpty { return .streaming }
        return .tool
    }

    /// Request card — design-system `UserMessageBubble` reads as the
    /// user's inbound query on the same visual vocabulary as the main
    /// panel.  The "Request" eyebrow preserves context for voice flows
    /// where the user hasn't seen their own transcribed query.
    private func queryCard(_ query: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Request")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.textSecondary)
                .textCase(.uppercase)
                .padding(.leading, 14)

            UserMessageBubble(text: query)
                .padding(.horizontal, -14) // bubble supplies its own gutter
        }
    }

    private func contentArea(_ display: SiriDisplayState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if display.isExecuting && display.responseText.isEmpty {
                // Working placeholder — use StatusPill dots for the
                // activity hint rather than an opaque ProgressView row.
                HStack(spacing: 10) {
                    StatusPill(
                        kind: pillKind(for: display),
                        label: display.currentAction.isEmpty ? "Working\u{2026}" : display.currentAction
                    )
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
            }
            if !display.responseText.isEmpty {
                AssistantMessageBubble(
                    text: sanitize(display.responseText),
                    isStreaming: display.isExecuting && !display.isCompleted
                )
                .padding(.horizontal, -14) // bubble supplies its own gutter
                .accessibilityIdentifier("siriAgentView.responseText")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func showActions(_ display: SiriDisplayState) -> Bool {
        !display.isExecuting || !display.suggestedFollowUps.isEmpty
    }

    @available(iOS 17.0, *)
    private func richPermissionCard(reason: any PermissionReasonProtocol) -> some View {
        let sessionID = observedSessionID ?? UUID()
        // Try to widen to the concrete type so we can forward
        // `resource`.  Bridges go through the existential path.
        if let concrete = reason as? PermissionReason {
            return AnyView(PermissionCard(reason: concrete, sessionID: sessionID))
        }
        return AnyView(PermissionCard(reason: reason, sessionID: sessionID, resource: nil))
    }

    private func legacyPermissionCard(_ prompt: PermissionPromptInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.warning)
                Text(prompt.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.textPrimary)
            }

            Text(prompt.message)
                .font(.system(size: 13))
                .foregroundColor(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            // `Button(intent:)` does NOT dispatch inside `ShowsSnippetView`
            // (see file header). Use the deep-link `Link` path that the
            // app handles in `handleDeepLink` (`aiagent://grant-folder-access`),
            // matching the reliable "Open in AI Agent" action below (H-11).
            Link(destination: URL(string: "aiagent://grant-folder-access")!) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                    Text(prompt.buttonTitle)
                        .font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                        .fill(Color.primaryBlue)
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .fill(Color.warning.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                .stroke(Color.warning.opacity(0.28), lineWidth: 0.5)
        )
    }

    private func actionsArea(_ display: SiriDisplayState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FollowUpsBar(suggestions: display.suggestedFollowUps)

            // Reliable action — always available.
            Link(destination: URL(string: "aiagent://search")!) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Open in AI Agent")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .foregroundColor(Color.primaryBlue)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                        .fill(Color.primaryBlue.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                        .stroke(Color.primaryBlue.opacity(0.22), lineWidth: 0.5)
                )
            }
        }
    }

    // MARK: Helpers

    private func sanitize(_ text: String) -> String {
        if text.hasPrefix("{") || text.hasPrefix("[") {
            if text.contains("\"status\"") && text.contains("\"candidates_scanned\"") {
                return "File search completed. Open AI Agent to see the results."
            }
        }
        return text.count > 800 ? String(text.prefix(800)) + "\u{2026}" : text
    }
}

// MARK: - Follow-ups bar

struct FollowUpsBar: View {
    let suggestions: [String]

    var body: some View {
        if suggestions.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Suggestions")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.textSecondary)
                    .textCase(.uppercase)
                ForEach(suggestions, id: \.self) { suggestion in
                    followUpLink(suggestion)
                }
            }
        }
    }

    private func followUpLink(_ suggestion: String) -> some View {
        // `Button(intent:)` is dead inside `ShowsSnippetView` (see
        // SiriAgentView header). Route through the `aiagent://search?q=…`
        // deep link the app already handles, matching the working
        // "Open in AI Agent" `Link` (H-11).
        Link(destination: followUpDestination(for: suggestion)) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primaryBlue)

                Text(suggestion)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                    .fill(Color.primaryBlue.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium, style: .continuous)
                    .stroke(Color.primaryBlue.opacity(0.15), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    /// Builds the `aiagent://search?q=<suggestion>` deep link, falling
    /// back to a bare `aiagent://search` if the suggestion can't be
    /// encoded into URL query items.
    private func followUpDestination(for suggestion: String) -> URL {
        var components = URLComponents()
        components.scheme = "aiagent"
        components.host = "search"
        components.queryItems = [URLQueryItem(name: "q", value: suggestion)]
        return components.url ?? URL(string: "aiagent://search")!
    }
}

// MARK: - Error banner

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.statusError)
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(.textPrimary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(Color.statusError.opacity(0.12))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.statusError.opacity(0.28), lineWidth: 0.5)
        )
    }
}

#endif
