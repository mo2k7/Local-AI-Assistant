//
//  WelcomeView.swift
//  AIAgentUI
//
//  Redesign T02: the live log's empty state (TimelinePanelv2.anatomy.md,
//  `isEmpty` branch): the 48 pt brain ring, a time-aware greeting, one line on
//  how it works, the current mode's suggestions, and the ⌘K hint.
//
//  Suggestions are the app's existing mode-aware ones (`ModeConfig`), not the
//  prototype's demo list; picking one fills the composer (nothing is sent until ⏎).
//

import SwiftUI

// MARK: - Welcome View

struct WelcomeView: View {

    let executionMode: ExecutionMode
    var onSuggestionTapped: (String) -> Void
    /// Opens the ⌘K command palette (T03 Q3). Nil draws the hint as plain text.
    var onOpenPalette: (() -> Void)? = nil

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if staticRendering {
            // Snapshot path (ImageRenderer can't draw scroll views): centred when it fits,
            // otherwise pinned to the top and clipped, never taller than the space it gets,
            // so the composer under it stays whole at the 300 × 400 minimum (Q-QA-3).
            ViewThatFits(in: .vertical) {
                content.frame(maxHeight: .infinity)
                Color.clear
                    .overlay(alignment: .top) { content.fixedSize(horizontal: false, vertical: true) }
                    .clipped()
            }
        } else {
            // Centred when it fits; scrolls when the panel is shorter than the welcome
            // block (Q-QA-3). `minHeight` (not an exact container height) keeps the whole
            // block reachable, so the composer below is never pushed or clipped.
            GeometryReader { proxy in
                ScrollView {
                    content
                        .frame(minHeight: proxy.size.height, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private var content: some View {
            VStack(alignment: .leading, spacing: 20) {
                TimelineRing(size: 48, color: Theme.accent, isActive: false)

                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: TimelineCopy.greeting(hour: Calendar.current.component(.hour, from: Date())))
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(Theme.fg1)
                    Text(verbatim: TimelineCopy.welcomeSubtitle)
                        .font(.system(size: 13.5))
                        .lineSpacing(13.5 * 0.45 - 3)
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(suggestionEntries, id: \.text) { entry in
                        WelcomeSuggestionRow(text: entry.text, systemIcon: entry.icon) {
                            onSuggestionTapped(entry.text)
                        }
                    }
                }
                .padding(.horizontal, -8)

                Button { onOpenPalette?() } label: { paletteHint }
                    .buttonStyle(.plain)
                    .disabled(onOpenPalette == nil)
                    .accessibilityIdentifier("welcome.openPalette")
            }
            .padding(EdgeInsets(top: 24, leading: 22, bottom: 12, trailing: 22))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "⌘K Every action, tool and setting": opens the command palette.
    private var paletteHint: some View {
                HStack(spacing: 8) {
                    Text(verbatim: TimelineCopy.paletteKey)
                        .font(.system(size: 11, weight: .medium).monospaced())
                        .foregroundStyle(Theme.fg2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.fg1.tint(6)))
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                    Text(verbatim: TimelineCopy.everyAction)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.fg2)
                }
                .accessibilityElement(children: .combine)
                .contentShape(Rectangle())
    }

    private var suggestionEntries: [(text: String, icon: String)] {
        executionMode.config.welcomeSuggestions
    }
}

private struct WelcomeSuggestionRow: View {
    let text: String
    let systemIcon: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemIcon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.fg2)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.fg1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Icon(.chevRight, size: 12, weight: .medium)
                    .foregroundStyle(Theme.fg3)
            }
            .padding(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
            .background(RoundedRectangle(cornerRadius: 10).fill(hovering ? Theme.hoverBackground : Theme.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .accessibilityLabel(Text(verbatim: text))
    }
}

// MARK: - Welcome Glow

/// 96pt radiating-brain glow (the pre-redesign welcome mark). Kept for callers
/// outside the panel; the panel's empty state uses `TimelineRing`.
struct WelcomeGlow: View {

    let accentColor: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            accentColor.opacity(0.20),
                            accentColor.opacity(0.0),
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: 48
                    )
                )
            Circle()
                .stroke(accentColor.opacity(0.30), lineWidth: 1.5)
                .padding(14)
            Circle()
                .stroke(accentColor.opacity(0.50), lineWidth: 1.5)
                .padding(26)
            Image(systemName: "brain.head.profile")
                .font(.system(size: 36, weight: .thin))
                .foregroundColor(accentColor)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Preview

#if DEBUG
#Preview("Welcome · Light") {
    WelcomeView(executionMode: .direct, onSuggestionTapped: { _ in })
        .frame(width: 400, height: 460)
        .glassShell()
        .padding(24)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("Welcome · Dark") {
    WelcomeView(executionMode: .plan, onSuggestionTapped: { _ in })
        .frame(width: 400, height: 460)
        .glassShell()
        .padding(24)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("Welcome · Reduce Motion") {
    WelcomeView(executionMode: .teacher, onSuggestionTapped: { _ in })
        .frame(width: 400, height: 460)
        .glassShell()
        .padding(24)
        .redesignPreviewCanvas()
        .forceReducedMotion()
}
#endif
