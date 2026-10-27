//
//  MissionControlView.swift
//  AIAgentUI
//
//  Session 4 (Mission control: live overview). Every agent in every workspace on one
//  screen: its step, tokens and cost, files changed and approvals waiting, with Steer and
//  Stop. Totals refresh about once a second; each row observes only its own run. Session 3:
//  the agents a lead started sit under it (`MissionNesting`, from `BoardIndex.missionLeads`),
//  and a best-of-N group exports as one report.
//

import SwiftUI

struct BestOfActions {
    var onReview: @MainActor (BestOfGroup) -> Void = { _ in }
    var onCancel: @MainActor (String) -> Void = { _ in }
    /// Session 3: save the whole group as one report (`bestof.report`); true = PDF.
    var onExport: @MainActor (BestOfGroup, Bool) -> Void = { _, _ in }
}

struct MissionControlView: View {
    let index: BoardIndex
    let store: RunStore
    let totals: MissionTotalsModel
    let spend: SpendInfo
    let workspaceName: (String) -> String
    let navigation: WorkspaceNavigation
    let onStop: (RunID) -> Void
    var bestOfGroups: [BestOfGroup] = []
    var bestOfActions = BestOfActions()

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !bestOfGroups.isEmpty { bestOf }
            Divider()
            if index.missionOrder.isEmpty {
                Text("No agents yet. Start a run from any workspace.")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if staticRendering {
                rows
            } else {
                ScrollView { rows }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            guard !staticRendering else { return }
            while !Task.isCancelled {
                totals.refresh(store: store)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mission Control")
    }

    private var header: some View {
        let tally = totals.tally
        return VStack(alignment: .leading, spacing: 8) {
            Text("Mission Control").font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
            ChipFlow(spacing: 6) {
                WorkspaceChip("\(tally.live) live", color: Theme.accent, symbol: "circle.fill")
                if tally.needsYou > 0 {
                    WorkspaceChip("\(tally.needsYou) need you", color: Theme.warning, symbol: "exclamationmark.triangle")
                }
                if tally.approvals > 0 {
                    WorkspaceChip(tally.approvals == 1 ? "1 approval waiting" : "\(tally.approvals) approvals waiting",
                                  color: Theme.warning, symbol: "touchid")
                }
                WorkspaceChip(RunCardFacts.tokens(tally.tokens), color: Theme.fg2)
                WorkspaceChip(String(format: "$%.2f", tally.costUSD), color: Theme.fg2)
                WorkspaceChip(RunCardFacts.files(tally.files) + " changed", color: Theme.fg2)
                WorkspaceChip(spend.label, color: spend.blocked ? Theme.danger : Theme.fg2, symbol: "creditcard")
            }
        }
        .padding(Theme.Spacing.l)
    }

    /// Best-of-N: one task run several ways; compare the versions and keep one.
    private var bestOf: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("BEST OF N")
                .font(Theme.Fonts.capsLabel)
                .tracking(Theme.Fonts.capsTracking)
                .foregroundStyle(Theme.fg3)
            ForEach(bestOfGroups.prefix(6)) { group in
                HStack(spacing: 8) {
                    Text(verbatim: group.task).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1).lineLimit(1)
                    WorkspaceChip(Self.stateTitle(group.state), color: group.state == .chosen ? Theme.success : Theme.accent)
                    ForEach(group.variants) { variant in
                        WorkspaceChip("\(variant.letter) · \(variant.label)",
                                      color: variant.runID == group.chosenRunID ? Theme.success : Theme.fg2,
                                      symbol: variant.runID == group.chosenRunID ? "checkmark" : nil)
                    }
                    Spacer(minLength: 8)
                    if group.state != .cancelled {
                        Button { bestOfActions.onReview(group) } label: { Label("Compare", systemImage: "arrow.left.arrow.right") }
                            .buttonStyle(WorkspaceButtonStyle(fill: false))
                    }
                    Menu {
                        Button("Export Report as Markdown…") { bestOfActions.onExport(group, false) }
                        Button("Export Report as PDF…") { bestOfActions.onExport(group, true) }
                    } label: {
                        Label("Export Report", systemImage: "square.and.arrow.up")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Save every version's answer, and which one you kept, as one report")
                    if group.state == .running || group.state == .comparing {
                        Button("Cancel") { bestOfActions.onCancel(group.groupID) }
                            .buttonStyle(WorkspaceButtonStyle(kind: .danger, fill: false))
                    }
                }
                .padding(10)
                .modifier(WorkspaceCardSurface())
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.m)
    }

    static func stateTitle(_ state: BestOfState) -> String {
        switch state {
        case .running: return "Running"
        case .comparing: return "Ready to Compare"
        case .chosen: return "Chosen"
        case .cancelled: return "Cancelled"
        }
    }

    private var rows: some View {
        LazyVStack(spacing: 6) {
            ForEach(MissionNesting.rows(order: index.missionOrder, leads: index.missionLeads), id: \.self) { row in
                switch row {
                case .run(let id, let nested):
                    if let entry = store.entry(id) {
                        MissionRowView(entry: entry, workspace: workspaceName(entry.snapshot.spec.workspaceID),
                                       number: navigation.numbering.number(for: id),
                                       isTarget: navigation.steering.target?.id == id,
                                       onSelect: {
                                           navigation.selectRun(id, workspaceID: entry.snapshot.spec.workspaceID,
                                                                info: RunPresentation.targetInfo(entry.snapshot))
                                       },
                                       onStop: { onStop(id) })
                            .padding(.leading, nested ? 24 : 0)
                            .accessibilityHint(nested ? Text("An agent its lead started") : Text(verbatim: ""))
                    }
                case .chatAgents(_, let count):
                    Text(verbatim: count == 1 ? "1 AGENT FROM A CHAT" : "\(count) AGENTS FROM A CHAT")
                        .font(Theme.Fonts.capsLabel)
                        .tracking(Theme.Fonts.capsTracking)
                        .foregroundStyle(Theme.fg3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .padding(Theme.Spacing.m)
    }
}

private struct MissionRowView: View {
    let entry: RunEntry
    let workspace: String
    let number: Int?
    let isTarget: Bool
    let onSelect: () -> Void
    let onStop: () -> Void

    @Environment(\.workspaceNowMs) private var fixedNowMs

    var body: some View {
        let snapshot = entry.snapshot
        let facts = RunCardFacts.make(snapshot, nowMs: fixedNowMs ?? Int(Date().timeIntervalSince1970 * 1_000))
        HStack(spacing: 10) {
            LiveDot(color: RunStateStyle.color(snapshot.state), live: snapshot.state == .working)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: facts.title).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1).lineLimit(1)
                    if let number { KeyHint(text: "⌘\(number)") }
                }
                Text(verbatim: "\(workspace) · \(facts.stepLine)").font(Theme.Fonts.caption).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                Text(verbatim: facts.tokens).frame(width: 74, alignment: .trailing)
                Text(verbatim: facts.cost).frame(width: 52, alignment: .trailing)
                Text(verbatim: facts.files).frame(width: 56, alignment: .trailing)
            }
            .font(Theme.Fonts.monoTimer)
            .foregroundStyle(Theme.fg2)
            if snapshot.approvalsWaiting > 0 {
                WorkspaceChip("\(snapshot.approvalsWaiting)", color: Theme.warning, symbol: "exclamationmark.triangle")
            }
            if facts.showsActions {
                HStack(spacing: 6) {
                    Button(action: onSelect) { Label("Steer", systemImage: "steeringwheel") }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                    StopConfirmButton(task: facts.title, fill: false, onStop: onStop)
                }
            } else {
                Text(verbatim: facts.stateTitle).font(Theme.Fonts.caption).foregroundStyle(Theme.fg3).frame(width: 128, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .modifier(WorkspaceCardSurface(isTarget: isTarget))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: facts.accessibilityLabel))
    }
}
