//
//  SiriAgentView.swift
//  AIAgentUI
//
//  Siri Interactive Snippet — display surface for AI Agent results.
//  Wave 3b Agent K rewrite.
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
        VStack(alignment: .leading, spacing: 14) {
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
                documentRow(doc)
            }

            if showActions(display) {
                actionsArea(display)
            }

            if display.hasError, let msg = display.errorMessage {
                ErrorBanner(message: msg)
                    .accessibilityIdentifier("siriAgentView.errorBanner")
            }
        }
        .padding(16)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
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
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.blue)

            Text("AI Agent")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            Spacer()

            HStack(spacing: 6) {
                ActivityIndicatorView(isActive: display.isExecuting)
                if !display.currentAction.isEmpty {
                    Text(display.currentAction)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("siriAgentView.currentAction")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private func queryCard(_ query: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Request")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Text(query)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func contentArea(_ display: SiriDisplayState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if display.isExecuting && display.responseText.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(display.currentAction.isEmpty ? "Working\u{2026}" : display.currentAction)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            if !display.responseText.isEmpty {
                Text(sanitize(display.responseText))
                    .font(.system(size: 15))
                    .foregroundStyle(.primary)
                    .lineLimit(display.isCompleted ? 20 : 8)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("siriAgentView.responseText")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(display.responseText.isEmpty ? 0 : 12)
        .background(
            display.responseText.isEmpty
                ? AnyShapeStyle(.clear)
                : AnyShapeStyle(Color(.secondarySystemBackground)),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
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
            Label(prompt.title, systemImage: "hand.raised.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.orange)

            Text(prompt.message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Link(destination: URL(string: "aiagent://grant-folder-access")!) {
                HStack {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 14, weight: .semibold))
                    Text(prompt.buttonTitle)
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func documentRow(_ doc: DocumentInfo) -> some View {
        Link(destination: URL(string: "aiagent://open?path=\(doc.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? doc.path)")!) {
            HStack(spacing: 10) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.blue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Tap to open in AI Agent")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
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
                    Spacer()
                }
                .foregroundStyle(.blue)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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

// MARK: - Activity indicator

struct ActivityIndicatorView: View {
    let isActive: Bool

    var body: some View {
        if isActive {
            ProgressView()
                .controlSize(.small)
        } else {
            Circle()
                .fill(Color.gray.opacity(0.4))
                .frame(width: 8, height: 8)
        }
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
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                ForEach(suggestions, id: \.self) { suggestion in
                    followUpLink(suggestion)
                }
            }
        }
    }

    private func followUpLink(_ suggestion: String) -> some View {
        let encoded = suggestion.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? suggestion
        return Link(destination: URL(string: "aiagent://search?q=\(encoded)")!) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.blue)

                Text(suggestion)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer()

                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

// MARK: - Error banner

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.red)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(Color.red.opacity(0.12))
        )
    }
}

#endif
