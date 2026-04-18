//
//  WelcomeView.swift
//  AIAgentUI
//
//  Pixel-close port of `ui_kits/macos-panel/WelcomeView.jsx`.
//
//  Layout:
//    - 96pt radiating brain glow (radial gradient + 2 concentric inner rings
//      + centered brain.head.profile at 36pt).
//    - Greeting (title-2) + sub (subheadline) — time-aware.
//    - ModePicker (Direct/Plan/Teacher) from the shared DesignSystem.
//    - 2×2 grid of tinted suggestion chips.
//

import SwiftUI

// MARK: - Welcome View

/// Mode-aware welcome screen shown when the conversation is empty.
struct WelcomeView: View {

    let executionMode: ExecutionMode
    var onSuggestionTapped: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)

            // Radiating brain glow — the JSX `glow` element.
            WelcomeGlow(accentColor: modeTint)
                .frame(width: 96, height: 96)

            // Greeting + subheadline
            VStack(spacing: 2) {
                Text(greeting)
                    .font(.title2.weight(.semibold))
                    .foregroundColor(.textPrimary)
                    .multilineTextAlignment(.center)

                Text("How can I help with your files?")
                    .font(.subheadline)
                    .foregroundColor(.textSecondary)
                    .multilineTextAlignment(.center)
            }

            // Direct/Plan/Teacher mode picker — shared DesignSystem component.
            ModePicker(
                options: ModePickerOption.defaults,
                selectedId: Binding(
                    get: { executionMode.rawValue },
                    set: { newId in
                        if let mode = ExecutionMode(rawValue: newId) {
                            AppState.shared.setExecutionMode(mode)
                        }
                    }
                )
            )

            // 2×2 suggestion chip grid.
            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible())],
                spacing: 6
            ) {
                ForEach(suggestionEntries, id: \.text) { entry in
                    DesignSystemSuggestionChip(
                        text: entry.text,
                        systemIcon: entry.icon,
                        accentColor: modeTint
                    ) {
                        onSuggestionTapped(entry.text)
                    }
                }
            }
            .frame(maxWidth: 360)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }

    // MARK: - Derived content

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 0..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    private var modeTint: Color {
        executionMode.config.themeColor
    }

    private var suggestionEntries: [(text: String, icon: String)] {
        executionMode.config.welcomeSuggestions
    }
}

// MARK: - Welcome Glow

/// 96pt radiating-brain glow — 3 concentric elements + SF Symbol center.
struct WelcomeGlow: View {

    let accentColor: Color

    var body: some View {
        ZStack {
            // Radial gradient (inset 0): `circle, ${color}33 → transparent 70%`.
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

            // Inner ring 1: inset 14pt, 1.5pt stroke, opacity 0.3.
            Circle()
                .stroke(accentColor.opacity(0.30), lineWidth: 1.5)
                .padding(14)

            // Inner ring 2: inset 26pt, 1.5pt stroke, opacity 0.5.
            Circle()
                .stroke(accentColor.opacity(0.50), lineWidth: 1.5)
                .padding(26)

            // Center brain glyph: 36pt, .thin weight (JSX strokeWidth 1.4).
            Image(systemName: "brain.head.profile")
                .font(.system(size: 36, weight: .thin))
                .foregroundColor(accentColor)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Preview

#if DEBUG
struct WelcomeView_Previews: PreviewProvider {
    static var previews: some View {
        VStack {
            WelcomeView(executionMode: .direct, onSuggestionTapped: { _ in })
        }
        .frame(width: 400, height: 560)
        .background(Color.panelBackground)
    }
}
#endif
