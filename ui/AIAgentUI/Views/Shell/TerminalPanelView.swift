//
//  TerminalPanelView.swift
//  AIAgentUI
//
//  Redesign T06, Surface 06 · 1b "Command list and output": the Terminal tab of the full
//  window. Left: This Task's commands in order, then Earlier (collapsed). Right: the
//  selected command in full. With nothing picked it follows the live command; picking an
//  older one shows "Follow Live Command". Filters (Succeeded / Failed / Denied / Stopped)
//  and search with highlights; running and waiting commands always show.
//
//  Data is live and real:
//  - Runs, output, Stop and jobs come from `ShellState`. Output is the drawer's display
//    path (`ShellRun.displayOutput`). Stop is `ShellState.requestStop` (→ `shell.stop`).
//  - The waiting command is the PENDING T0 shell approval (`ChatState.currentToolCall`),
//    answered inline by the existing `ApprovalCardHost` — the same model and `tool.confirm`
//    path as the timeline. There is no second decision path.
//  - Re-run is disabled (no re-run IPC, C8). "Earlier" is this session's runs only.
//
//  The full window and its Timeline | Terminal tabs belong to T13: it places
//  `TerminalPanelView(state:)` and may pass its tab switcher as `tabs`.
//

import SwiftUI

// MARK: - Public entry

/// The Terminal tab. Reads the chat for the task title, the waiting approval and whether
/// the agent is thinking; everything else is `ShellState`.
struct TerminalPanelView: View {
    @ObservedObject var state: ShellState
    private let chat: ChatState
    private let approvalResponder: (any ApprovalResponding)?
    private let executionMode: ExecutionMode?
    private let sessionId: String?
    private let showsHeader: Bool
    private let tabs: AnyView?
    private let onOpenShellRules: (@MainActor () -> Void)?

    @State private var context = TerminalTaskContext()

    /// - Parameters:
    ///   - approvalResponder: where the inline card's answer goes (`AppState.approvalResponder`).
    ///     Without one the waiting row says it is waiting and draws no card.
    ///   - tabs: the full window's Timeline | Terminal switcher, drawn in the header's centre.
    ///   - onOpenShellRules: "Shell Rules…" in the footer (Settings › Without Asking). Hidden when nil.
    init(
        state: ShellState,
        chat: ChatState = .shared,
        approvalResponder: (any ApprovalResponding)? = nil,
        executionMode: ExecutionMode? = nil,
        sessionId: String? = nil,
        showsHeader: Bool = true,
        tabs: AnyView? = nil,
        onOpenShellRules: (@MainActor () -> Void)? = nil
    ) {
        self.state = state
        self.chat = chat
        self.approvalResponder = approvalResponder
        self.executionMode = executionMode
        self.sessionId = sessionId
        self.showsHeader = showsHeader
        self.tabs = tabs
        self.onOpenShellRules = onOpenShellRules
    }

    var body: some View {
        TerminalPanelContent(
            state: state, context: context, approvalResponder: approvalResponder,
            showsHeader: showsHeader, tabs: tabs, onOpenShellRules: onOpenShellRules)
            // The chat streams tokens; only a changed context reaches the panel.
            .background(TerminalChatContextReader(
                chat: chat, modeName: executionMode?.displayName, sessionId: sessionId
            ) { value in
                if value != context { context = value }
            })
            // Output streams to this tab even while the drawer is collapsed (T06 request 5).
            .onAppear { state.addOutputObserver() }
            .onDisappear { state.removeOutputObserver() }
    }
}

/// Live pieces of the chat the panel needs.
@MainActor
enum TerminalLive {
    /// The PENDING T0 approval when it is for the shell tool (the same rule the timeline
    /// uses to show a card, narrowed to shell commands).
    static func pendingShellApproval(toolCall: ToolCall?, isCancellationInFlight: Bool) -> ApprovalCardModel.Request? {
        guard let call = toolCall, RunEventMapper.tool(forBackendName: call.name) == .shell else { return nil }
        return TimelineLive.pendingApproval(toolCall: call, isCancellationInFlight: isCancellationInFlight)
    }

    static func context(chat: ChatState, modeName: String?, sessionId: String?) -> TerminalTaskContext {
        let prompt = chat.messageRows.last { $0.role == .user }
        let pending = pendingShellApproval(
            toolCall: chat.currentToolCall, isCancellationInFlight: chat.isCancellationInFlight)
        return TerminalTaskContext(
            title: prompt.map { TerminalFormat.title(fromPrompt: $0.content) },
            modeName: modeName,
            taskStartedAt: prompt?.timestamp,
            sessionId: sessionId,
            isAgentBusy: chat.status.isBusy,
            pendingApproval: pending,
            pendingApprovalSince: pending == nil ? nil : chat.currentToolCall?.timestamp)
    }
}

/// Invisible: observes the chat and hands the panel a new context only when it changed.
private struct TerminalChatContextReader: View {
    @ObservedObject var chat: ChatState
    let modeName: String?
    let sessionId: String?
    let update: (TerminalTaskContext) -> Void

    var body: some View {
        let value = TerminalLive.context(chat: chat, modeName: modeName, sessionId: sessionId)
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { update(value) }
            .onChange(of: value) { _, new in update(new) }
    }
}

// MARK: - Content

struct TerminalPanelContent: View {
    @ObservedObject var state: ShellState
    let context: TerminalTaskContext
    var approvalResponder: (any ApprovalResponding)?
    var showsHeader = true
    var tabs: AnyView?
    var onOpenShellRules: (@MainActor () -> Void)?
    /// Previews and snapshot renders pin the clock.
    var fixedNow: Date?

    @ObservedObject private var navigation = AppNavigation.shared
    @State private var view: TerminalPanelViewState
    @State private var toast: TerminalToastItem?
    /// "Copied the cd command. …" (T00 `Toast`).
    @State private var cdToast: ToastItem?
    @State private var missingReceiptRun = false
    @State private var detailAtBottom = true
    @ReducedMotion private var reduceMotion
    @Environment(\.staticSnapshotRendering) private var staticRendering

    private static let detailTopID = "terminal.panel.detail.top"
    private static let detailEndID = "terminal.panel.detail.end"

    init(
        state: ShellState,
        context: TerminalTaskContext,
        approvalResponder: (any ApprovalResponding)? = nil,
        showsHeader: Bool = true,
        tabs: AnyView? = nil,
        onOpenShellRules: (@MainActor () -> Void)? = nil,
        initial: TerminalPanelViewState = TerminalPanelViewState(),
        fixedNow: Date? = nil
    ) {
        self.state = state
        self.context = context
        self.approvalResponder = approvalResponder
        self.showsHeader = showsHeader
        self.tabs = tabs
        self.onOpenShellRules = onOpenShellRules
        self.fixedNow = fixedNow
        _view = State(initialValue: initial)
    }

    private var hasRunning: Bool { state.runs.contains(where: \.isRunning) }

    var body: some View {
        // While a command runs, redraw ~10×/s: the running duration ticks, and output shows
        // even when the drawer is collapsed (ShellState coalesces only while it is open).
        TimelineView(.animation(minimumInterval: 0.1, paused: !hasRunning || staticRendering || fixedNow != nil)) { timeline in
            let now = fixedNow ?? timeline.date
            let snapshot = TerminalPanelSnapshot.make(runs: state.runs, context: context, view: view, now: now)
            VStack(spacing: 0) {
                if showsHeader { header(snapshot) }
                filterBar(snapshot)
                HStack(spacing: 0) {
                    sidebar(snapshot, now: now)
                    TerminalHairline(vertical: true)
                    if missingReceiptRun {
                        ContentUnavailableView {
                            Label("Command Output Unavailable", systemImage: "terminal")
                        } description: {
                            Text("Terminal keeps output for recent commands from this app session.")
                        } actions: {
                            Button("Show Recent Commands") { missingReceiptRun = false }
                        }
                    } else {
                        detail(snapshot, now: now)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { toastOverlay }
                .toast($cdToast)
                footer(snapshot)
            }
            .onChange(of: context.pendingApproval?.approvalId) { _, id in
                // A new card is never left behind a picked older command.
                if id != nil {
                    missingReceiptRun = false
                    view.selection = nil
                }
            }
        }
        .foregroundStyle(Theme.fg1)
        .accessibilityElement(children: .contain)
        .onChange(of: navigation.terminalRunID, initial: true) { _, id in
            guard let id else { return }
            navigation.terminalRunID = nil
            if state.runs.contains(where: { $0.id == id }) {
                view.reveal(runID: id)
                missingReceiptRun = false
            } else {
                missingReceiptRun = true
            }
        }
        .accessibilityLabel("Terminal")
        .accessibilityIdentifier("terminal.panel")
    }

    // MARK: Header

    private func header(_ snapshot: TerminalPanelSnapshot) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: context.title ?? "Terminal")
                    .font(TerminalPanelMetrics.Fonts.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 6) {
                    Circle().fill(headerDot(snapshot.headerTone)).frame(width: 6, height: 6)
                    Text(verbatim: subtitle(snapshot))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(TerminalPanelMetrics.Fonts.subtitle)
                .foregroundStyle(Theme.fg2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let tabs { tabs.fixedSize() }
            searchField
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: TerminalPanelMetrics.headerHeight)
        .overlay(alignment: .bottom) { TerminalHairline() }
    }

    private func subtitle(_ snapshot: TerminalPanelSnapshot) -> String {
        var parts: [String] = []
        if let mode = context.modeName, !mode.isEmpty { parts.append(mode) }
        let folder = TerminalFormat.folder(sessionFolder(snapshot))
        if !folder.isEmpty { parts.append(folder) }
        parts.append(snapshot.headerStatus)
        return parts.joined(separator: " · ")
    }

    private func headerDot(_ tone: TerminalHeaderTone) -> Color {
        switch tone {
        case .idle: return Theme.statusIdle
        case .thinking: return Theme.statusThinking
        case .waiting: return Theme.warning
        case .running: return Theme.statusToolCall
        case .done: return Theme.success
        }
    }

    /// The folder this task's shell session last reported (its latest finished run's `cwd`).
    private func sessionFolder(_ snapshot: TerminalPanelSnapshot) -> String {
        snapshot.current.last { !$0.cwd.isEmpty }?.cwd ?? ""
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 6) {
            Icon(.search, size: 12, weight: .semibold)
                .foregroundStyle(Theme.fg2)
            if staticRendering {
                Text(verbatim: view.query.isEmpty ? TerminalPanelCopy.searchPlaceholder : view.query)
                    .foregroundStyle(view.query.isEmpty ? Theme.fg3 : Theme.fg1)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("", text: $view.query,
                          prompt: Text(verbatim: TerminalPanelCopy.searchPlaceholder).foregroundStyle(Theme.fg3))
                    .textFieldStyle(.plain)
                    .accessibilityLabel(TerminalPanelCopy.searchPlaceholder)
                    .accessibilityIdentifier("terminal.panel.search")
            }
            if !view.query.isEmpty {
                Button { view.query = "" } label: {
                    Icon(.x, size: 8, weight: .semibold)
                        .foregroundStyle(Theme.fg1)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Theme.fg1.tint(14)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(TerminalPanelCopy.clear)
                .accessibilityLabel(TerminalPanelCopy.clear)
            }
        }
        .font(TerminalPanelMetrics.Fonts.search)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(width: TerminalPanelMetrics.searchWidth, height: 28)
        .background(shape.fill(Theme.fg1.tint(6)))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    // MARK: Filter bar

    private func filterBar(_ snapshot: TerminalPanelSnapshot) -> some View {
        HStack(spacing: 6) {
            ForEach(snapshot.chips) { chip in
                TerminalFilterChip(chip: chip) { view.filter = chip.filter }
            }
            Spacer(minLength: 8)
            Text(verbatim: snapshot.filterHint)
                .font(TerminalPanelMetrics.Fonts.hint)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: TerminalPanelMetrics.filterBarHeight)
        .overlay(alignment: .bottom) { TerminalHairline() }
    }

    // MARK: Sidebar

    private func sidebar(_ snapshot: TerminalPanelSnapshot, now: Date) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                TerminalScrollArea(isStatic: staticRendering) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(snapshot.sidebar) { entry in
                            sideEntry(entry).id(entry.id)
                        }
                    }
                    .padding(EdgeInsets(top: 6, leading: 8, bottom: 10, trailing: 8))
                }
                .onChange(of: view.selection) { _, id in
                    if let id { proxy.scrollTo("row." + id) }
                }
            }
            if snapshot.showsFollowLive {
                followLiveButton
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.resolved(.easeOut(duration: Motion.fastDuration), reduceMotion: reduceMotion),
                   value: snapshot.showsFollowLive)
        .frame(width: TerminalPanelMetrics.sidebarWidth)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func sideEntry(_ entry: TerminalSideEntry) -> some View {
        switch entry {
        case .section(let label, let note):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: label.uppercased())
                    .font(TerminalPanelMetrics.Fonts.sideSection)
                    .tracking(0.5)
                Spacer(minLength: 0)
                Text(verbatim: note)
                    .font(TerminalPanelMetrics.Fonts.sideSectionNote)
                    .truncationMode(.tail)
            }
            .lineLimit(1)
            .foregroundStyle(Theme.fg2)
            .padding(EdgeInsets(top: 9, leading: 8, bottom: 5, trailing: 8))
            .accessibilityElement(children: .combine)
        case .row(let item, let line2, let selected):
            TerminalSideRow(item: item, line2: line2, query: view.query, selected: selected) {
                missingReceiptRun = false
                view.selection = item.id
            }
        case .earlierToggle(let label, let note, let open):
            TerminalEarlierToggle(label: label, note: note, open: open) {
                view.earlierOpen = !open
            }
        }
    }

    private var followLiveButton: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { view.selection = nil } label: {
            HStack(spacing: 6) {
                Circle().fill(Theme.statusToolCall).frame(width: 7, height: 7)
                Text(verbatim: TerminalPanelCopy.followLive)
            }
            .font(TerminalPanelMetrics.Fonts.followButton)
            .foregroundStyle(Theme.fg1)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(shape.fill(Theme.fg1.tint(7)))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .padding(8)
        .overlay(alignment: .top) { TerminalHairline() }
        .accessibilityIdentifier("terminal.panel.followLive")
    }

    // MARK: Detail

    private func detail(_ snapshot: TerminalPanelSnapshot, now: Date) -> some View {
        let following = view.selection == nil
        let followKey = "\(snapshot.selected?.id ?? "")|\(snapshot.selected?.outputBytes ?? 0)|\(snapshot.selected?.status.rawValue ?? "")"
        return ScrollViewReader { proxy in
            TerminalScrollArea(isStatic: staticRendering) {
                // Spacing 0: the zero-height top anchor must add no gap above the block
                // (mainPad 14, logic.md:316). Only one block shows at a time.
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.detailTopID)
                    if let item = snapshot.selected {
                        block(item, now: now)
                    } else {
                        Text(verbatim: TerminalPanelCopy.firstCommandShowsHere)
                            .font(TerminalPanelMetrics.Fonts.empty)
                            .foregroundStyle(Theme.fg2)
                            .padding(EdgeInsets(top: 18, leading: 12, bottom: 18, trailing: 12))
                    }
                    Color.clear.frame(height: 1).id(Self.detailEndID)
                        .onAppear { detailAtBottom = true }
                        .onDisappear { detailAtBottom = false }
                }
                .padding(EdgeInsets(top: 14, leading: 16, bottom: 20, trailing: 16))
            }
            .onChange(of: followKey) { _, _ in
                // Output streams without animation; it follows only while the owner is at the end.
                guard snapshot.selected?.isLive == true, following || detailAtBottom else { return }
                if detailAtBottom { proxy.scrollTo(Self.detailEndID, anchor: .bottom) }
            }
            .onChange(of: snapshot.selected?.id) { _, _ in
                // Picking a command swaps the pane at once: a live one at its end, an old one at its top.
                if snapshot.selected?.isLive == true {
                    proxy.scrollTo(Self.detailEndID, anchor: .bottom)
                } else {
                    proxy.scrollTo(Self.detailTopID, anchor: .top)
                }
            }
            .overlay(alignment: .bottom) {
                if following, !detailAtBottom, let live = snapshot.liveTarget, !staticRendering {
                    TerminalJumpPill(waiting: live.status == .waiting) {
                        detailAtBottom = true
                        if reduceMotion {
                            proxy.scrollTo(Self.detailEndID, anchor: .bottom)
                        } else {
                            withAnimation(Motion.rise) { proxy.scrollTo(Self.detailEndID, anchor: .bottom) }
                        }
                    }
                    .padding(.bottom, 14)
                    .transition(.riseIn())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func block(_ item: TerminalCommandItem, now: Date) -> some View {
        let job = state.jobs.contains { $0.runId == item.id }
        return TerminalCommandBlock(
            item: item, now: now, query: TerminalSearch.normalized(view.query),
            stoppable: item.status == .running || job,
            isStopping: state.isStopping(item.id),
            isStalled: state.isStopStalled(item.id),
            canStop: state.canStop,
            approval: item.source == .approval ? context.pendingApproval : nil,
            approvalResponder: approvalResponder,
            onStop: { state.requestStop(runId: item.id) },
            onCopy: { copy(item) },
            onCopyOutput: item.source == .run ? { copyOutput(item) } : nil,
            onOpen: { open(item) })
    }

    // MARK: Actions

    private func copy(_ item: TerminalCommandItem) {
        guard item.source == .run, let run = state.run(id: item.id) else { return }
        TerminalPanelActions.copyCommand(run.command)
        show(TerminalPanelCopy.copied(item.displayCommand))
    }

    private func copyOutput(_ item: TerminalCommandItem) {
        guard let run = state.run(id: item.id) else { return }
        TerminalPanelActions.copyOutput(of: run)
    }

    private func open(_ item: TerminalCommandItem) {
        #if os(macOS)
        // C23: Terminal opens with no path; the owner pastes the copied `cd` line. The auto-run
        // check runs only now, off the main actor, time-limited and inside home only.
        let cwd = item.cwd
        Task { @MainActor in
            guard case .copied(_, let check) = await TerminalOpenInTerminal.perform(cwd: cwd) else { return }
            withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
                cdToast = ToastItem(text: TerminalPanelCopy.cdCopied(check))
            }
        }
        #endif
    }

    private func show(_ text: String) {
        withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) {
            toast = TerminalToastItem(text: text)
        }
    }

    // MARK: Toast

    @ViewBuilder
    private var toastOverlay: some View {
        ZStack {
            if let toast {
                TerminalToast(text: toast.text)
                    .id(toast.id)
                    .transition(.riseIn())
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled, self.toast?.id == toast.id else { return }
                        withAnimation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion)) { self.toast = nil }
                    }
            }
        }
        .padding(.bottom, 52)
        .allowsHitTesting(false)
    }

    // MARK: Footer

    private func footer(_ snapshot: TerminalPanelSnapshot) -> some View {
        let folder = TerminalFormat.folder(sessionFolder(snapshot))
        return HStack(spacing: 14) {
            // Commands run with /bin/bash (docs/shell-protocol.md §2.1).
            Text(verbatim: folder.isEmpty ? "bash" : "bash · " + folder)
                .font(TerminalPanelMetrics.Fonts.footerShell)
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
                .truncationMode(.middle)
            // STUB(T06): "Allowed folders …" needs the folder list from the backend — BACKEND.md R10.
            Text(verbatim: TerminalPanelCopy.sudoNeedsTouchID)
            Spacer(minLength: 0)
            if let onOpenShellRules {
                Button(TerminalPanelCopy.shellRules) { onOpenShellRules() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink(\.primaryBlue, share: 0.8))
                    .accessibilityIdentifier("terminal.panel.shellRules")
            }
        }
        .font(TerminalPanelMetrics.Fonts.footer)
        .foregroundStyle(Theme.fg2)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: TerminalPanelMetrics.footerHeight)
        .overlay(alignment: .top) { TerminalHairline() }
    }
}

// MARK: - Pieces

/// A ScrollView, or a plain stack for `ImageRenderer` (which can't draw AppKit scroll views).
struct TerminalScrollArea<Content: View>: View {
    let isStatic: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isStatic {
            VStack(spacing: 0) {
                content()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        } else {
            ScrollView { content() }
                .scrollIndicators(.automatic)
        }
    }
}

struct TerminalFilterChip: View {
    let chip: TerminalChip
    let action: () -> Void

    private var icon: IconKey {
        switch chip.filter {
        case .all: return .list
        case .succeeded: return .check
        case .failed: return .x
        case .denied: return .ban
        case .stopped: return .stop
        }
    }

    private var tone: Color {
        switch chip.filter {
        case .succeeded: return Theme.ink(\.success)
        case .failed: return Theme.ink(\.danger)
        default: return Theme.fg2
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Icon(icon, size: 10, weight: .semibold)
                    .foregroundStyle(tone)
                Text(verbatim: chip.filter.label)
                Text(verbatim: String(chip.count))
                    .font(TerminalPanelMetrics.Fonts.chipCount)
                    .foregroundStyle(Theme.fg2)
            }
            .font(TerminalPanelMetrics.Fonts.chip)
            .foregroundStyle(Theme.fg1)
            .padding(.leading, 8)
            .padding(.trailing, 9)
            .frame(height: 24)
            .background(Capsule().fill(chip.isOn ? Theme.accent.tint(12) : Theme.clear))
            .overlay(Capsule().strokeBorder(chip.isOn ? Theme.accent.tint(40) : Theme.glassStroke,
                                            lineWidth: Theme.Size.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("\(chip.filter.label), \(chip.count)")
        .accessibilityAddTraits(chip.isOn ? .isSelected : [])
        .accessibilityIdentifier("terminal.panel.filter.\(chip.filter.rawValue)")
    }
}

struct TerminalSideRow: View {
    let item: TerminalCommandItem
    let line2: String
    let query: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                TerminalStatusIcon(status: item.status, frame: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(TerminalHighlight.attributed(item.displayCommand, query: TerminalSearch.normalized(query),
                                                      color: Theme.fg1))
                        .font(TerminalPanelMetrics.Fonts.sideCommand)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: line2)
                        .font(TerminalPanelMetrics.Fonts.sideLine2)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .background(shape.fill(selected ? Theme.accent.tint(13) : hovering ? Theme.hoverBackground : Theme.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .environment(\.layoutDirection, .leftToRight)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Command \(item.displayCommand), \(line2)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("terminal.panel.row.\(item.id)")
    }
}

struct TerminalEarlierToggle: View {
    let label: String
    let note: String
    let open: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Icon(open ? .chevDown : .chevRight, size: 10, weight: .semibold)
                    .foregroundStyle(Theme.fg2)
                Text(verbatim: label)
                    .font(TerminalPanelMetrics.Fonts.sideToggle)
                    .foregroundStyle(Theme.fg1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: note)
                    .font(TerminalPanelMetrics.Fonts.sideToggleNote)
                    .foregroundStyle(Theme.fg2)
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(shape.fill(hovering ? Theme.hoverBackground : Theme.clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(note)")
        .accessibilityHint(open ? "Hide earlier commands" : "Show earlier commands")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("terminal.panel.earlier")
    }
}

/// "Jump to Live" / "1 command needs approval" (logic `jumpOn`).
struct TerminalJumpPill: View {
    let waiting: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle().fill(waiting ? Theme.warning : Theme.statusToolCall).frame(width: 7, height: 7)
                Text(verbatim: waiting ? TerminalPanelCopy.oneNeedsApproval : TerminalPanelCopy.jumpToLive)
                Icon(.down, size: 11, weight: .semibold)
                    .foregroundStyle(Theme.fg2)
            }
            .font(TerminalPanelMetrics.Fonts.jump)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Theme.inputBackground))
            .overlay(Capsule().strokeBorder(waiting ? Theme.warning.tint(50) : Theme.glassStroke, lineWidth: 1))
            .themeShadow(.floating)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("terminal.panel.jumpToLive")
    }
}

struct TerminalToastItem: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

/// The panel's 2 s confirmation ("Copied: …", "Opened Terminal.app in …").
struct TerminalToast: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Icon(.check, size: 12, weight: .semibold)
                .foregroundStyle(Theme.success)
            Text(verbatim: text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(TerminalPanelMetrics.Fonts.toast)
        .foregroundStyle(Theme.fg1)
        .padding(.leading, 10)
        .padding(.trailing, 13)
        .frame(height: 30)
        .background(Capsule().fill(Theme.inputBackground))
        .overlay(Capsule().strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .frame(maxWidth: 520)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Tabs (for T13's full window)

/// Which tab the full window shows.
enum TerminalWindowTab: String, CaseIterable, Sendable {
    case timeline
    case terminal
}

/// The Timeline | Terminal switcher (anatomy `tabs`). The Terminal tab carries an orange dot
/// while a command waits for approval and a purple one while a command runs. T13 owns the
/// window; it may draw this and pass it to `TerminalPanelView(tabs:)`.
struct TerminalWindowTabs: View {
    @Binding var selection: TerminalWindowTab
    @ObservedObject var state: ShellState
    var hasPendingShellApproval = false

    var body: some View {
        HStack(spacing: 2) {
            tab(.timeline, label: "Timeline", icon: .list, badge: nil)
            tab(.terminal, label: "Terminal", icon: .terminal, badge: badge)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fg1.tint(6)))
    }

    private var badge: Color? {
        if hasPendingShellApproval { return Theme.warning }
        return state.runs.contains(where: \.isRunning) ? Theme.statusToolCall : nil
    }

    private func tab(_ value: TerminalWindowTab, label: String, icon: IconKey, badge: Color?) -> some View {
        let on = selection == value
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button { selection = value } label: {
            HStack(spacing: 6) {
                Icon(icon, size: 12, weight: .semibold)
                Text(verbatim: label)
                if let badge { Circle().fill(badge).frame(width: 7, height: 7) }
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(on ? Theme.fg1 : Theme.fg2)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background {
                if on {
                    shape.fill(Theme.inputBackground)
                        .themeShadowSmall()
                        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("terminal.tab.\(value.rawValue)")
    }
}

private extension View {
    /// `0 1px 2px rgba(0,0,0,.1)` under the selected tab.
    func themeShadowSmall() -> some View {
        shadow(color: Theme.selectedSegmentShadow.color.color, radius: 1, x: 0, y: 1)
    }
}
