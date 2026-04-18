//
//  AssistantMessageBubble.swift
//  AIAgentUI — Design System
//
//  Pixel-close port of the JSX `AssistantBubble` from
//  `ui_kits/macos-panel/MessageList.jsx` lines 13-24.
//
//  Spec:
//    - Left-aligned, maxWidth 85% of container.
//    - Padding 8pt vertical × 12pt horizontal, radius 12pt.
//    - Fill: `.thinMaterial` backdrop (~ rgba(255,255,255,0.7) + blur).
//    - Border: 0.5pt rgba(60,60,67,0.12) ≈ `Color.glassStroke`.
//    - Text: fg-1, body 14pt, lineHeight 1.45 (lineSpacing ≈ 6).
//    - Streaming caret: inline 7pt × 14pt rectangle, `Color.statusStreaming`,
//      2pt left margin, blink 1s.
//

import SwiftUI

/// Frosted left-aligned assistant message bubble with optional streaming
/// caret.
///
/// For production markdown-rich rendering the panel still uses
/// `ResponseBubble`. This simpler bubble is the canonical visual vocabulary
/// for secondary surfaces (overlays, Siri snippet continuations, document
/// chat overlay, previews) where token-driven plain text is sufficient.
struct AssistantMessageBubble: View {

    let text: String
    var isStreaming: Bool = false
    var maxBubbleWidth: CGFloat = 620

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var caretVisible: Bool = true

    private let caretTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            bubble
                .frame(maxWidth: maxBubbleWidth, alignment: .leading)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    private var bubble: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(text)
                .font(.system(size: 14))
                .foregroundColor(.textPrimary)
                .lineSpacing(6) // ~14 * 1.45 ≈ 20pt line height
                .fixedSize(horizontal: false, vertical: true)

            if isStreaming {
                StreamingCaret(visible: caretVisible)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.thinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.glassStroke.opacity(0.55), lineWidth: 0.5)
        )
        .onReceive(caretTimer) { _ in
            guard isStreaming, !reduceMotion else { return }
            caretVisible.toggle()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Assistant: \(text)"))
        .accessibilityHint(isStreaming ? Text("Still generating") : Text(""))
    }
}

/// 7pt × 14pt blinking caret rendered inline with the text.
private struct StreamingCaret: View {
    let visible: Bool

    var body: some View {
        Rectangle()
            .fill(Color.statusStreaming)
            .frame(width: 7, height: 14)
            .opacity(visible ? 1.0 : 0.15)
            .padding(.leading, 2)
            .animation(.easeInOut(duration: 0.2), value: visible)
    }
}

// MARK: - Preview

#if DEBUG
struct AssistantMessageBubble_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: 4) {
            AssistantMessageBubble(text: "Found 24 screenshots. I'll group them by date taken and move each into a dated subfolder.")
            AssistantMessageBubble(text: "Still thinking", isStreaming: true)
            AssistantMessageBubble(text: "Short.")
        }
        .frame(width: 420)
        .padding()
        .background(
            LinearGradient(colors: [.blue.opacity(0.2), .purple.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
    }
}
#endif
