//
//  ToolLanesView.swift
//  AIAgentUI
//
//  Lanes by tool type: every call of one tool sits in the same line, so parallel calls
//  (several web lookups at once) read as one row instead of a stack of cards.
//

import SwiftUI

struct ToolLanesView: View {
    let calls: [ToolCall]

    private var lanes: [ToolLaneBoard.Lane] { ToolLaneBoard.lanes(calls) }

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingXS) {
            ForEach(lanes) { lane in
                HStack(spacing: ThemeConstants.spacingS) {
                    Label {
                        Text(Self.title(for: lane.name))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.textPrimary)
                    } icon: {
                        Image(systemName: Self.symbol(for: lane.name))
                            .font(.caption)
                            .foregroundColor(.textSecondary)
                    }
                    .frame(width: 96, alignment: .leading)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(lane.calls) { call in
                                LaneCallChip(call: call)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "\(Self.title(for: lane.name)): \(lane.calls.count) calls, "
                        + "\(lane.runningCount) running")
            }
        }
        .padding(.vertical, ThemeConstants.spacingXS)
    }

    static func title(for tool: String) -> String {
        switch tool {
        case "browse_web": return "Web"
        case "shell": return "Shell"
        case "files": return "Files"
        case "computer_use": return "Computer Use"
        case "read_screen": return "Screen"
        case "manage_notes": return "Notes"
        default: return tool
        }
    }

    static func symbol(for tool: String) -> String {
        switch tool {
        case "browse_web": return "globe"
        case "shell": return "terminal"
        case "files": return "doc"
        case "computer_use": return "cursorarrow.rays"
        case "read_screen": return "macwindow"
        case "manage_notes": return "note.text"
        default: return "wrench.and.screwdriver"
        }
    }
}

private struct LaneCallChip: View {
    let call: ToolCall

    var body: some View {
        HStack(spacing: 5) {
            ToolCallLifecycleIcon(status: call.status, size: 10)
            Text(ToolLaneBoard.label(for: call))
                .font(.caption2.monospaced())
                .foregroundColor(.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .help(call.error ?? call.argumentsSummary)
    }
}

#if DEBUG
#Preview("Lanes") {
    ToolLanesView(calls: [
        ToolCall(name: "browse_web", arguments: ["url": .string("https://developer.apple.com/vz")],
                 status: .success),
        ToolCall(name: "browse_web", arguments: ["query": .string("Containerization start time")],
                 status: .executing),
        ToolCall(name: "browse_web", arguments: ["url": .string("https://github.com/apple")],
                 status: .failed, error: "Timed out"),
        ToolCall(name: "shell", arguments: ["command": .string("pytest -q")], status: .executing),
    ])
    .padding()
}
#endif
