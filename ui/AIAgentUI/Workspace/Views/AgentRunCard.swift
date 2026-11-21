//
//  AgentRunCard.swift
//  AIAgentUI
//
//  Session 4 (Run card pick B: Detailed). One agent on the board: live dot, task, ⌘ number,
//  "Step N · live step", step strip, time · tokens · cost · files, chips (approval waiting,
//  question, pinned rules), equal Steer / Stop buttons and the steer delivery chip.
//
//  Reads only its own `RunEntry` (`snapshot` and `latestSteer`), never `events`, so one run's
//  stream re-renders one card. Clicking anywhere on the card makes it the steer target.
//

import SwiftUI

struct AgentRunCard: View {
    let entry: RunEntry
    let number: Int?
    let isTarget: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onSteer: () -> Void
    let onStop: () -> Void
    var onResume: () -> Void = {}

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @Environment(\.workspaceNowMs) private var fixedNowMs
    @ReducedMotion private var reduceMotion

    var body: some View {
        #if DEBUG
        let _ = RenderProbe.count("card", entry.id)
        #endif
        let snapshot = entry.snapshot
        // Only the elapsed time ticks (elapsedText): the card itself never sits in a TimelineView.
        let facts = RunCardFacts.make(snapshot, nowMs: fixedNowMs ?? snapshot.endedMs ?? Self.nowMs())
        content(facts)
        .padding(9)
        .modifier(WorkspaceCardSurface(isTarget: isTarget, isSelected: isSelected))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.group))
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: facts.accessibilityLabel))
        .accessibilityValue(isTarget ? Text("Steer target") : Text(""))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default, onSelect)
    }

    private static func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1_000) }

    /// A live run's elapsed time, redrawn once a second on its own, counted from the run's start
    /// (a schedule from `.now` would restart, and fire, every time the card is rebuilt).
    @ViewBuilder
    private func elapsedText(_ facts: RunCardFacts) -> some View {
        let snapshot = entry.snapshot
        if fixedNowMs == nil, !staticRendering, !snapshot.state.isTerminal {
            TimelineView(.periodic(from: Date(timeIntervalSince1970: Double(snapshot.startedMs) / 1_000), by: 1)) { context in
                Text(verbatim: RunCardFacts.elapsed(ms: Int(context.date.timeIntervalSince1970 * 1_000) - snapshot.startedMs))
            }
        } else {
            Text(verbatim: facts.elapsed)
        }
    }

    @ViewBuilder
    private func content(_ facts: RunCardFacts) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                LiveDot(color: RunStateStyle.color(entry.snapshot.state), live: facts.strip.live)
                    .padding(.top, 4)
                Text(verbatim: facts.title)
                    .font(Theme.Fonts.rowTitle)
                    .foregroundStyle(Theme.fg1)
                    .lineLimit(2)
                    .help(facts.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let number { KeyHint(text: "⌘\(number)") }
            }
            Text(verbatim: facts.stepLine)
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.fg2)
                .lineLimit(2)
                .help(facts.stepLine)
            StepStrip(count: facts.strip.count, live: facts.strip.live)
            // All four figures always; a narrow column wraps them onto a second line.
            ChipFlow(spacing: 8) {
                elapsedText(facts)
                Text(verbatim: facts.tokens)
                Text(verbatim: facts.cost)
                Text(verbatim: facts.files)
            }
            .font(Theme.Fonts.monoTimer)
            .foregroundStyle(Theme.fg3)
            .lineLimit(1)
            if !facts.chips.isEmpty {
                ChipFlow {
                    ForEach(Array(facts.chips.enumerated()), id: \.offset) { _, chip in
                        switch chip.kind {
                        case .approval: WorkspaceChip(chip.text, color: Theme.warning, symbol: "exclamationmark.triangle")
                        case .question: WorkspaceChip(chip.text, color: Theme.accent, symbol: "questionmark.bubble")
                        case .pin: WorkspaceChip(chip.text, color: Theme.fg2, symbol: "pin")
                        case .background: WorkspaceChip(chip.text, color: Theme.info, symbol: "clock")
                        }
                    }
                }
            }
            if facts.showsActions {
                HStack(spacing: 6) {
                    Button(action: onSteer) { Label("Steer", systemImage: "steeringwheel") }
                        .buttonStyle(WorkspaceButtonStyle())
                        .help("Make this agent the steer target")
                    StopConfirmButton(task: facts.title, onStop: onStop)
                }
            }
            if facts.showsResume {
                Button(action: onResume) { Label(RunCardActions.resume, systemImage: "play.fill") }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help("Go on from where it stopped, with its whole history")
            }
            if let chip = RunPresentation.steerChip(entry.latestSteer) {
                WorkspaceChip(chip)
                    .transition(.opacity)
                    .id(chip.text)
            }
        }
        .animation(WorkspaceMotion.chip(reduceMotion: reduceMotion), value: entry.latestSteer?.status)
    }
}
