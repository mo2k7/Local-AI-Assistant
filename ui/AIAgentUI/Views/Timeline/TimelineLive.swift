//
//  TimelineLive.swift
//  AIAgentUI
//
//  Redesign T02: reads the existing live state (`ChatState`, `AppState`,
//  `ConnectionState`) for the timeline. No new state, no new IPC.
//

import SwiftUI

@MainActor
enum TimelineLive {
    /// The PENDING owner approval, if the live tool call is one (same rule the chat
    /// list used): a response being cancelled no longer waits, so its card goes away.
    static func pendingApproval(toolCall: ToolCall?, isCancellationInFlight: Bool) -> ApprovalCardModel.Request? {
        guard !isCancellationInFlight, let call = toolCall,
              ApprovalRouting.route(for: call) == .inlineCard
        else { return nil }
        return ApprovalCardModel.Request(toolCall: call)
    }

    static func snapshot(rows: [MessageRowModel]) -> [TimelineRowSnapshot] {
        rows.map {
            TimelineRowSnapshot(id: $0.id, role: $0.role, content: $0.content, timestamp: $0.timestamp,
                                isStreaming: $0.isStreaming, toolCall: $0.toolCall, laneCalls: $0.laneCalls)
        }
    }

    static func liveSnapshot(chat: ChatState, app: AppState, isConnected: Bool) -> TimelineLiveSnapshot {
        let streamingRow = chat.messageRows.last { $0.role == .assistant && $0.isStreaming }
        return TimelineLiveSnapshot(
            streamingRowID: streamingRow?.id,
            status: chat.status,
            toolCall: chat.currentToolCall,
            pendingApprovalID: pendingApproval(
                toolCall: chat.currentToolCall, isCancellationInFlight: chat.isCancellationInFlight)?.approvalId,
            isCancellationInFlight: chat.isCancellationInFlight,
            isConnected: isConnected,
            mode: app.executionMode,
            deepThink: app.deepThinkEnabled,
            attachmentCount: app.droppedFilePaths.count, usage: chat.lastResultUsage,
            toolCalls: streamingRow?.laneCalls ?? [])
    }
}

/// Feeds the run recorder from the live state. Invisible; it lives beside the panel
/// so the ledger keeps recording whichever view is on screen.
struct TimelineRecorderDriver: View {
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState
    @ObservedObject var connectionState: ConnectionState
    let recorder: TimelineRunRecorder

    var body: some View {
        let snapshot = TimelineLive.liveSnapshot(
            chat: chatState, app: appState, isConnected: connectionState.isConnected)
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { recorder.observe(snapshot) }
            .onChange(of: snapshot) { _, value in recorder.observe(value) }
    }
}
