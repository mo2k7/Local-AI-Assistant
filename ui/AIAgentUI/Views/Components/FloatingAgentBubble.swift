//
//  FloatingAgentBubble.swift
//  AIAgentUI
//
//  Floating draggable brain bubble that triggers the agent search overlay.
//  Rendered inside a PassThroughWindow so it floats above all app content.
//  Supports drag repositioning, tap to expand, long-press context menu,
//  and a breathing shadow animation at idle. The ambient brain glyph +
//  status ring + activity dot are delegated to the shared DesignSystem
//  `AmbientRing` component so this bubble stays visually consistent with
//  the macOS panel's ambient header.
//

#if os(iOS)

import SwiftUI

/// Floating draggable brain bubble that triggers the agent search.
struct FloatingAgentBubble: View {
    @ObservedObject var state: FloatingSearchState
    @State private var dragOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var breathePhase: Bool = false

    private let bubbleSize: CGFloat = 52
    private let ringSize: CGFloat = 36

    /// Maps the floating-search lifecycle onto the shared `AgentStatus`
    /// vocabulary consumed by `AmbientRing`. The bubble mirrors whatever the
    /// macOS panel would show for the same runtime state.
    private var ambientStatus: AgentStatus {
        if state.isExecuting {
            if let active = state.toolCalls.last(where: { $0.status == .executing }) {
                return .callingTool(toolName: active.name)
            }
            return .thinking
        }
        if state.errorMessage != nil && !state.hasResult {
            return .error(message: state.errorMessage ?? "")
        }
        if state.hasResult {
            return .complete
        }
        return .idle
    }

    var body: some View {
        ZStack {
            // Breathing shadow (idle) — animates the shadow, NOT the icon.
            // The frosted capsule beneath keeps the glyph legible against
            // any backdrop.
            Circle()
                .fill(.thinMaterial)
                .frame(width: bubbleSize, height: bubbleSize)
                .overlay(
                    Circle()
                        .stroke(Color.glassStroke.opacity(0.5), lineWidth: 0.5)
                )
                .shadow(
                    color: Color.primaryBlue.opacity(breathePhase ? 0.38 : 0.18),
                    radius: breathePhase ? 18 : 10,
                    x: 0,
                    y: breathePhase ? 8 : 4
                )
                .onAppear {
                    withAnimation(
                        .easeInOut(duration: 2.0)
                        .repeatForever(autoreverses: true)
                    ) {
                        breathePhase = true
                    }
                }

            // Shared DesignSystem `AmbientRing` — handles brain glyph,
            // pulsing ring, activity dot. The status mapping drives color
            // and animation behavior identically to the macOS panel.
            AmbientRing(status: ambientStatus, size: ringSize)
        }
        .frame(width: bubbleSize + 20, height: bubbleSize + 20)
        .contentShape(Circle())
        .scaleEffect(isDragging ? 1.1 : 1.0)
        .hoverEffect(.lift)
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isDragging)
        .onTapGesture {
            let impact = UIImpactFeedbackGenerator(style: .medium)
            impact.impactOccurred()
            state.expand()
        }
        .simultaneousGesture(
            DragGesture()
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                    }
                    dragOffset = value.translation
                }
                .onEnded { value in
                    isDragging = false
                    let newX = state.bubblePosition.x + value.translation.width
                    let newY = state.bubblePosition.y + value.translation.height

                    // Clamp to screen bounds with padding
                    let screenBounds = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }.first?.screen.bounds
                        ?? CGRect(x: 0, y: 0, width: 390, height: 844)
                    let padding: CGFloat = 28
                    let clampedX = min(max(newX, padding), screenBounds.width - padding)
                    let clampedY = min(max(newY, padding + 50), screenBounds.height - padding - 40)

                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        state.bubblePosition = CGPoint(x: clampedX, y: clampedY)
                        dragOffset = .zero
                    }
                    state.saveBubblePosition()
                }
        )
        .offset(x: dragOffset.width, y: dragOffset.height)
        .contextMenu {
            Button {
                state.clearResult()
                state.expand()
            } label: {
                Label("New Search", systemImage: "plus.magnifyingglass")
            }

            if !state.recentQueries.isEmpty {
                Menu {
                    ForEach(state.recentQueries.prefix(5), id: \.self) { recentQuery in
                        Button(recentQuery) {
                            // Clear first, then set the query so clearResult() doesn't wipe it.
                            state.clearResult()
                            state.query = recentQuery
                            state.expand()
                        }
                    }
                } label: {
                    Label("Recent Queries", systemImage: "clock.arrow.circlepath")
                }
            }

            Divider()

            Button(role: .destructive) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    state.isVisible = false
                }
            } label: {
                Label("Hide", systemImage: "eye.slash")
            }
        }
    }
}

#endif
