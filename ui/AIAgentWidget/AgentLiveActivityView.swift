//
//  AgentLiveActivityView.swift
//  AIAgentWidget
//
//  Widget extension that renders the AI Agent's Dynamic Island
//  and Lock Screen Live Activity views.
//
//  DESIGN SYSTEM: consumes the `WidgetTokens` palette defined in
//  `AIAgentWidgets.swift`.  Only `primaryBlue` + the semantic
//  `status*` hues are used for tints — no freeform cyan/green/red
//  constants, no multi-stop gradients.  20pt radius + 12pt padding
//  for containers, `.thinMaterial` backgrounds where permitted,
//  and `.system(.caption, design: .rounded)` on numeric status.
//

import WidgetKit
import SwiftUI
import ActivityKit

// MARK: - Widget Definition

/// Widget that renders the AI Agent's Dynamic Island and Lock Screen views.
///
/// Presentations:
/// 1. Lock Screen banner -- full width, shows query + status + preview
/// 2. Dynamic Island compact -- pill shape, brain icon + short status
/// 3. Dynamic Island expanded -- long-press, shows query + tool progress + preview
/// 4. Dynamic Island minimal -- tiny brain icon when another island is active
struct AgentLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            // LOCK SCREEN BANNER
            lockScreenView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                // EXPANDED (long-press)
                DynamicIslandExpandedRegion(.leading) {
                    expandedLeading(context: context)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    expandedTrailing(context: context)
                }
                DynamicIslandExpandedRegion(.center) {
                    expandedCenter(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    expandedBottom(context: context)
                }
            } compactLeading: {
                // COMPACT PILL -- left side
                compactLeading(context: context)
            } compactTrailing: {
                // COMPACT PILL -- right side
                compactTrailing(context: context)
            } minimal: {
                // MINIMAL -- tiny icon
                minimalView(context: context)
            }
        }
        .supplementalActivityFamiliesModifier()
    }
}

// MARK: - Lock Screen Banner

extension AgentLiveActivityWidget {

    @ViewBuilder
    func lockScreenView(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        let state = context.state

        HStack(spacing: WidgetTokens.spacingM) {
            // Status icon with animation for active states
            Image(systemName: state.status.iconName)
                .font(.title2)
                .foregroundStyle(colorForStatus(state.status))
                .modifier(StatusSymbolEffectModifier(isAnimating: state.status.isAnimating))
                .frame(width: 36, height: 36)

            // Query and status text
            VStack(alignment: .leading, spacing: 3) {
                Text(context.attributes.query)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .foregroundStyle(.white)

                // Tool/phase StatusPill-style capsule
                liveStatusCapsule(state: state)

                if !state.resultPreview.isEmpty {
                    Text(state.resultPreview)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: WidgetTokens.spacingXS)

            // Step counter badge or elapsed time — rounded numeric face
            VStack(spacing: 2) {
                if state.totalSteps > 0 {
                    Text("\(state.completedSteps)/\(state.totalSteps)")
                        .font(.system(.caption2, design: .rounded).monospacedDigit().weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, WidgetTokens.spacingXS + 2)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(colorForStatus(state.status).opacity(0.30))
                        )
                }

                Text(formattedElapsed(state.elapsedSeconds))
                    .font(.system(.caption2, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, WidgetTokens.spacingL)
        .padding(.vertical, WidgetTokens.spacingM)
        .activityBackgroundTint(.black.opacity(0.85))
    }

    /// Inline status capsule used in the lock-screen banner.  Mirrors
    /// the `StatusPill` component from the shared DesignSystem: tinted
    /// fill @ 14%, 0.5pt border @ 30%, caption-2 semibold label.
    @ViewBuilder
    private func liveStatusCapsule(state: AgentActivityAttributes.ContentState) -> some View {
        let tint = colorForStatus(state.status)
        HStack(spacing: WidgetTokens.spacingXS + 2) {
            Text(state.progressText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, WidgetTokens.spacingS + 2)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(tint.opacity(0.14))
        )
        .overlay(
            Capsule().stroke(tint.opacity(0.30), lineWidth: 0.5)
        )
    }
}

// MARK: - Compact Views (Dynamic Island Pill)

extension AgentLiveActivityWidget {

    /// Compact leading -- left side of the pill.
    /// Single-color brain icon in `primaryBlue`, pulsing when active.
    @ViewBuilder
    func compactLeading(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        Image(systemName: "brain.head.profile")
            .foregroundStyle(WidgetTokens.primaryBlue)
            .modifier(StatusSymbolEffectModifier(isAnimating: context.state.status.isAnimating))
    }

    /// Compact trailing -- right side of the pill.
    /// Shows contextual status text based on the current phase.
    @ViewBuilder
    func compactTrailing(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        let state = context.state

        switch state.status {
        case .thinking:
            Text("...")
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(.white.opacity(0.8))
                .contentTransition(.numericText())

        case .callingTool:
            HStack(spacing: 2) {
                Image(systemName: "gearshape.2")
                    .font(.caption2)
                if state.totalSteps > 0 {
                    Text("\(state.completedSteps)/\(state.totalSteps)")
                        .font(.system(.caption2, design: .rounded).monospacedDigit())
                }
            }
            .foregroundStyle(.white.opacity(0.8))

        case .streaming:
            Text("Typing")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))

        case .complete:
            Image(systemName: "checkmark.circle")
                .font(.caption2)
                .foregroundStyle(WidgetTokens.statusComplete)

        case .error:
            Image(systemName: "exclamationmark.triangle")
                .font(.caption2)
                .foregroundStyle(WidgetTokens.statusError)

        case .cancelled:
            Image(systemName: "xmark.circle")
                .font(.caption2)
                .foregroundStyle(WidgetTokens.statusIdle)
        }
    }
}

// MARK: - Expanded Views (Dynamic Island Long-Press)

extension AgentLiveActivityWidget {

    /// Expanded leading -- large status icon with phase-based coloring.
    @ViewBuilder
    func expandedLeading(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        Image(systemName: context.state.status.iconName)
            .font(.title2)
            .foregroundStyle(colorForStatus(context.state.status))
            .modifier(StatusSymbolEffectModifier(isAnimating: context.state.status.isAnimating))
            .frame(width: 36, height: 36)
    }

    /// Expanded center -- query text and StatusPill-style capsule.
    @ViewBuilder
    func expandedCenter(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        let tint = colorForStatus(context.state.status)
        VStack(alignment: .leading, spacing: WidgetTokens.spacingXS - 2) {
            Text(context.attributes.query)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(1)
                .foregroundStyle(.white)

            HStack(spacing: WidgetTokens.spacingXS + 2) {
                Text(context.state.progressText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
            .padding(.horizontal, WidgetTokens.spacingS + 2)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(tint.opacity(0.14))
            )
            .overlay(
                Capsule().stroke(tint.opacity(0.30), lineWidth: 0.5)
            )
        }
    }

    /// Expanded trailing -- step counter with circular progress and elapsed time.
    @ViewBuilder
    func expandedTrailing(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        let state = context.state

        VStack(alignment: .trailing, spacing: WidgetTokens.spacingXS) {
            if state.totalSteps > 0 {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.2), lineWidth: 2)
                        .frame(width: 28, height: 28)

                    Circle()
                        .trim(
                            from: 0,
                            to: CGFloat(state.completedSteps) / CGFloat(max(state.totalSteps, 1))
                        )
                        .stroke(
                            colorForStatus(state.status),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .frame(width: 28, height: 28)

                    Text("\(state.completedSteps)/\(state.totalSteps)")
                        .font(.system(size: 8, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }

            Text(formattedElapsed(state.elapsedSeconds))
                .font(.system(.caption2, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    /// Expanded bottom -- contextual detail based on current status.
    @ViewBuilder
    func expandedBottom(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        let state = context.state

        switch state.status {
        case .callingTool:
            HStack(spacing: WidgetTokens.spacingXS + 2) {
                Image(systemName: "gearshape.2")
                    .font(.caption)
                    .foregroundStyle(WidgetTokens.statusToolCall)
                    .modifier(ToolCallSymbolEffectModifier())

                Text("Using \(displayToolName(state.currentToolName))…")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)

                Spacer()
            }
            .padding(.top, WidgetTokens.spacingXS)

        case .streaming:
            if !state.resultPreview.isEmpty {
                Text(state.resultPreview)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, WidgetTokens.spacingXS)
            }

        case .thinking:
            HStack(spacing: WidgetTokens.spacingXS + 2) {
                Image(systemName: "brain.head.profile")
                    .font(.caption)
                    .foregroundStyle(WidgetTokens.statusThinking)
                    .modifier(ThinkingSymbolEffectModifier())

                Text("Analyzing your request…")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))

                Spacer()
            }
            .padding(.top, WidgetTokens.spacingXS)

        case .complete:
            if !state.resultPreview.isEmpty {
                Text(state.resultPreview)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, WidgetTokens.spacingXS)
            } else {
                Text("Task completed successfully.")
                    .font(.caption)
                    .foregroundStyle(WidgetTokens.statusComplete.opacity(0.85))
                    .padding(.top, WidgetTokens.spacingXS)
            }

        case .error:
            HStack(spacing: WidgetTokens.spacingXS + 2) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(WidgetTokens.statusError)

                Text(state.resultPreview.isEmpty ? "An error occurred." : state.resultPreview)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(2)

                Spacer()
            }
            .padding(.top, WidgetTokens.spacingXS)

        case .cancelled:
            Text("Request was cancelled.")
                .font(.caption)
                .foregroundStyle(WidgetTokens.statusIdle)
                .padding(.top, WidgetTokens.spacingXS)
        }
    }
}

// MARK: - Minimal View

extension AgentLiveActivityWidget {

    /// Minimal -- tiny brain icon when another Dynamic Island is active.
    @ViewBuilder
    func minimalView(
        context: ActivityViewContext<AgentActivityAttributes>
    ) -> some View {
        Image(systemName: "brain.head.profile")
            .foregroundStyle(WidgetTokens.primaryBlue)
            .modifier(StatusSymbolEffectModifier(isAnimating: context.state.status.isAnimating))
    }
}

// MARK: - Helpers

extension AgentLiveActivityWidget {

    /// Returns a SwiftUI color for the given status — single-accent
    /// palette only.  Mirrors `Color.status*` in BlueTheme so the
    /// Live Activity matches the macOS StatusPill tinting exactly.
    private func colorForStatus(_ status: AgentLiveStatus) -> Color {
        switch status {
        case .thinking:    return WidgetTokens.statusThinking
        case .callingTool: return WidgetTokens.statusToolCall
        case .streaming:   return WidgetTokens.statusStreaming
        case .complete:    return WidgetTokens.statusComplete
        case .error:       return WidgetTokens.statusError
        case .cancelled:   return WidgetTokens.statusIdle
        }
    }

    /// Formats elapsed seconds into a compact string (e.g. "5s", "1m 12s").
    private func formattedElapsed(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        let remaining = seconds % 60
        if remaining == 0 {
            return "\(minutes)m"
        }
        return "\(minutes)m \(remaining)s"
    }

    /// Convert a raw tool identifier to a short display name.
    private func displayToolName(_ name: String) -> String {
        switch name {
        case "search_files":       return "Search"
        case "open_item":          return "Open"
        case "read_screen":        return "Screen Reader"
        case "read_document":      return "Document Reader"
        case "browse_web":         return "Browser"
        case "manage_notes":       return "Notes"
        case "generate_image":     return "Image Gen"
        case "create_directory":   return "File Manager"
        case "grant_folder_access": return "Folder Access"
        default:
            return name
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }
}

// MARK: - Symbol Effect Modifiers

private struct StatusSymbolEffectModifier: ViewModifier {
    let isAnimating: Bool

    func body(content: Content) -> some View {
        content.symbolEffect(.breathe, options: .repeating, isActive: isAnimating)
    }
}

private struct ToolCallSymbolEffectModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.symbolEffect(.wiggle, options: .repeating, isActive: true)
    }
}

private struct ThinkingSymbolEffectModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.symbolEffect(.breathe, options: .repeating, isActive: true)
    }
}

// MARK: - Supplemental Activity Families

private extension ActivityConfiguration {
    func supplementalActivityFamiliesModifier() -> some WidgetConfiguration {
        return self.supplementalActivityFamilies([.small])
    }
}
