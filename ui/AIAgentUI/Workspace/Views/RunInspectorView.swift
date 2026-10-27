//
//  RunInspectorView.swift
//  AIAgentUI
//
//  Session 4 (Canvas pick A: the selected run opens beside the board). Header (task, state,
//  live step, layout with Pin / Undo, Focus, Stop), pinned rules with Pin a Rule, then the
//  panels the run's layout lists, primary first. Panels keep stable ids per run, so a
//  layout change moves them with a spring (a cross-fade under Reduce Motion).
//

import SwiftUI

struct RunInspectorActions {
    var onSteerTarget: @MainActor () -> Void = {}
    var onRewind: @MainActor (_ checkpoint: String) -> Void = { _ in }
    var onAnswer: @MainActor (_ questionID: String, _ choice: String) -> Void = { _, _ in }
    var onAddRule: @MainActor () -> Void = {}
    var onUnpin: @MainActor (_ ruleID: String) -> Void = { _ in }
    var onFocus: @MainActor () -> Void = {}
    var onStop: @MainActor () -> Void = {}
    /// Session 1: a stopped or failed run goes on from where it ended.
    var onResume: @MainActor () -> Void = {}
    /// Session 1: Pause after this step, Don't Pause while it's about to, Continue (⌘⌥P).
    var onTogglePause: @MainActor () -> Void = {}
    /// Session 3: other finished runs to compare with, and the run report.
    var compareCandidates: [(id: String, title: String)] = []
    var onCompare: @MainActor (_ otherRunID: String) -> Void = { _ in }
    var canExport = false
    var onExport: @MainActor (_ pdf: Bool) -> Void = { _ in }
    /// Session 2: a live foreground run can keep working in the background.
    var canMoveToBackground = false
    var onMoveToBackground: @MainActor () -> Void = {}
    /// The run's approvals answer right here too (shared rule 3).
    var approvalResponder: (any ApprovalResponding)?
    var onConfirm: @MainActor (_ approvalID: String, _ approved: Bool) -> Void = { _, _ in }
}

enum InspectorCopy {
    static func intentTitle(_ intent: String) -> String {
        switch intent {
        case "code": return "Code Layout"
        case "research": return "Research Layout"
        case "document": return "Document Layout"
        case "data": return "Data Layout"
        case "computer": return "Computer Use Layout"
        case "chat": return "Chat Layout"
        default: return "Layout"
        }
    }

    static func intentSymbol(_ intent: String) -> String {
        switch intent {
        case "code": return "terminal"
        case "research": return "globe"
        case "document": return "doc.text"
        case "data": return "tablecells"
        case "computer": return "display"
        default: return "bubble.left.and.bubble.right"
        }
    }
}

struct RunInspectorView: View {
    let entry: RunEntry
    let layout: any RunLayoutProviding
    var actions: RunInspectorActions
    /// Focus mode shows the run full width: primary panel left, the rest stacked right.
    var wide = false

    @Namespace private var panels
    @ReducedMotion private var reduceMotion

    /// Reads only the snapshot: a streaming answer re-renders the timeline panel, not this.
    var body: some View {
        let snapshot = entry.snapshot
        let info = layout.layout(for: entry.id)
        VStack(alignment: .leading, spacing: 0) {
            header(snapshot, info: info)
            pins(snapshot)
            RunApprovalsSection(entry: entry, responder: actions.approvalResponder, onConfirm: actions.onConfirm)
            RunLandingsSection(runID: entry.id)
            // Session 7 (§21.2): measured vs estimated, and calls that may have been charged.
            RunUsageSection(runID: entry.id,
                            refreshKey: "\(snapshot.state)|\(Int(snapshot.costUSD * 10_000))")
            panelGrid(info, isLive: RunPresentation.isLive(snapshot.state))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { InspectorLayoutObserver(entry: entry, layout: layout) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: snapshot.spec.task))
    }

    private func header(_ snapshot: RunSnapshot, info: RunLayoutInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                LiveDot(color: RunStateStyle.color(snapshot.state), live: snapshot.state == .working)
                    .padding(.top, 5)
                Text(verbatim: snapshot.spec.task)
                    .font(Theme.Fonts.paneTitle)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let control = RunCardActions.pauseControl(state: snapshot.state, reason: snapshot.reason) {
                    Button(action: actions.onTogglePause) {
                        Label(RunCardActions.title(control), systemImage: RunCardActions.icon(control).systemName)
                    }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                    .help(RunCardActions.help(control))
                }
                if RunPresentation.isLive(snapshot.state) {
                    StopConfirmButton(task: snapshot.spec.task, fill: false, onStop: actions.onStop)
                }
                if RunCardActions.leading(state: snapshot.state, hasCheckpoints: false).contains(.resume) {
                    Button(action: actions.onResume) { Label(RunCardActions.resume, systemImage: "play.fill") }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                        .help("Go on from where it stopped, with its whole history")
                }
                if actions.canExport || !actions.compareCandidates.isEmpty || actions.canMoveToBackground {
                    Menu {
                        if actions.canMoveToBackground {
                            Button("Move to Background") { actions.onMoveToBackground() }
                        }
                        if !actions.compareCandidates.isEmpty {
                            Menu("Compare With") {
                                ForEach(actions.compareCandidates.prefix(20), id: \.id) { candidate in
                                    Button(candidate.title) { actions.onCompare(candidate.id) }
                                }
                            }
                        }
                        if actions.canExport {
                            Button("Export Report as Markdown…") { actions.onExport(false) }
                            Button("Export Report as PDF…") { actions.onExport(true) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Move to the background, compare this run or export its report")
                    .accessibilityLabel("More")
                }
                Button(action: actions.onFocus) { Image(systemName: "viewfinder") }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                    .help("Focus on this agent (⌘⇧F)")
                    .accessibilityLabel("Focus Mode")
            }
            ChipFlow(spacing: 6) {
                WorkspaceChip(RunCardFacts.stateTitle(snapshot.state), color: RunStateStyle.color(snapshot.state))
                // Session 6: the chat's total, worded exactly as its card (one price table).
                let facts = RunCardFacts.make(snapshot, nowMs: snapshot.startedMs)
                WorkspaceChip("\(facts.tokens) · \(facts.cost)", color: Theme.fg2,
                              symbol: "gauge.with.dots.needle.33percent")
                if RunPresentation.isLive(snapshot.state) {
                    WorkspaceChip(RunPresentation.stepLabel(snapshot), color: Theme.fg2)
                }
                WorkspaceChip(InspectorCopy.intentTitle(info.intent), color: Theme.statusToolCall,
                              symbol: InspectorCopy.intentSymbol(info.intent))
                Button { info.pinned ? layout.unpin(entry.id) : layout.pin(entry.id) } label: {
                    Label(info.pinned ? "Unpin" : "Pin", systemImage: info.pinned ? "pin.slash" : "pin")
                }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
                .help(info.pinned ? "Let the layout follow the task again" : "Keep this layout for this run")
                Button { layout.undo(entry.id) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                    .disabled(!info.canUndo)
                    .help("Go back to the previous layout")
            }
        }
        .padding(12)
        .contentShape(Rectangle())
        .onTapGesture(perform: actions.onSteerTarget)
    }

    private func pins(_ snapshot: RunSnapshot) -> some View {
        ChipFlow(spacing: 6) {
            ForEach(snapshot.pinnedRules) { rule in
                Button { actions.onUnpin(rule.ruleID) } label: {
                    WorkspaceChip(rule.text, color: Theme.fg2, symbol: "pin")
                }
                .buttonStyle(.plain)
                .help("Unpin this rule")
            }
            if RunPresentation.isLive(snapshot.state) {
                Button(action: actions.onAddRule) { Label("Pin a Rule", systemImage: "plus") }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                    .help("Add a rule the agent keeps for the rest of this run")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private func panelGrid(_ info: RunLayoutInfo, isLive: Bool) -> some View {
        let columns = PanelArrangement.columns(info.slots, narrow: !wide)
        return HStack(alignment: .top, spacing: Theme.Spacing.s) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                VStack(spacing: Theme.Spacing.s) {
                    ForEach(column) { slot in
                        panel(slot, isLive: isLive)
                            .matchedGeometryEffect(id: slot.id, in: panels)
                            .layoutPriority(slot.isPrimary || slot.kind == "timeline" ? 1 : 0)
                            .transition(.opacity)
                    }
                }
            }
        }
        .padding(Theme.Spacing.m)
        .animation(WorkspaceMotion.layout(reduceMotion: reduceMotion), value: info.slots)
    }

    @ViewBuilder
    private func panel(_ slot: PanelSlot, isLive: Bool) -> some View {
        switch slot.kind {
        case "timeline":
            RunPanelCard(kind: slot.kind) { RunTimelineEvents(entry: entry, runIsLive: isLive, actions: actions) }
                .frame(maxHeight: .infinity)
        case "terminal":
            RunPanelCard(kind: slot.kind) { RunTerminalEvents(entry: entry) }
                .frame(minHeight: 96, maxHeight: 220)
        default:
            RunPanelCard(kind: slot.kind) { RunEmptyPanel(kind: slot.kind) }
                .frame(height: 92)
        }
    }
}

/// Tells the layout which tools the run used; the only inspector piece besides the timeline
/// and terminal panels that reads the run's events.
private struct InspectorLayoutObserver: View {
    let entry: RunEntry
    let layout: any RunLayoutProviding

    var body: some View {
        Color.clear
            .onChange(of: RunPresentation.toolNames(events: entry.events), initial: true) { _, names in
                layout.observe(runID: entry.id, toolNames: names)
            }
            .accessibilityHidden(true)
    }
}

/// The timeline panel, reading the run's events itself.
private struct RunTimelineEvents: View {
    let entry: RunEntry
    let runIsLive: Bool
    let actions: RunInspectorActions

    var body: some View {
        RunTimelinePanel(items: RunPresentation.timeline(events: entry.events, isLive: runIsLive),
                         runIsLive: runIsLive, actions: actions, usage: UsageMeterStore.shared.run(entry.id))
    }
}

private struct RunTerminalEvents: View {
    let entry: RunEntry

    var body: some View {
        // Only the shell rows reach the panel, and it re-renders only when they change.
        RunTerminalPanel(lines: RunTerminalPanel.lines(RunPresentation.timeline(events: entry.events, isLive: false)))
            .equatable()
    }
}
