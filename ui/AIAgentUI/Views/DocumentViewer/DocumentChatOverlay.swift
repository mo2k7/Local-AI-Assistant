//
//  DocumentChatOverlay.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Floating contextual chat history over Document Viewer
//

import SwiftUI

/// A floating, bottom-anchored chat view overlaid onto the document.
/// Reuses the global `ChatState` via `appState` within the existing session.
///
/// Performance notes:
/// - Thought bubble visibility uses explicit animation values, not implicit
/// - History restoration runs once on appear and scans in reverse for O(recent) speed
/// - InputField is isolated so streaming text changes don't re-measure it
struct DocumentChatOverlay: View {
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState = .shared
    let documentURL: URL

    @State private var localThoughtBubbleText: String? = nil
    @State private var isDocumentInteractionActive: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    
    /// Whether the thought bubble should be visible
    private var showBubble: Bool {
        chatState.status.isBusy || (localThoughtBubbleText != nil && !localThoughtBubbleText!.isEmpty)
    }
    
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            // Status + assistant bubble — shown/hidden with smooth animation
            if showBubble {
                contextualBubbleStack
                    .padding(.bottom, ThemeConstants.spacingS)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .bottom)),
                        removal: .opacity
                    ))
            }

            // Pill-shaped Input Area
            inputArea
                .padding(.horizontal, ThemeConstants.spacingM)
                .padding(.bottom, ThemeConstants.spacingL)
                .padding(.top, ThemeConstants.spacingXS)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: showBubble)
        .onChange(of: chatState.status) { _, newStatus in
            // Capture when the agent finishes — completion sets `.complete`
            // first and `.idle` only arrives ~2s later, so gating on `.idle`
            // blanked the bubble for that gap. Use `!isBusy` so `.complete`
            // captures immediately (M-7).
            if !newStatus.isBusy && isDocumentInteractionActive {
                // Capture the final assistant response for this interaction
                if let lastMsg = chatState.messageRows.last, lastMsg.role == .assistant {
                    localThoughtBubbleText = lastMsg.content
                }
                isDocumentInteractionActive = false
            }
        }
        .onAppear {
            restoreDocumentContext()
        }
    }
    
    /// Scans session history in reverse for O(recent) performance.
    ///
    /// NOTE (L): this matches on `row.content.contains(docName)`, but user
    /// prompts are raw natural-language text that rarely contain the
    /// document's filename verbatim, so restoration usually no-ops.
    /// Fixing it properly needs a per-message document association
    /// threaded through `ChatState`, which is out of scope here (and would
    /// be invasive), so the heuristic is left as-is.
    private func restoreDocumentContext() {
        let rows = chatState.messageRows
        let docName = documentURL.lastPathComponent
        
        // Walk backwards — most recent interaction is what we want
        for i in stride(from: rows.count - 1, through: 0, by: -1) {
            let row = rows[i]
            if row.role == .user && row.content.contains(docName) {
                if i + 1 < rows.count {
                    let nextRow = rows[i + 1]
                    if nextRow.role == .assistant && !nextRow.content.isEmpty {
                        localThoughtBubbleText = nextRow.content
                        return
                    }
                }
            }
        }
    }
    
    /// Stacks a StatusPill (while busy) above the AssistantMessageBubble.
    /// Consumes the shared DesignSystem components so this overlay speaks the
    /// same visual vocabulary as the macOS panel.
    private var contextualBubbleStack: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
            if chatState.status.isBusy {
                HStack {
                    StatusPill(
                        kind: StatusPillKind.from(chatState.status),
                        label: statusPillLabel
                    )
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, ThemeConstants.spacingM)
            }

            if chatState.status.isBusy && !chatState.streamingText.isEmpty {
                AssistantMessageBubble(
                    text: chatState.streamingText,
                    isStreaming: true
                )
            } else if !chatState.status.isBusy,
                      let finalText = localThoughtBubbleText,
                      !finalText.isEmpty {
                AssistantMessageBubble(text: finalText)
            }
        }
        .frame(maxWidth: 800)
    }

    /// Resolve a compact label for the status pill, preferring tool names
    /// and detail text when they're short enough to read inline.
    private var statusPillLabel: String? {
        if let toolName = chatState.status.toolName { return toolName }
        let detail = chatState.statusDetail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty, detail.count <= 32 { return detail }
        return nil
    }

    /// The glassmorphic chat input bar with a pill / capsule shape
    private let chatBarRadius: CGFloat = 28
    
    private var inputArea: some View {
        // Bind directly to `chatState.currentInput` (the shared field
        // `AppState.sendPrompt` reads, clears, and — on a failed send —
        // restores). Binding to a local `@State` here meant a restored
        // value never appeared and the user's typed text was lost (M-8).
        InputField(
            text: $chatState.currentInput,
            placeholder: "Ask about this document...",
            isDisabled: chatState.status.isBusy,
            isBusy: chatState.status.isBusy,
            onSubmit: submitMessage
        )
        .clipShape(RoundedRectangle(cornerRadius: chatBarRadius, style: .continuous))
        .background(
            // Animated Siri glow tightly hugging the pill shape
            SiriMeshAnimationView(
                cornerRadius: chatBarRadius,
                lineWidth: 2.5
            )
            .clipShape(RoundedRectangle(cornerRadius: chatBarRadius + 2, style: .continuous))
            .padding(-2)
        )
        .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 5)
        .frame(maxWidth: 800)
    }
    
    private func submitMessage() {
        let text = chatState.currentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !chatState.status.isBusy else { return }
        // `sendPrompt()` owns reading/clearing `currentInput` (and
        // restoring it on failure), so don't pre-clear it here (M-8).
        localThoughtBubbleText = nil
        isDocumentInteractionActive = true
        Task {
            await appState.sendPrompt()
        }
    }
}
