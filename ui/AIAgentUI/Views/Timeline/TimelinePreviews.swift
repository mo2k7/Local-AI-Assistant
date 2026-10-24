//
//  TimelinePreviews.swift
//  AIAgentUI
//
//  Redesign T02: fixtures and previews for every prototype state of the live log
//  and the composer, in light, dark and Reduce Motion. DEBUG only: nothing here
//  is reachable from the live panel.
//

#if DEBUG
import SwiftUI

// MARK: - States

enum TimelinePreviewState: String, CaseIterable, Identifiable {
    case idle, thinking, running, expanded, waiting, done, failed, stopped, correction, jumpToLive, popover
    var id: String { rawValue }
}

enum ComposerPreviewState: String, CaseIterable, Identifiable {
    case idle, draft, planDeep, slashMenu, mentionMenu, plusMenu, modeMenu, editing, running, waiting, replying,
         talking, error
    var id: String { rawValue }
}

// MARK: - Fixtures

@MainActor
enum TimelineFixtures {
    static let now = Date()
    static let prompt =
        "Clean up Downloads: archive anything older than 30 days and tell me what's using the most space."
    static let userID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    static let replyID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!

    static let replyRow = MessageRowModel(
        id: replyID, role: .assistant,
        content: "Done. All 38 files are in Archive/2026-10, and Downloads went from 9.4 GB to 3.3 GB.",
        timestamp: now)
    static let streamingRow = MessageRowModel(
        id: replyID, role: .assistant,
        content: "38 files in Downloads are older than 30 days, 6.1 GB in total. Checking which ones take the most space.",
        timestamp: now, isStreaming: true)

    static func environment(streaming: Bool = false, expanded: Set<String> = []) -> TimelineEnvironment {
        let row = streaming ? streamingRow : replyRow
        return TimelineEnvironment(
            rowLookup: { $0 == replyID ? row : nil },
            approvalResponder: PreviewApprovalResponder(),
            expandedItemIDs: expanded)
    }

    static let search = ToolCall(
        name: "files", arguments: ["action": "find", "query": "older than 30 days", "folder_hint": "~/Downloads"],
        status: .success, result: "214 scanned · 38 older than 30 days")
    static let du = ToolCall(
        name: "shell", arguments: ["action": "run", "command": "du -sh ~/Downloads/* | sort -rh | head -5"],
        status: .success,
        result: "3.2G  Xcode_26.0.1.xip\n1.1G  Docker.dmg\n412M  Figma-125.2.dmg\n268M  Lecture-recordings\n190M  Q3-Board-Deck.key")
    static let lsofRunning = ToolCall(
        name: "shell", arguments: ["action": "run", "command": "lsof +D ~/Downloads"], status: .executing)
    static let move = ToolCall(
        name: "files", arguments: ["action": "apply", "path": "~/Documents/Archive/2026-10"], status: .success,
        result: "38 moved · 0 failed")
    static let failedCall = ToolCall(
        name: "shell", arguments: ["action": "run", "command": "lsof +D ~/Downloads"], status: .failed,
        error: "Agent host stopped responding")

    static let approval = ApprovalCardModel.Request(
        approvalId: "approval-preview", title: "Move 38 files to Archive",
        detail: "from ~/Downloads\nto ~/Documents/Archive/2026-10 (new)", reasons: ["Moves files out of Downloads"],
        risk: .medium, offersAlways: false, requiresOwnerAuth: false)

    static func user(mode: ExecutionMode? = .plan, deep: Bool = false) -> TimelineUserMessage {
        TimelineUserMessage(rowID: userID, text: prompt, timestamp: now.addingTimeInterval(-20),
                            mode: mode, deepThink: deep, attachmentCount: 0, edited: false)
    }

    static func thought(running: Bool = false, deep: Bool = false) -> TimelineItem {
        TimelineItem(id: "think", kind: .thinking(TimelineThinkingNode(
            isRunning: running, interrupted: false, deep: deep, startedAt: now.addingTimeInterval(-1.4),
            duration: running ? nil : 1.7, liveDetail: running ? "Starting analysis..." : "")))
    }

    static func tool(_ id: String, _ call: ToolCall, _ status: TimelineNodeStatus, _ duration: TimeInterval?,
                     detail: String = "") -> TimelineItem {
        TimelineItem(id: id, kind: .tool(TimelineToolNode(
            call: call, presentation: .describe(call), status: status, startedAt: now.addingTimeInterval(-2.3),
            duration: duration, liveDetail: detail)))
    }

    static let text = TimelineItem(id: replyID.uuidString, kind: .text(rowID: replyID, isStreaming: false))
    static let streamingText = TimelineItem(id: replyID.uuidString, kind: .text(rowID: replyID, isStreaming: true))

    static func runs(_ state: TimelinePreviewState) -> [TimelineRun] {
        let items: [TimelineItem]
        switch state {
        case .idle, .popover:
            return []
        case .thinking:
            items = [thought(running: true, deep: true)]
        case .running, .jumpToLive:
            items = [thought(), tool("s1", search, .done, 1.6), tool("s2", du, .done, 2.4), streamingText,
                     tool("s3", lsofRunning, .running, nil, detail: "Checking open files")]
        case .expanded:
            items = [thought(), tool("s1", search, .done, 1.6), tool("s2", du, .done, 2.4), text]
        case .waiting:
            items = [thought(), tool("s1", search, .done, 1.6), tool("s2", du, .done, 2.4),
                     TimelineItem(id: "approval", kind: .approvalPending(request: approval,
                                                                         since: now.addingTimeInterval(-6)))]
        case .done:
            items = [thought(), tool("s1", search, .done, 1.6), tool("s2", du, .done, 2.4),
                     tool("s3", move, .done, 2.4), text, TimelineItem(id: "end", kind: .endDone(duration: 13.8))]
        case .failed:
            items = [thought(), tool("s1", search, .done, 1.6), tool("s2", failedCall, .failed, nil),
                     TimelineItem(id: "end", kind: .endError(
                        message: "The agent host stopped responding.", connectionLost: true, prompt: prompt))]
        case .stopped:
            items = [thought(), tool("s1", search, .stopped, nil),
                     TimelineItem(id: "end", kind: .endStopped(nothingChanged: true))]
        case .correction:
            items = [thought(), tool("s1", search, .done, 1.6),
                     TimelineItem(id: "you", kind: .correction(text: "skip the installers")),
                     tool("s2", lsofRunning, .running, nil)]
        }
        return [TimelineRun(id: "run", anchorID: userID, user: user(), items: items, isLive: true)]
    }

    static func header(_ state: TimelinePreviewState) -> TimelineHeaderStatus {
        func make(_ label: String, _ tone: TimelineTone, start: Date? = nil, minutes: Bool = false,
                  fixed: String? = nil, active: Bool = false) -> TimelineHeaderStatus {
            TimelineHeaderStatus(label: label, tone: tone, timerStart: start, timerIsMinutes: minutes,
                                 fixedTimer: fixed, isActive: active)
        }
        switch state {
        case .idle, .popover: return make(TimelineCopy.ready, .idle)
        case .thinking: return make(TimelineCopy.thinking, .thinking, start: now.addingTimeInterval(-1.4), active: true)
        case .running, .jumpToLive, .correction:
            return make("Running command", .tool, start: now.addingTimeInterval(-8.3), active: true)
        case .expanded: return make(TimelineCopy.writing, .streaming, start: now.addingTimeInterval(-6), active: true)
        case .waiting:
            return make(TimelineCopy.waitingForYou, .waiting, start: now.addingTimeInterval(-6), minutes: true, active: true)
        case .done: return make(TimelineCopy.done, .ok, fixed: "13.8s")
        case .failed: return make(TimelineCopy.disconnected, .error)
        case .stopped: return make(TimelineCopy.stoppedByYou, .idle)
        }
    }

    static func composerState(_ state: TimelinePreviewState) -> ComposerAgentState {
        switch state {
        case .thinking, .running, .jumpToLive, .correction, .expanded: return .running
        case .waiting: return .waiting
        default: return .idle
        }
    }
}

final class PreviewApprovalResponder: ApprovalResponding {
    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {}
}

// MARK: - Panels

/// The whole panel for one state, built from fixtures only.
struct TimelinePreviewPanel: View {
    let state: TimelinePreviewState
    var width: CGFloat = 400
    var height: CGFloat = 600
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        VStack(spacing: 0) {
            TimelineHeaderBar(
                title: state == .idle || state == .popover ? TimelineCopy.newSession : "Clean up Downloads",
                status: TimelineFixtures.header(state),
                contextLabel: state == .idle || state == .popover ? TimelineCopy.noContext : "Downloads",
                isContextPopoverOpen: .constant(state == .popover),
                leadingAccessory: { EmptyView() },
                moreMenu: { Button("Settings...") {} }
            )
            .zIndex(2)
            Rectangle().fill(Theme.glassStroke).frame(height: Theme.Size.hairline)

            Group {
                if state == .idle || state == .popover {
                    WelcomeView(executionMode: .direct, onSuggestionTapped: { _ in })
                } else if staticRendering {
                    // ScrollView content doesn't draw in ImageRenderer: pin the thread to
                    // the bottom (the live edge), or the top when scrolled away.
                    Color.clear
                        .overlay(alignment: state == .jumpToLive ? .top : .bottom) {
                            thread.fixedSize(horizontal: false, vertical: true)
                        }
                        .clipped()
                        .overlay(alignment: .bottom) {
                            if state == .jumpToLive {
                                TimelineJumpPill(waiting: false) {}.padding(.bottom, 14)
                            }
                        }
                } else {
                    ScrollView { thread }
                    .defaultScrollAnchor(state == .jumpToLive ? .top : .bottom)
                    .overlay(alignment: .bottom) {
                        if state == .jumpToLive {
                            TimelineJumpPill(waiting: false) {}.padding(.bottom, 14)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ComposerView(
                text: .constant(""), state: TimelineFixtures.composerState(state), mode: .direct,
                deepThink: false, attachments: [], context: ComposerContext(), actions: ComposerActions())
        }
        .overlay(alignment: .topTrailing) {
            if state == .popover {
                TimelineContextPopover(appState: .preview, connectionState: .shared, onAddFiles: {})
                    .padding(.top, 48)
                    .padding(.trailing, 10)
            }
        }
        .frame(width: width, height: height)
        .glassShell(radius: Theme.Radius.panel, depth: .base)
    }

    private var thread: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(TimelineFixtures.runs(state)) { run in
                TimelineRunView(
                    run: run, contentWidth: width - 32,
                    environment: TimelineFixtures.environment(
                        streaming: state == .running || state == .jumpToLive,
                        expanded: state == .expanded ? ["s2"] : []))
            }
        }
        .padding(EdgeInsets(top: 16, leading: 16, bottom: 20, trailing: 16))
    }
}

/// The composer alone (with a bit of log above it so menus have room) for one state.
struct ComposerPreviewPanel: View {
    let state: ComposerPreviewState
    var width: CGFloat = 400

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ComposerView(
                text: .constant(text), state: agentState, mode: mode, deepThink: state == .planDeep,
                attachments: attachments,
                context: ComposerContext(
                    lastMessage: TimelineFixtures.prompt, lastMessageAge: "2 h ago",
                    clipboardPreview: "developer.apple.com/documentation", hasReplyToSave: true),
                hostBanner: state == .error ? .error("Not connected to backend") : state == .editing ? .editing : nil,
                onDismissHostBanner: {},
                actions: ComposerActions(),
                previewMenu: previewMenu,
                previewListening: state == .talking ? "skip the installers and keep" : nil)
        }
        .frame(width: width, height: 340)
        .glassShell(radius: Theme.Radius.panel, depth: .base)
    }

    private var text: String {
        switch state {
        case .draft: return "Summarize these and flag anything due this week"
        case .slashMenu: return "/"
        case .mentionMenu: return "Compare @"
        case .editing: return TimelineFixtures.prompt
        case .talking: return "Archive old files,"
        default: return ""
        }
    }

    private var agentState: ComposerAgentState {
        switch state {
        case .running: return .running
        case .waiting: return .waiting
        case .replying: return .replying
        default: return .idle
        }
    }

    private var mode: ExecutionMode { state == .planDeep ? .plan : .direct }

    private var attachments: [ComposerAttachment] {
        state == .draft
            ? [ComposerAttachment(id: "/Users/mo/Documents/School/Syllabus-PHYS210.pdf",
                                  label: "Syllabus-PHYS210.pdf", isFolder: false),
               ComposerAttachment(id: "/Users/mo/Downloads", label: "Downloads", isFolder: true)]
            : []
    }

    private var previewMenu: ComposerMenuKind? {
        switch state {
        case .plusMenu: return .plus
        case .modeMenu: return .mode
        default: return nil
        }
    }
}

// MARK: - Previews

private struct TimelineStatesGallery: View {
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 24) {
                ForEach(TimelinePreviewState.allCases) { state in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: state.rawValue).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                        TimelinePreviewPanel(state: state)
                    }
                }
            }
            .padding(24)
        }
        .redesignPreviewCanvas()
    }
}

private struct ComposerStatesGallery: View {
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 24) {
                ForEach(ComposerPreviewState.allCases) { state in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: state.rawValue).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                        ComposerPreviewPanel(state: state)
                    }
                }
            }
            .padding(24)
        }
        .redesignPreviewCanvas()
    }
}

#Preview("Live log · Light") { TimelineStatesGallery().preferredColorScheme(.light) }
#Preview("Live log · Dark") { TimelineStatesGallery().preferredColorScheme(.dark) }
#Preview("Live log · Reduce Motion") { TimelineStatesGallery().forceReducedMotion() }
#Preview("Composer · Light") { ComposerStatesGallery().preferredColorScheme(.light) }
#Preview("Composer · Dark") { ComposerStatesGallery().preferredColorScheme(.dark) }
#Preview("Composer · Reduce Motion") { ComposerStatesGallery().forceReducedMotion() }
#endif
