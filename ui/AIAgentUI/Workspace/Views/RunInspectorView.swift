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

    var body: some View {
        let snapshot = entry.snapshot
        let events = entry.events
        let toolNames = RunPresentation.toolNames(events: events)
        let info = layout.layout(for: entry.id)
        let items = RunPresentation.timeline(events: events, isLive: RunPresentation.isLive(snapshot.state))
        VStack(alignment: .leading, spacing: 0) {
            header(snapshot, info: info)
            pins(snapshot)
            panelGrid(info, items: items, isLive: RunPresentation.isLive(snapshot.state))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: toolNames, initial: true) { _, names in
            layout.observe(runID: entry.id, toolNames: names)
        }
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
                if RunPresentation.isLive(snapshot.state) {
                    Button(action: actions.onStop) { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(WorkspaceButtonStyle(kind: .danger, fill: false))
                        .help("Stop this agent")
                }
                Button(action: actions.onFocus) { Image(systemName: "viewfinder") }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
                    .help("Focus on this agent (⌘⇧F)")
                    .accessibilityLabel("Focus Mode")
            }
            ChipFlow(spacing: 6) {
                WorkspaceChip(RunCardFacts.stateTitle(snapshot.state), color: RunStateStyle.color(snapshot.state))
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

    private func panelGrid(_ info: RunLayoutInfo, items: [RunTimelineItem], isLive: Bool) -> some View {
        let columns = PanelArrangement.columns(info.slots, narrow: !wide)
        return HStack(alignment: .top, spacing: Theme.Spacing.s) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                VStack(spacing: Theme.Spacing.s) {
                    ForEach(column) { slot in
                        panel(slot, items: items, isLive: isLive)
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
    private func panel(_ slot: PanelSlot, items: [RunTimelineItem], isLive: Bool) -> some View {
        switch slot.kind {
        case "timeline":
            RunPanelCard(kind: slot.kind) { RunTimelinePanel(items: items, runIsLive: isLive, actions: actions) }
                .frame(maxHeight: .infinity)
        case "terminal":
            RunPanelCard(kind: slot.kind) { RunTerminalPanel(items: items) }
                .frame(minHeight: 96, maxHeight: 220)
        default:
            RunPanelCard(kind: slot.kind) { RunEmptyPanel(kind: slot.kind) }
                .frame(height: 92)
        }
    }
}
