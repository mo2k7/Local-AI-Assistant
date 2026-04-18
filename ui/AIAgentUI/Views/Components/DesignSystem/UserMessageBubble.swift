//
//  UserMessageBubble.swift
//  AIAgentUI — Design System
//
//  Pixel-close port of the JSX `UserBubble` from
//  `ui_kits/macos-panel/MessageList.jsx` lines 3-11.
//
//  Spec:
//    - Right-aligned, maxWidth ≈ 75% of container (JSX behaviour).
//    - Padding 8pt vertical × 12pt horizontal, radius 12pt.
//    - Fill: `Color.primaryBlue` (#007AFF), no gradient.
//    - Text: white, body font 14pt, lineHeight ≈ 1.35 (lineSpacing ≈ 4).
//    - Shadow: 0 1pt 2pt rgba(0,0,0,0.1).
//

import SwiftUI

/// Primary-blue right-aligned message bubble.
///
/// Used for lightweight rendering where the complex markdown support of
/// `ResponseBubble` is not needed (e.g. previews, simple transcripts, Siri
/// snippets, DocumentChatOverlay).
struct UserMessageBubble: View {

    let text: String

    /// Absolute maximum width of the bubble. The JSX default is 75% of a
    /// 400pt panel ≈ 300pt, which we cap at 540pt for wider hosts.
    var maxBubbleWidth: CGFloat = 540

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 40) // guarantees ~25% right-gutter when wide

            Text(text)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .lineSpacing(4) // ~14 * 1.35 ≈ 19pt line height
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.primaryBlue)
                )
                .shadow(color: Color.black.opacity(0.10), radius: 2, x: 0, y: 1)
                .frame(maxWidth: maxBubbleWidth, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("You: \(text)"))
    }
}

// MARK: - Preview

#if DEBUG
struct UserMessageBubble_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 4) {
            UserMessageBubble(text: "Organize my Downloads folder")
            UserMessageBubble(text: "A longer message that should wrap over two or three lines to demonstrate how the maxWidth 75% behaves.")
            UserMessageBubble(text: "Short.")
        }
        .frame(width: 420)
        .padding()
        .background(Color.panelBackground)
    }
}
#endif
