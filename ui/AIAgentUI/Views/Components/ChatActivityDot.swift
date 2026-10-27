//
//  ChatActivityDot.swift
//  AIAgentUI
//
//  Session 6 · A chat's live dot in the sidebar: blue and breathing while it answers, orange
//  when it needs you, blue when a new answer waits unseen, red when it failed off screen.
//  It observes only its own chat's entry, so another chat's update never redraws this row.
//

import SwiftUI

struct ChatActivityDot: View {
    let entry: ChatActivityEntry

    static let diameter: CGFloat = 7

    var body: some View {
        let activity = entry.activity
        if let label = activity.label {
            Circle()
                .fill(Self.color(activity))
                .frame(width: Self.diameter, height: Self.diameter)
                .breathing(activity == .working)
                .accessibilityElement()
                .accessibilityLabel(label)
                .help(label)
        }
    }

    static func color(_ activity: ChatActivity) -> Color {
        switch activity {
        case .working, .finished, .idle: return Theme.accent
        case .needsYou: return Theme.warning
        case .failed: return Theme.danger
        }
    }
}

#if DEBUG
@MainActor
private func previewRows() -> some View {
    let chats = ParallelChats()
    let rows: [(String, ChatActivity)] = [("Trip plan", .working), ("Fix the bug", .needsYou),
                                          ("Budget", .finished), ("Report", .failed), ("Notes", .idle)]
    for (title, activity) in rows {
        switch activity {
        case .working: chats.began(title)
        case .needsYou: chats.receive(title, .status(.awaitingApproval(detail: ""), nil))
        case .finished: chats.receive(title, .finished(.completed(content: nil)))
        case .failed: chats.receive(title, .finished(.failed(message: "x", code: nil, data: nil)))
        case .idle: break
        }
    }
    return VStack(alignment: .leading, spacing: 8) {
        ForEach(rows, id: \.0) { title, _ in
            HStack(spacing: 8) {
                Image(systemName: "bubble.left")
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                ChatActivityDot(entry: chats.entry(title))
            }
        }
    }
    .padding(16)
    .frame(width: 240)
}

#Preview("Chat activity dots · Light") { previewRows().preferredColorScheme(.light) }
#Preview("Chat activity dots · Dark") { previewRows().preferredColorScheme(.dark) }
#Preview("Chat activity dots · Reduce Motion") {
    previewRows().forceReducedMotion()
}
#endif
