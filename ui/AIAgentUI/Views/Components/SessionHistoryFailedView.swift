//
//  SessionHistoryFailedView.swift
//  AIAgentUI
//

import SwiftUI

/// The open chat's history couldn't load, and why, in the owner's words (`AppState`).
struct HistoryLoadFailure: Equatable, Sendable {
    static let notConnected = "Not connected to the agent."
    static let notFound = "This chat wasn\u{2019}t found."

    let sessionId: String
    let detail: String
}

/// A chat whose history couldn't load says so, with Retry, in the chat itself (2026-10-27: some
/// chats opened blank, and the only sign was the status line). Never the welcome screen, which
/// reads as an empty chat.
struct SessionHistoryFailedView: View {
    static let title = "Couldn\u{2019}t load this chat\u{2019}s history"
    static let retry = "Retry"

    let detail: String
    let retryAction: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            Icon(.alert, size: 22)
                .foregroundStyle(Theme.warning)
            Text(Self.title)
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(Theme.fg1)
            if !detail.isEmpty {
                Text(detail)
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg2)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 360)
            }
            Button(action: retryAction) {
                Label { Text(Self.retry) } icon: { Icon(.refresh, size: 12) }
                    .font(Theme.Fonts.button)
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.vertical, Theme.Spacing.s)
            }
            .buttonStyle(EqualRowButtonStyle())
            .accessibilityHint(Text("Loads this chat\u{2019}s messages again"))
        }
        .accessibilityElement(children: .contain)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if DEBUG
#Preview("History failed · light") {
    SessionHistoryFailedView(detail: "Not connected to the agent.", retryAction: {})
        .frame(width: 520, height: 360)
        .background(Theme.panelBackground)
        .preferredColorScheme(.light)
}

#Preview("History failed · dark") {
    SessionHistoryFailedView(detail: "Session data corrupted", retryAction: {})
        .frame(width: 520, height: 360)
        .background(Theme.panelBackground)
        .preferredColorScheme(.dark)
}

#Preview("History failed · Reduce Motion") {
    SessionHistoryFailedView(detail: "Not connected to the agent.", retryAction: {})
        .frame(width: 520, height: 360)
        .background(Theme.panelBackground)
        .forceReducedMotion()
}
#endif
