//
//  SuggestionChip.swift
//  AIAgentUI — Design System
//
//  Pixel-close port of the suggestion chip from
//  `ui_kits/macos-panel/WelcomeView.jsx` lines 47, 71-75.
//
//  Spec:
//    - Padding 8pt vertical × 10pt horizontal, radius 8pt.
//    - Fill: rgba(0,122,255,0.06) = `Color.primaryBlue.opacity(0.06)`.
//    - Border: 0.5pt rgba(0,122,255,0.15) = `Color.primaryBlue.opacity(0.15)`.
//    - Font: caption, lineHeight 1.3.
//    - Inline sparkles icon, 11pt, tinted by current mode color.
//
//  The chip takes its leading icon tint from the `accentColor` parameter so
//  Direct (primary blue), Plan (purple), Teacher (green) variants all work
//  with one component.
//

import SwiftUI

/// An interactive suggestion chip — icon + label tinted primary-blue.
struct DesignSystemSuggestionChip: View {

    let text: String
    var systemIcon: String = "sparkles"
    var accentColor: Color = .primaryBlue
    var action: () -> Void = {}

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accentColor)

                Text(text)
                    .font(.caption)
                    .foregroundColor(.textPrimary)
                    .lineSpacing(1) // ~13 * 1.3 ≈ 17pt line height
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primaryBlue.opacity(isHovered ? 0.10 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primaryBlue.opacity(isHovered ? 0.24 : 0.15), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hovering in
            withAnimation(.smooth(duration: 0.15)) {
                isHovered = hovering
            }
        }
        #endif
        .accessibilityLabel(Text(text))
    }
}

// MARK: - Preview

#if DEBUG
struct DesignSystemSuggestionChip_Previews: PreviewProvider {
    static var previews: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
            DesignSystemSuggestionChip(text: "Organize my Downloads folder")
            DesignSystemSuggestionChip(text: "Find screenshots from last week")
            DesignSystemSuggestionChip(text: "Rename photos by date taken", accentColor: .statusToolCall)
            DesignSystemSuggestionChip(text: "Delete duplicates", accentColor: .statusStreaming)
        }
        .frame(width: 360)
        .padding()
        .background(Color.panelBackground)
    }
}
#endif
