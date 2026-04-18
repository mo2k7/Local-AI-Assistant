//
//  StatusPill.swift
//  AIAgentUI — Design System
//
//  Pixel-close port of the JSX `StatusPill` from
//  `ui_kits/macos-panel/MessageList.jsx` lines 26-50.
//
//  Tinted capsule rendering: status-color at 14% fill, 0.5pt status-color at
//  30% border, status-color 100% text (caption-2, weight 600). For
//  `thinking` / `tool`, three inline 4pt dots scale sequentially (0.2s
//  stagger) as an activity hint.
//

import SwiftUI

/// Kinds of pill statuses — mirrors the JSX `map` keys.
enum StatusPillKind: String, CaseIterable, Sendable {
    case thinking
    case tool
    case streaming
    case error
    case complete

    var defaultLabel: String {
        switch self {
        case .thinking: return "Thinking"
        case .tool: return "Tool call"
        case .streaming: return "Streaming"
        case .error: return "Error"
        case .complete: return "Complete"
        }
    }

    var color: Color {
        switch self {
        case .thinking: return .statusThinking
        case .tool: return .statusToolCall
        case .streaming: return .statusStreaming
        case .error: return .statusError
        case .complete: return .statusComplete
        }
    }

    var animatesDots: Bool {
        switch self {
        case .thinking, .tool: return true
        default: return false
        }
    }

    /// Map an `AgentStatus` to the closest pill kind.
    static func from(_ status: AgentStatus) -> StatusPillKind {
        switch status {
        case .thinking, .planning, .planReady, .connecting: return .thinking
        case .callingTool, .awaitingApproval, .executingPlan, .capturingScreen: return .tool
        case .streaming: return .streaming
        case .error: return .error
        case .complete, .idle: return .complete
        }
    }
}

/// A tinted status capsule with an optional activity-dot row + elapsed timer.
///
/// Usage mirrors the JSX `<StatusPill kind="thinking" elapsed={1.2} />`.
struct StatusPill: View {

    // MARK: - Public API

    let kind: StatusPillKind
    var label: String? = nil
    var elapsed: TimeInterval? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dotPhase: Int = 0

    private let dotTimer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 6) {
            if kind.animatesDots {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .fill(kind.color)
                            .frame(width: 4, height: 4)
                            .scaleEffect(!reduceMotion && dotPhase == i ? 1.0 : 0.6)
                            .opacity(!reduceMotion && dotPhase == i ? 1.0 : 0.55)
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: dotPhase)
            }

            Text(label ?? kind.defaultLabel)
                .font(.caption2.weight(.semibold))
                .foregroundColor(kind.color)

            if let elapsed = elapsed {
                Text("· \(formattedElapsed(elapsed))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(kind.color.opacity(0.75))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(kind.color.opacity(0.14))
        )
        .overlay(
            Capsule().stroke(kind.color.opacity(0.30), lineWidth: 0.5)
        )
        .onReceive(dotTimer) { _ in
            guard kind.animatesDots, !reduceMotion else { return }
            dotPhase = (dotPhase + 1) % 3
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(label ?? kind.defaultLabel))
    }

    private func formattedElapsed(_ value: TimeInterval) -> String {
        if value < 60 { return String(format: "%.1fs", value) }
        let mins = Int(value) / 60
        let secs = value.truncatingRemainder(dividingBy: 60)
        return String(format: "%d:%04.1f", mins, secs)
    }
}

// MARK: - Preview

#if DEBUG
struct StatusPill_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: 10) {
            StatusPill(kind: .thinking, elapsed: 1.2)
            StatusPill(kind: .tool, label: "search_files", elapsed: 2.3)
            StatusPill(kind: .streaming)
            StatusPill(kind: .error, label: "Network failed")
            StatusPill(kind: .complete, elapsed: 4.7)
        }
        .padding()
        .background(Color.panelBackground)
    }
}
#endif
