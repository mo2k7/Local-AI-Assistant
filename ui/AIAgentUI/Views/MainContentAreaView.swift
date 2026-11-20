//
//  MainContentAreaView.swift
//  AIAgentUI
//

import SwiftUI

// State wrapper for fullScreenCover to avoid timing/nil races
struct DocumentURLWrapper: Identifiable {
    let id = UUID()
    let url: URL
}

/// The panel's middle: the live log (or the welcome state), the terminal drawer
/// under it, and the document viewer that opens from links in replies.
/// Isolated from `MainPanelView` so streaming doesn't re-render the header.
struct MainContentAreaView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState = .shared
    @ObservedObject var recorder: TimelineRunRecorder

    // State for the Document Viewer
    @State private var documentWrapper: DocumentURLWrapper?

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                mainContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Bottom drawer for the shell tool. It observes only ShellState, so a
                // command streaming output never re-renders the log above it. Its body
                // takes at most 40% of this area.
                TerminalDrawerView(state: .shared, availableHeight: proxy.size.height)
                    // "Open Terminal Panel" in the drawer opens the full window's Terminal tab (T06).
                    .environment(\.openTerminalPanel, { AppNavigation.shared.openFullWindow(tab: .terminal) })
            }
        }
    }

    private var mainContent: some View {
        Group {
            if appState.isSessionHistoryLoading {
                SessionHistoryLoadingView()
            } else if let failure = appState.historyLoadFailure,
                      failure.sessionId == appState.activeSessionId, chatState.messageRows.isEmpty {
                SessionHistoryFailedView(detail: failure.detail) {
                    Task { @MainActor in await appState.retryHistoryLoad() }
                }
                .transition(.opacity)
            } else if chatState.messageRows.isEmpty {
                WelcomeView(
                    executionMode: appState.executionMode,
                    onSuggestionTapped: { text in
                        chatState.currentInput = text
                    },
                    onOpenPalette: { AppNavigation.shared.palette.open() }
                )
                .transition(.opacity)
            } else {
                MessageListView(
                    rows: chatState.messageRows,
                    sessionId: appState.activeSessionId,
                    hasOlderMessages: chatState.hasOlderMessages,
                    hasNewerMessages: chatState.hasNewerMessages,
                    isLoadingOlderMessages: chatState.isLoadingOlderMessages,
                    status: chatState.status,
                    statusDetail: chatState.statusDetail,
                    activeToolCall: chatState.currentToolCall,
                    approvalResponder: appState.approvalResponder,
                    browseNotice: chatState.activeBrowsePolicyNotice,
                    isCancellationInFlight: chatState.isCancellationInFlight,
                    ledger: recorder.ledger,
                    reconnectAndRetry: { prompt in
                        // Reconnect, then put the prompt back in the composer: the owner
                        // sends it again (nothing re-runs on its own).
                        Task { @MainActor in
                            await appState.reconnect()
                            if chatState.currentInput.isEmpty { chatState.currentInput = prompt }
                        }
                    },
                    runAgain: { prompt in
                        if chatState.currentInput.isEmpty { chatState.currentInput = prompt }
                    },
                    stopResponse: { Task { @MainActor in await appState.stopChat() } },
                    stopAndRetry: { prompt in
                        Task { @MainActor in
                            await appState.cancel()
                            if chatState.currentInput.isEmpty { chatState.currentInput = prompt }
                        }
                    },
                    editInSettings: { ruleID in AppNavigation.shared.editInSettings(ruleID: ruleID) },
                    showLog: { AppNavigation.shared.showLog() },
                    reviewPlan: { call in
                        PlanReviewCoordinator.shared.reviewPlan(call, taskTitle: Self.taskTitle(chatState))
                    },
                    receiptForRun: { ReceiptCenter.shared.receipt(forRun: $0) },
                    onLoadOlderMessages: {
                        await appState.loadOlderMessages()
                    },
                    onRestoreLatestMessages: {
                        await appState.restoreLatestMessagesWindow()
                    }
                )
                // Session 4 (Projects): a search step's past chats open here, checked against the app's own
                // sessions and this chat's project (TimelinePastChats.openable).
                .environment(\.pastChatOpener, PastChatOpener(current: appState.activeSessionId, chats: .shared) { id in
                    guard let session = appState.sessions.first(where: { $0.sessionId == id }) else { return }
                    Task { await appState.switchSession(session) }
                })
                .transition(.opacity)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            // Intercept link clicks and route to Document Viewer
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                documentWrapper = DocumentURLWrapper(url: url)
            }
            return .handled
        })
        #if os(iOS)
        // Native iOS full screen cover — covers everything including parent views.
        // Using 'item:' instead of 'isPresented:' guarantees the URL is non-nil upon evaluation, fixing the blank screen bug.
        .fullScreenCover(item: $documentWrapper) { wrapper in
            ZStack {
                Color(UIColor.systemBackground).edgesIgnoringSafeArea(.all)
                DocumentViewerModal(url: wrapper.url) {
                    documentWrapper = nil
                }
                .overlay(
                    SiriMeshAnimationView(cornerRadius: 0, lineWidth: 2.0)
                        .allowsHitTesting(false)
                )
            }
        }
        #else
        // macOS: floating overlay window
        .overlay(
            Group {
                if let wrapper = documentWrapper {
                    GeometryReader { geo in
                        ZStack {
                            Theme.scrim
                                .edgesIgnoringSafeArea(.all)
                                .onTapGesture {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                        documentWrapper = nil
                                    }
                                }

                            DocumentViewerModal(url: wrapper.url) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                    documentWrapper = nil
                                }
                            }
                            .frame(
                                width: min(geo.size.width * 0.85, 1200),
                                height: min(geo.size.height * 0.85, 900)
                            )
                            // The viewer draws its own 1a window chrome and glass (T09 Q3):
                            // clipped at its window radius, no fill or mesh border here.
                            .clipShape(RoundedRectangle(cornerRadius: DocViewerMetrics.windowRadius, style: .continuous))
                            // Window depth (`--depth-base-shadow`), not an ad-hoc shadow.
                            .themeShadow(.base)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .edgesIgnoringSafeArea(.all)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    .zIndex(100)
                }
            }
        )
        #endif
    }
}

extension MainContentAreaView {
    /// The plan window's title: the first line of the owner's last prompt, if any.
    static func taskTitle(_ chat: ChatState) -> String? {
        guard let prompt = chat.messageRows.last(where: { $0.role == .user })?.content else { return nil }
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > 80 ? String(trimmed.prefix(80)) + "…" : trimmed
    }
}
