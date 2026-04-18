//
//  AmbientRing.swift
//  AIAgentUI — Design System
//
//  Pixel-close port of the JSX `AmbientRing` component from
//  `ui_kits/macos-panel/AmbientHeader.jsx` (lines 4-23).
//
//  Layout:
//    - Outer ring: 1.5pt border, status color, opacity 0.35, pulse animation
//      1.6s ease-in-out when animating.
//    - Inner ring: inset 4pt, 1.2pt border, status color, opacity 0.55.
//    - Center: SF Symbol `brain.head.profile`, size = 0.55 × total, weight .medium.
//    - Activity dot (when status != idle): 7pt circle, status color fill,
//      1.5pt white border, positioned bottom-right at -1pt offset.
//
//  This is the shared primitive consumed by the AmbientHeader (macOS panel)
//  and the WelcomeView radiating glow. Agents W/X/Y/Z may also reuse it.
//

import SwiftUI

/// A compact animated status ring + brain glyph + activity dot.
///
/// The visual language is token-driven — the status color is sourced from
/// `Color.status*` tokens in `BlueTheme.swift`. No custom SVG is used.
struct AmbientRing: View {

    // MARK: - Public API

    /// Agent runtime status drives color + pulse behaviour.
    let status: AgentStatus

    /// Total rendered size (both width and height). Default 28pt matches
    /// JSX AmbientHeader.
    var size: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    // MARK: - Body

    var body: some View {
        ZStack {
            // Outer ring — 1.5pt stroke at 0.35 opacity, pulses when animating
            Circle()
                .stroke(statusColor, lineWidth: 1.5)
                .opacity(reduceMotion || !shouldAnimateRing ? 0.35 : (isPulsing ? 0.15 : 0.35))
                .frame(width: size, height: size)

            // Inner ring — inset 4pt, 1.2pt stroke at 0.55 opacity
            Circle()
                .stroke(statusColor, lineWidth: 1.2)
                .opacity(0.55)
                .frame(width: max(size - 8, 0), height: max(size - 8, 0))

            // Center brain glyph (SF Symbol, 0.55 × size, .medium weight)
            Image(systemName: "brain.head.profile")
                .font(.system(size: size * 0.55, weight: .medium))
                .foregroundColor(statusColor)

            // Activity dot (when not idle): 7pt circle, bottom-right
            if showsActivityDot {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.85), lineWidth: 1.5)
                    )
                    .offset(x: (size / 2) - 2.5, y: (size / 2) - 2.5)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            guard shouldAnimateRing && !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
        .onChange(of: shouldAnimateRing) { _, animate in
            if animate && !reduceMotion {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    isPulsing = false
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Derived state

    /// Status → token color mapping, mirrors JSX AmbientHeader.jsx lines 5-8.
    private var statusColor: Color {
        switch status {
        case .idle: return .statusIdle
        case .connecting: return .statusConnecting
        case .thinking, .planning, .planReady: return .statusThinking
        case .callingTool, .awaitingApproval, .executingPlan, .capturingScreen: return .statusToolCall
        case .streaming: return .statusStreaming
        case .error: return .statusError
        case .complete: return .statusComplete
        }
    }

    /// Matches JSX `animating = status !== 'idle' && status !== 'complete'`.
    private var shouldAnimateRing: Bool {
        switch status {
        case .idle, .complete: return false
        default: return true
        }
    }

    /// Matches JSX `status !== 'idle'`.
    private var showsActivityDot: Bool {
        if case .idle = status { return false }
        return true
    }
}

// MARK: - Preview

#if DEBUG
struct AmbientRing_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 24) {
            HStack(spacing: 20) {
                AmbientRing(status: .idle)
                AmbientRing(status: .thinking)
                AmbientRing(status: .callingTool(toolName: "search"))
                AmbientRing(status: .streaming)
                AmbientRing(status: .error(message: "x"))
                AmbientRing(status: .complete)
            }

            HStack(spacing: 20) {
                AmbientRing(status: .thinking, size: 36)
                AmbientRing(status: .streaming, size: 48)
                AmbientRing(status: .callingTool(toolName: "x"), size: 64)
            }
        }
        .padding()
        .background(Color.panelBackground)
    }
}
#endif
