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
//  DESIGN SYSTEM: Widget target does not link AIAgentUI, so we
//  mirror the Claude Design tokens locally in `WidgetTokens`.  The
//  values MUST stay bit-for-bit aligned with
//  `ui/AIAgentUI/Views/Styles/BlueTheme.swift` — when this target is
//  migrated to link AIAgentUI we drop the mirror and import the real
//  tokens instead.
//

import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Design Tokens (widget-local mirror of BlueTheme)

/// Widget-local mirror of the Claude Design token palette.
///
/// Values mirror `Color.primaryBlue`, `Color.status*`, and
/// `ThemeConstants.*` in `ui/AIAgentUI/Views/Styles/BlueTheme.swift`.
/// Do not introduce new hues — extend via status tokens only.
enum WidgetTokens {
    // Accent palette
    static let primaryBlue = Color(hex: "007AFF")
    static let secondaryBlue = Color(hex: "5AC8FA")
    static let darkBlue = Color(hex: "0A84FF")

    // Status palette (mirrors Color.status*)
    static let statusIdle = Color(hex: "8E8E93")
    static let statusThinking = Color(hex: "007AFF")
    static let statusToolCall = Color(hex: "AF52DE")
    static let statusStreaming = Color(hex: "34C759")
    static let statusComplete = Color(hex: "34C759")
    static let statusError = Color(hex: "FF3B30")
    static let statusWarning = Color(hex: "FF9500")

    // Corner radii (mirrors ThemeConstants.cornerRadius*)
    static let radiusSmall: CGFloat = 8
    static let radiusMedium: CGFloat = 12
    static let radiusLarge: CGFloat = 20

    // Spacing (mirrors ThemeConstants.spacing*)
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24

    /// Brand gradient — primary accent to secondary blue.
    /// Sole permissible gradient; status-tinted single-color fills
    /// should be used for everything else.
    static let brandGradient = LinearGradient(
        colors: [primaryBlue, secondaryBlue],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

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
        HStack(spacing: WidgetTokens.spacingS) {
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
                    VStack(spacing: WidgetTokens.spacingXS + 2) {
                        Spacer(minLength: 0)

                        statusDotRing
                            .frame(width: 36, height: 36)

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
                    .padding(WidgetTokens.spacingS)
                }
                .buttonStyle(.plain)
            } else {
                // No queries yet — show prompt
                VStack(spacing: WidgetTokens.spacingS) {
                    Spacer(minLength: 0)

                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 34))
                        .foregroundStyle(WidgetTokens.brandGradient)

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
        .containerBackground(.fill.tertiary, for: .widget)
    }

    /// Medium widget — header strip with live status + recent query
    /// pills on the left, last response on the right.  Everything
    /// executes inline — the app never opens.
    private var mediumView: some View {
        VStack(spacing: WidgetTokens.spacingXS + 2) {
            // Live status header — shows what the agent is doing
            // right now (tool name) or "Done." / idle copy.
            mediumStatusHeader

            HStack(spacing: 0) {
                // Left: recent queries (execute inline)
                VStack(alignment: .leading, spacing: WidgetTokens.spacingXS + 2) {
                    if entry.recentQueries.isEmpty {
                        emptyRecentView
                    } else {
                        recentQueryButtons
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Hairline divider
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 1)
                    .padding(.vertical, WidgetTokens.spacingS)

                // Right: last response preview
                VStack(alignment: .leading, spacing: WidgetTokens.spacingXS) {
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
                .padding(.leading, WidgetTokens.spacingM - 2)
            }
        }
        .padding(.horizontal, WidgetTokens.spacingS)
        .padding(.top, WidgetTokens.spacingXS + 2)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    /// Medium-widget header — live indicator when working, otherwise
    /// the static "AI Agent" branding.
    private var mediumStatusHeader: some View {
        HStack(spacing: WidgetTokens.spacingXS) {
            // Small status dot — tinted with the status token so the
            // header reads the same as the Live Activity dot.
            Circle()
                .fill(statusTint)
                .frame(width: 6, height: 6)

            Image(systemName: statusIconName)
                .font(.system(size: 14))
                .foregroundStyle(statusTint)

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
                    .foregroundStyle(WidgetTokens.statusComplete)
            } else if entry.snapshot.status == .error {
                Text("Error")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetTokens.statusError)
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
        VStack(alignment: .leading, spacing: WidgetTokens.spacingXS) {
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
        VStack(alignment: .leading, spacing: WidgetTokens.spacingXS) {
            ForEach(Array(entry.recentQueries.prefix(2).enumerated()), id: \.offset) { _, query in
                Button(intent: RerunAgentQueryIntent(query: query)) {
                    HStack(spacing: WidgetTokens.spacingXS) {
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(WidgetTokens.primaryBlue)

                        Text(query)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, WidgetTokens.spacingS)
                    .padding(.vertical, WidgetTokens.spacingXS + 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Capsule()
                            .fill(WidgetTokens.primaryBlue.opacity(0.10))
                    )
                    .overlay(
                        Capsule()
                            .stroke(WidgetTokens.primaryBlue.opacity(0.22), lineWidth: 0.5)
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
        VStack(spacing: WidgetTokens.spacingXS + 2) {
            Spacer(minLength: 0)

            ZStack {
                Circle()
                    .stroke(WidgetTokens.primaryBlue.opacity(0.22), lineWidth: 2)
                    .frame(width: 44, height: 44)

                Image(systemName: "brain.head.profile.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(WidgetTokens.statusThinking)
                    .symbolEffect(.pulse, options: .repeating, isActive: true)
            }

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
        .padding(WidgetTokens.spacingS)
    }

    /// Status dot ring — matches the ambient-header visual language
    /// (hairline accent ring with a filled status glyph inside).
    private var statusDotRing: some View {
        ZStack {
            Circle()
                .stroke(statusTint.opacity(0.22), lineWidth: 2)

            Image(systemName: statusIconName)
                .font(.system(size: 22))
                .foregroundStyle(statusTint)
        }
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

    /// Single-color tint matched to the status.  Replaces the previous
    /// multi-stop gradients to honour the "one-accent" rule —
    /// primary-blue for idle/working, success for complete, danger
    /// for error.  Brand gradient is reserved for empty-state hero.
    private var statusTint: Color {
        switch entry.snapshot.status {
        case .complete: return WidgetTokens.statusComplete
        case .error:    return WidgetTokens.statusError
        case .working:  return WidgetTokens.statusThinking
        case .idle:     return WidgetTokens.primaryBlue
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
