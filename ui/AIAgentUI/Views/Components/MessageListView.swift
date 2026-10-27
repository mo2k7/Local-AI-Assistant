//
//  MessageListView.swift
//  AIAgentUI
//
//  Redesign T02: the live log (Surface 01 · 2a). The scroll machinery is the
//  chat list's (pinned-to-bottom following, older-page loading with a top anchor,
//  newer-window restore); the content is now the timeline: each run is the
//  owner's bubble followed by a thread of nodes (`TimelineRunView`).
//
//  The inline T0 approval card is still hosted by `ApprovalCardHost`, inside the
//  run's "Waiting for your approval" node, and is scrolled into view when it appears.
//

import SwiftUI
import AppKit

// MARK: - Message List View

/// The scrolling live log.
struct MessageListView: View {
    private struct MessageListSignature: Equatable {
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
    }

    private struct LiveResponseSignature: Equatable {
        let isStreaming: Bool
        let statusKey: String
        let statusDetail: String
        let toolName: String?
        let toolStatus: String?
        let browseMessage: String?
        let isCancellationInFlight: Bool
        let ledger: TimelineRunLedger
    }

    let rows: [MessageRowModel]
    let sessionId: String
    let hasOlderMessages: Bool
    let hasNewerMessages: Bool
    let isLoadingOlderMessages: Bool
    let status: AgentStatus
    let statusDetail: String
    let activeToolCall: ToolCall?
    /// Where an inline approval card sends the owner's answer.
    let approvalResponder: any ApprovalResponding
    let browseNotice: BrowsePolicyNotice?
    let isCancellationInFlight: Bool
    /// What this session saw of each run (tool calls, timings, outcomes).
    let ledger: TimelineRunLedger
    var reconnectAndRetry: @MainActor (String) -> Void = { _ in }
    var runAgain: @MainActor (String) -> Void = { _ in }
    var stopResponse: (@MainActor () -> Void)? = nil
    var stopAndRetry: (@MainActor (String) -> Void)? = nil
    /// T13 wiring (all optional; nil hides the control).
    var editInSettings: (@MainActor (String) -> Void)? = nil
    var showLog: (@MainActor () -> Void)? = nil
    var reviewPlan: (@MainActor (ToolCall) -> Void)? = nil
    var receiptForRun: @MainActor (UUID?) -> TaskReceipt? = { _ in nil }
    let onLoadOlderMessages: () async -> Void
    let onRestoreLatestMessages: () async -> Void

    @ReducedMotion private var reduceMotion
    @State private var scrollProxy: ScrollViewProxy?
    @State private var pendingScrollTask: Task<Void, Never>?
    @State private var scrollFollow = MessageListScrollFollowState()
    @State private var pendingTopAnchorID: UUID?
    @State private var pendingTopAnchorBaseID: UUID?
    @State private var isNearTop = false
    @State private var isNearBottom = true
    @State private var hasPerformedInitialLayoutScroll = false
    @State private var pendingTopProbeTask: Task<Void, Never>?
    @State private var pendingBottomProbeTask: Task<Void, Never>?
    @State private var lastBottomProbeDate: Date = .distantPast
    @State private var lastTopProbeDate: Date = .distantPast
    private let bottomAnchorID = "message-list-bottom-anchor"
    private let bottomProbeID = "message-list-bottom-probe"
    private let topProbeID = "message-list-top-probe"

    var body: some View {
        GeometryReader { outerProxy in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear
                            .frame(height: 1)
                            .background(
                                GeometryReader { topProxy in
                                    Color.clear
                                        .preference(
                                            key: MessageListTopOffsetKey.self,
                                            value: topProxy.frame(in: .named("message-list-scroll")).minY
                                        )
                                }
                            )
                            .id(topProbeID)

                        if isLoadingOlderMessages {
                            HStack(spacing: ThemeConstants.spacingS) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Loading older messages...")
                                    .font(.caption)
                                    .foregroundColor(.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, ThemeConstants.spacingXS)
                        }

                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(runs) { run in
                                TimelineRunView(
                                    run: run,
                                    contentWidth: max(0, outerProxy.size.width - 32),
                                    environment: environment
                                )
                                // Rows keep their ids so an older page can anchor on them.
                                .id(run.anchorID)
                            }
                        }
                        .padding(EdgeInsets(top: 16, leading: 16, bottom: 20, trailing: 16))

                        // Agent environment B5: VM edits that landed in the owner's folders
                        // (Undo) and conflicts (Keep Yours / Take Agent's).
                        LandingsSection(sessionID: sessionId)
                            .padding(.horizontal, 16)

                        Color.clear
                            .frame(height: 1)
                            .background(
                                GeometryReader { bottomProxy in
                                    Color.clear
                                        .preference(
                                            key: MessageListBottomOffsetKey.self,
                                            value: bottomProxy.frame(in: .named("message-list-scroll")).maxY
                                        )
                                }
                            )
                            .id(bottomProbeID)
                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchorID)
                    }
                    .background(MessageListScrollIntentObserver { active, distance in
                        if active {
                            scrollFollow.userScrollBegan()
                            pendingScrollTask?.cancel()
                            pendingScrollTask = nil
                            hasPerformedInitialLayoutScroll = true
                        } else {
                            scrollFollow.userScrollEnded(distanceFromBottom: distance)
                        }
                    })
                }
                // Session 6: a chat opens at its newest messages from the first frame, so the
                // lazy list realizes only what's on screen (no jump from the top a moment later).
                .defaultScrollAnchor(.bottom)
                .coordinateSpace(name: "message-list-scroll")
                .overlay(alignment: .bottom) {
                    if showJumpPill {
                        TimelineJumpPill(waiting: pendingApprovalRequest != nil) {
                            scrollFollow.jumpToLive()
                            scrollToBottom(animated: true)
                        }
                        .padding(.bottom, 14)
                        .transition(.riseIn())
                    }
                }
                .motionAnimation(Motion.rise, value: showJumpPill)
                .onAppear {
                    scrollProxy = proxy
                    hasPerformedInitialLayoutScroll = false
                    if !rows.isEmpty {
                        scheduleInitialLayoutScroll()
                    }
                }
                .onDisappear {
                    pendingScrollTask?.cancel()
                    pendingTopProbeTask?.cancel()
                    pendingBottomProbeTask?.cancel()
                    pendingScrollTask = nil
                    pendingTopProbeTask = nil
                    pendingBottomProbeTask = nil
                    hasPerformedInitialLayoutScroll = false
                }
                .onChange(of: sessionId) { _, _ in
                    scrollFollow.jumpToLive()
                    pendingTopAnchorID = nil
                    pendingTopAnchorBaseID = nil
                    hasPerformedInitialLayoutScroll = false
                    if !rows.isEmpty {
                        scheduleInitialLayoutScroll()
                    }
                }
                .onChange(of: rows.count) { _, _ in
                    guard !hasPerformedInitialLayoutScroll, !rows.isEmpty else { return }
                    scheduleInitialLayoutScroll()
                }
                .onChange(of: messageListSignature) { _, _ in
                    if let pendingTopAnchorID {
                        guard rows.first?.id != pendingTopAnchorBaseID else { return }
                        scheduleScrollToTopAnchor(pendingTopAnchorID)
                    } else if scrollFollow.isPinned {
                        scheduleScrollToBottom(animated: false)
                    }
                }
                .onChange(of: rows.last?.content) { _, _ in
                    guard scrollFollow.isPinned else { return }
                    scheduleScrollToBottom(animated: false)
                }
                .onChange(of: pendingApprovalRequest?.approvalId) { _, newValue in
                    // A card that needs the owner must be on screen.
                    guard newValue != nil else { return }
                    scrollFollow.jumpToLive()
                    scheduleScrollToBottom(animated: true)
                }
                .onChange(of: liveResponseSignature) { _, _ in
                    guard shouldStickToBottomForLiveUpdates else { return }
                    scheduleScrollToBottom(animated: false)
                }
                .onPreferenceChange(MessageListBottomOffsetKey.self) { bottomMaxY in
                    scheduleBottomProbeUpdate(bottomMaxY, viewportHeight: outerProxy.size.height)
                }
                .onPreferenceChange(MessageListTopOffsetKey.self) { topMinY in
                    scheduleTopProbeUpdate(topMinY)
                }
            }
        }
    }

    // MARK: Timeline

    private var runs: [TimelineRun] {
        TimelineBuilder.build(
            rows: TimelineLive.snapshot(rows: rows),
            ledger: ledger,
            live: TimelineLiveContext(status: status, statusDetail: statusDetail,
                                      pendingApproval: pendingApprovalRequest),
            now: Date()
        )
    }

    private var environment: TimelineEnvironment {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TimelineEnvironment(
            rowLookup: { byID[$0] },
            approvalResponder: approvalResponder,
            reconnectAndRetry: reconnectAndRetry,
            runAgain: runAgain,
            stopResponse: stopResponse,
            stopAndRetry: stopAndRetry,
            editInSettings: editInSettings,
            showLog: showLog,
            reviewPlan: reviewPlan,
            receiptForRun: receiptForRun
        )
    }

    /// The thread follows the live step; scrolled up, "Jump to Live" brings it back.
    private var showJumpPill: Bool {
        !scrollFollow.isPinned && !isNearBottom && (status.isBusy || pendingApprovalRequest != nil)
    }

    // MARK: Scrolling

    private func scrollToBottom(animated: Bool = true) {
        guard scrollProxy != nil else { return }
        if !animated || reduceMotion || isStreaming {
            scrollProxy?.scrollTo(bottomAnchorID, anchor: .bottom)
        } else {
            withAnimation(AnimationConstants.snappy) {
                scrollProxy?.scrollTo(bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private var isStreaming: Bool {
        rows.last?.isStreaming == true
    }

    /// The PENDING owner approval, if the live tool call is one. A response being
    /// cancelled no longer waits for an answer, so its card goes away at once.
    private var pendingApprovalRequest: ApprovalCardModel.Request? {
        TimelineLive.pendingApproval(toolCall: activeToolCall, isCancellationInFlight: isCancellationInFlight)
    }

    private var shouldStickToBottomForLiveUpdates: Bool {
        (isStreaming || status.isBusy) && scrollFollow.shouldFollow
    }

    private var messageListSignature: MessageListSignature {
        MessageListSignature(
            count: rows.count,
            firstID: rows.first?.id,
            lastID: rows.last?.id
        )
    }

    private var liveResponseSignature: LiveResponseSignature {
        LiveResponseSignature(
            isStreaming: isStreaming,
            statusKey: status.signatureKey,
            statusDetail: statusDetail,
            toolName: activeToolCall?.name,
            toolStatus: activeToolCall.map { String(describing: $0.status) },
            browseMessage: browseNotice?.message,
            isCancellationInFlight: isCancellationInFlight,
            ledger: ledger
        )
    }

    private func scheduleScrollToBottom(animated: Bool) {
        // One scroll per display frame. Do not cancel/restart a pending frame
        // for every token, which can starve scrolling or produce stale jumps.
        guard pendingScrollTask == nil else { return }
        pendingScrollTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 16_666_667)
            guard !Task.isCancelled else { return }
            if scrollFollow.shouldFollow { scrollToBottom(animated: animated) }
            pendingScrollTask = nil
        }
    }

    private func scheduleInitialLayoutScroll() {
        pendingScrollTask?.cancel()
        pendingScrollTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            if scrollFollow.shouldFollow { scrollToBottom(animated: false) }
            hasPerformedInitialLayoutScroll = true
            pendingScrollTask = nil
        }
    }

    private func scheduleBottomProbeUpdate(_ bottomMaxY: CGFloat, viewportHeight: CGFloat) {
        // Throttle: skip if a probe ran within the last 80ms
        let now = Date()
        guard now.timeIntervalSince(lastBottomProbeDate) >= 0.08 else { return }
        pendingBottomProbeTask?.cancel()
        pendingBottomProbeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            lastBottomProbeDate = Date()
            let distanceFromBottom = viewportHeight - bottomMaxY
            let nearBottom = distanceFromBottom >= -320
            let shouldRestoreLatest = nearBottom
                && !isNearBottom
                && hasNewerMessages
                && !isLoadingOlderMessages
                && !rows.isEmpty
            isNearBottom = nearBottom
            if shouldRestoreLatest {
                await onRestoreLatestMessages()
            }
            pendingBottomProbeTask = nil
        }
    }

    private func scheduleScrollToTopAnchor(_ rowID: UUID) {
        pendingScrollTask?.cancel()
        pendingScrollTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            scrollProxy?.scrollTo(rowID, anchor: .top)
            pendingTopAnchorID = nil
            pendingTopAnchorBaseID = nil
            pendingScrollTask = nil
        }
    }

    private func scheduleTopProbeUpdate(_ topMinY: CGFloat) {
        // Throttle: skip if a probe ran within the last 80ms
        let now = Date()
        guard now.timeIntervalSince(lastTopProbeDate) >= 0.08 else { return }
        pendingTopProbeTask?.cancel()
        pendingTopProbeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            lastTopProbeDate = Date()
            let nearTop = topMinY >= -220
            let shouldLoad = nearTop
                && !isNearTop
                && !isStreaming
                && !scrollFollow.isPinned
                && !isNearBottom
                && hasOlderMessages
                && !isLoadingOlderMessages
                && !rows.isEmpty
            isNearTop = nearTop
            if shouldLoad {
                pendingTopAnchorID = rows.first?.id
                pendingTopAnchorBaseID = rows.first?.id
                await onLoadOlderMessages()
            }
            pendingTopProbeTask = nil
        }
    }
}

// MARK: - Jump to Live

/// "Jump to Live" (or "1 action waiting for you") above the composer while the
/// owner has scrolled away from a live run.
struct TimelineJumpPill: View {
    let waiting: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(waiting ? Theme.warning : Theme.statusToolCall)
                    .frame(width: 7, height: 7)
                Text(verbatim: waiting ? TimelineCopy.oneActionWaiting : TimelineCopy.jumpToLive)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Icon(.arrowDown, size: 12, weight: .medium)
                    .foregroundStyle(Theme.fg2)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Theme.inputBackground))
            .overlay(Capsule().strokeBorder(waiting ? Theme.warning.tint(50) : Theme.glassStroke, lineWidth: 1))
            .themeShadow(.floating)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: waiting ? TimelineCopy.oneActionWaiting : TimelineCopy.jumpToLive))
    }
}

// MARK: - Preference Keys

private struct MessageListBottomOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct MessageListTopOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Empty State View

/// Shown when there are no messages
struct EmptyMessageView: View {
    var body: some View {
        VStack(spacing: ThemeConstants.spacingL) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 48))
                .foregroundColor(.textTertiary)

            Text("Start a conversation")
                .font(.headline)
                .foregroundColor(.textSecondary)

            Text("Type a message below to get started")
                .font(.subheadline)
                .foregroundColor(.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct SessionHistoryLoadingView: View {
    @State private var isAnimating = false

    var body: some View {
        VStack(spacing: ThemeConstants.spacingM) {
            ZStack {
                Circle()
                    .stroke(Color.statusConnecting.opacity(0.2), lineWidth: 4)
                    .frame(width: 28, height: 28)

                Circle()
                    .trim(from: 0.1, to: 0.85)
                    .stroke(Color.statusConnecting, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .frame(width: 28, height: 28)
                    .rotationEffect(.degrees(isAnimating ? 360 : 0))
                    .animation(.linear(duration: 1.0).repeatForever(autoreverses: false), value: isAnimating)
            }

            Text("Loading session history...")
                .font(.subheadline)
                .foregroundColor(.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isAnimating = true
        }
    }
}

// MARK: - Native scroll intent

/// Layout growth is not owner input. Only a real scroll gesture or an explicit
/// Jump to Live changes follow intent, so a delayed geometry probe cannot pull
/// the owner away from earlier messages when a response completes.
struct MessageListScrollFollowState {
    private(set) var isPinned = true
    private(set) var isUserScrolling = false
    var shouldFollow: Bool { isPinned && !isUserScrolling }

    mutating func userScrollBegan() {
        isUserScrolling = true
        isPinned = false
    }

    mutating func userScrollEnded(distanceFromBottom: CGFloat) {
        isUserScrolling = false
        isPinned = distanceFromBottom.isFinite && distanceFromBottom <= 140
    }

    mutating func jumpToLive() {
        isUserScrolling = false
        isPinned = true
    }
}

private struct MessageListScrollIntentObserver: NSViewRepresentable {
    var onScroll: @MainActor (Bool, CGFloat) -> Void

    func makeNSView(context: Context) -> MessageListScrollIntentView {
        let view = MessageListScrollIntentView(frame: .zero)
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: MessageListScrollIntentView, context: Context) {
        view.onScroll = onScroll
        view.observeEnclosingScrollView()
    }

    static func dismantleNSView(_ view: MessageListScrollIntentView, coordinator: ()) {
        view.stopObserving()
    }
}

@MainActor
final class MessageListScrollIntentView: NSView {
    var onScroll: (@MainActor (Bool, CGFloat) -> Void)?
    private weak var observedScrollView: NSScrollView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeEnclosingScrollView()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        observeEnclosingScrollView()
    }

    func observeEnclosingScrollView() {
        guard observedScrollView !== enclosingScrollView else { return }
        stopObserving()
        guard let scroll = enclosingScrollView else { return }
        observedScrollView = scroll
        for name in [NSScrollView.willStartLiveScrollNotification,
                     NSScrollView.didLiveScrollNotification,
                     NSScrollView.didEndLiveScrollNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(liveScroll(_:)),
                                                   name: name, object: scroll)
        }
    }

    func stopObserving() {
        NotificationCenter.default.removeObserver(self)
        observedScrollView = nil
    }

    @objc private func liveScroll(_ notification: Notification) {
        guard let scroll = observedScrollView, let document = scroll.documentView else { return }
        let visible = scroll.contentView.bounds
        let distance = document.isFlipped
            ? document.bounds.maxY - visible.maxY
            : visible.minY - document.bounds.minY
        onScroll?(notification.name != NSScrollView.didEndLiveScrollNotification, max(0, distance))
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}
