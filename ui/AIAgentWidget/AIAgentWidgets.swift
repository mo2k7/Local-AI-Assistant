//
//  AIAgentWidgets.swift
//  AIAgentWidget
//
//  Control Center, Lock Screen, and Home Screen widgets
//  for quick AI Agent access across iOS surfaces.
//
//  DESIGN PRINCIPLE: Everything happens OUTSIDE the app.
//  Tapping "Ask Agent" shows a system-level text input dialog,
//  the query runs in the background via SharedGeminiService,
//  and the result comes back as a system dialog. The app never opens.
//

import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Primary Intent: New Query (REQUIRED parameter → system text input)

/// The main "Ask Agent" intent. Because `query` is a REQUIRED @Parameter,
/// iOS automatically shows a system text input dialog when triggered from
/// a widget button — no app opening needed. The query executes via
/// SharedGeminiService and the result returns as an inline dialog.
struct AskAgentFromWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask AI Agent"
    nonisolated(unsafe) static var description: IntentDescription = "Ask the AI agent anything. Type your question and get an answer — without opening the app."

    static let openAppWhenRun: Bool = false

    /// REQUIRED parameter — iOS will show a system text input to collect this.
    @Parameter(title: "Question", description: "What would you like to ask?",
               requestValueDialog: "What would you like to ask the AI Agent?")
    var query: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let apiKey = AppGroupStorage.shared.apiKey ?? ""
        guard !apiKey.isEmpty else {
            return .result(dialog: "Gemini API key is missing. Open the AI Agent app once and add it in Settings.")
        }

        let service = SharedGeminiService(apiKey: apiKey)
        AppGroupStorage.shared.addRecentQuery(query)
        AppGroupStorage.shared.lastQueryTime = Date()

        do {
            let response = try await service.quickPrompt(query)
            AppGroupStorage.shared.lastResponse = String(response.prefix(500))

            // Refresh widgets to show updated recent queries
            WidgetCenter.shared.reloadAllTimelines()

            let text = response.count > 600
                ? String(response.prefix(600)) + "…"
                : response
            return .result(dialog: "\(text)")
        } catch {
            return .result(dialog: "Error: \(error.localizedDescription)")
        }
    }
}

// MARK: - Re-run Intent: Recent Query (pre-filled, no prompt)

/// Re-runs a previous query. The query is pre-filled so iOS does NOT
/// show the text input dialog — it executes immediately.
struct RerunAgentQueryIntent: AppIntent {
    static let title: LocalizedStringResource = "Re-run Agent Query"
    nonisolated(unsafe) static var description: IntentDescription = "Re-run a previous AI Agent query."

    static let openAppWhenRun: Bool = false

    @Parameter(title: "Query")
    var query: String

    init() {
        self.query = ""
    }

    init(query: String) {
        self.query = query
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !query.isEmpty else {
            return .result(dialog: "No query provided.")
        }

        let apiKey = AppGroupStorage.shared.apiKey ?? ""
        guard !apiKey.isEmpty else {
            return .result(dialog: "API key missing. Open the AI Agent app to set it up.")
        }

        let service = SharedGeminiService(apiKey: apiKey)
        AppGroupStorage.shared.addRecentQuery(query)
        AppGroupStorage.shared.lastQueryTime = Date()

        do {
            let response = try await service.quickPrompt(query)
            AppGroupStorage.shared.lastResponse = String(response.prefix(500))

            WidgetCenter.shared.reloadAllTimelines()

            let text = response.count > 400
                ? String(response.prefix(400)) + "…"
                : response
            return .result(dialog: "\(text)")
        } catch {
            return .result(dialog: "Error: \(error.localizedDescription)")
        }
    }
}

// MARK: - Control Center Widget

struct AgentControlWidget: ControlWidget {
    static let kind = "com.aiagent.control"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: AskAgentFromWidgetIntent()) {
                Label("Ask Agent", systemImage: "brain.head.profile")
            }
        }
        .displayName("AI Agent")
        .description("Ask the AI Agent anything — right from Control Center")
    }
}

// MARK: - Lock Screen Widget

struct AgentLockScreenWidget: Widget {
    static let kind = "com.aiagent.lockscreen"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: AgentTimelineProvider()) { entry in
            AgentLockScreenView(entry: entry)
        }
        .configurationDisplayName("AI Agent")
        .description("Ask the AI Agent from your Lock Screen")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

struct AgentLockScreenView: View {
    let entry: AgentWidgetEntry

    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            circularView
        case .accessoryRectangular:
            rectangularView
        default:
            circularView
        }
    }

    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: "brain.head.profile")
                .font(.title2)
                .widgetAccentable()
        }
        .widgetURL(URL(string: "aiagent://search"))
    }

    private var rectangularView: some View {
        HStack(spacing: 6) {
            Image(systemName: statusIconName)
                .font(.title3)
                .widgetAccentable()

            VStack(alignment: .leading, spacing: 2) {
                Text(headlineText)
                    .font(.headline)
                    .lineLimit(1)

                if let sub = subtitleText {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Tap to ask")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .widgetURL(URL(string: "aiagent://search"))
    }

    /// Status-aware SF Symbol for the lock-screen surface.  Keeps
    /// `brain.head.profile` as the idle default so existing users
    /// don't see the widget change appearance when they upgrade.
    private var statusIconName: String {
        switch entry.snapshot.status {
        case .working:   return "brain.head.profile.fill"
        case .complete:  return "checkmark.circle.fill"
        case .error:     return "exclamationmark.triangle.fill"
        case .idle:      return "brain.head.profile"
        }
    }

    /// Lock-screen headline — shows what the agent is doing when
    /// working, and falls back to the static "Ask Agent" label
    /// otherwise so the widget stays usable between sessions.
    private var headlineText: String {
        switch entry.snapshot.status {
        case .working:  return entry.snapshot.lastAction ?? "Working…"
        case .complete: return "Last result"
        case .error:    return "Agent error"
        case .idle:     return "Ask Agent"
        }
    }

    /// Secondary line — last query for idle, response preview for
    /// complete/error, and the active-tool detail while working.
    private var subtitleText: String? {
        switch entry.snapshot.status {
        case .working:
            return entry.snapshot.lastQuery ?? entry.snapshot.lastAction
        case .complete, .error:
            return entry.snapshot.lastResponsePreview ?? entry.snapshot.lastQuery
        case .idle:
            return entry.snapshot.lastQuery
        }
    }
}

// MARK: - Home Screen Widget

struct AgentHomeScreenWidget: Widget {
    static let kind = "com.aiagent.homescreen"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: AgentTimelineProvider()) { entry in
            AgentHomeScreenView(entry: entry)
        }
        .configurationDisplayName("AI Agent")
        .description("Ask your AI Agent directly from the home screen — no app needed")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct AgentHomeScreenView: View {
    let entry: AgentWidgetEntry

    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
        case .systemMedium:
            mediumView
        default:
            smallView
        }
    }

    /// Small widget — shows the current agent state (while working)
    /// or the last query as a one-tap re-run button.  Falls back to
    /// the brain-icon + Siri hint when there's no history yet.
    private var smallView: some View {
        Group {
            if entry.snapshot.status == .working {
                // Agent is busy — show live action text, non-interactive.
                workingSmallView
            } else if let lastQuery = entry.recentQueries.first {
                // Has a recent query — show it as a re-run button
                Button(intent: RerunAgentQueryIntent(query: lastQuery)) {
                    VStack(spacing: 6) {
                        Spacer(minLength: 0)

                        Image(systemName: statusIconName)
                            .font(.system(size: 28))
                            .foregroundStyle(statusGradient)

                        Text(lastQuery)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)

                        Text(smallSmallCaption)
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
                }
                .buttonStyle(.plain)
            } else {
                // No queries yet — show prompt
                VStack(spacing: 8) {
                    Spacer(minLength: 0)

                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 34))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(hex: "007AFF"), Color(hex: "5AC8FA")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    Text("AI Agent")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text("\"Hey Siri, Ask AI Agent\"")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .italic()

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .containerBackground(for: .widget) {
            Color(hex: "007AFF").opacity(0.08)
        }
    }

    /// Medium widget — header strip with live status + recent query
    /// pills on the left, last response on the right.  Everything
    /// executes inline — the app never opens.
    private var mediumView: some View {
        VStack(spacing: 6) {
            // Live status header — shows what the agent is doing
            // right now (tool name) or "Done." / idle copy.
            mediumStatusHeader

            HStack(spacing: 0) {
                // Left: recent queries (execute inline)
                VStack(alignment: .leading, spacing: 6) {
                    if entry.recentQueries.isEmpty {
                        emptyRecentView
                    } else {
                        recentQueryButtons
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Divider
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 1)
                    .padding(.vertical, 8)

                // Right: last response preview
                VStack(alignment: .leading, spacing: 4) {
                    Text(rightColumnTitle)
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    if let response = entry.snapshot.lastResponsePreview, !response.isEmpty {
                        Text(response)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let action = entry.snapshot.lastAction, entry.snapshot.status == .working {
                        Text(action)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                    } else {
                        Text("Ask a question using Siri or tap a recent query")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .containerBackground(for: .widget) {
            Color(hex: "007AFF").opacity(0.08)
        }
    }

    /// Medium-widget header — live indicator when working, otherwise
    /// the static "AI Agent" branding.
    private var mediumStatusHeader: some View {
        HStack(spacing: 4) {
            Image(systemName: statusIconName)
                .font(.system(size: 14))
                .foregroundStyle(statusGradient)

            if entry.snapshot.status == .working, let action = entry.snapshot.lastAction {
                Text(action)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            } else {
                Text("AI Agent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Spacer(minLength: 0)

            if entry.snapshot.status == .complete, entry.snapshot.lastResponsePreview != nil {
                Text("Done")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(hex: "34C759"))
            } else if entry.snapshot.status == .error {
                Text("Error")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(hex: "FF3B30"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rightColumnTitle: String {
        switch entry.snapshot.status {
        case .working:  return "Live"
        case .error:    return "Error"
        default:        return "Last Response"
        }
    }

    private var emptyRecentView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No recent queries")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Text("Tap Ask to start")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    /// Recent query buttons — pre-filled intent, executes immediately without prompt.
    private var recentQueryButtons: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(entry.recentQueries.prefix(2).enumerated()), id: \.offset) { _, query in
                Button(intent: RerunAgentQueryIntent(query: query)) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color(hex: "007AFF"))

                        Text(query)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(hex: "007AFF").opacity(0.1))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Status-aware chrome

    /// Non-interactive small view shown while the agent is working —
    /// replaces the re-run button so users don't accidentally fire a
    /// second query on top of an in-flight one.
    private var workingSmallView: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)

            Image(systemName: "brain.head.profile.fill")
                .font(.system(size: 28))
                .foregroundStyle(statusGradient)
                .symbolEffect(.pulse, options: .repeating, isActive: true)

            if let action = entry.snapshot.lastAction {
                Text(action)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            } else {
                Text("Working…")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            if let query = entry.snapshot.lastQuery {
                Text(query)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(8)
    }

    /// SF Symbol for the current status bucket.  Same mapping the
    /// Lock-Screen rectangular view uses — keeps the visual language
    /// consistent across widget surfaces.
    private var statusIconName: String {
        switch entry.snapshot.status {
        case .working:   return "brain.head.profile.fill"
        case .complete:  return "brain.head.profile"
        case .error:     return "exclamationmark.triangle.fill"
        case .idle:      return "brain.head.profile"
        }
    }

    /// Gradient tint matched to the status.  Idle/working stay on the
    /// brand blue gradient to preserve the existing visual identity;
    /// complete tilts green, error red.
    private var statusGradient: LinearGradient {
        switch entry.snapshot.status {
        case .complete:
            return LinearGradient(
                colors: [Color(hex: "30D158"), Color(hex: "34C759")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .error:
            return LinearGradient(
                colors: [Color(hex: "FF3B30"), Color(hex: "FF9500")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .working, .idle:
            return LinearGradient(
                colors: [Color(hex: "007AFF"), Color(hex: "5AC8FA")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    /// Caption text under the re-run pill — status-aware copy so the
    /// "complete" state doesn't read "tap to re-ask" (the user just
    /// got a fresh answer).
    private var smallSmallCaption: String {
        switch entry.snapshot.status {
        case .complete: return "Tap to ask again"
        case .error:    return "Tap to retry"
        default:        return "Tap to re-ask"
        }
    }
}

// MARK: - Hex Color Extension (widget-local)

private extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
