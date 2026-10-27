//
//  RunComparisonView.swift
//  AIAgentUI
//
//  Session 4 on Session 3's `run.compare` / `bestof.compare`: two runs side by side (tokens,
//  cost, time, files, steps, approvals), how their answers differ line by line, and which
//  files each one touched. A Best-of-N review offers Keep for each version.
//

import SwiftUI

struct RunComparisonView: View {
    let comparison: RunComparison
    var keepLabels: (a: String, b: String)?
    var onKeep: ((RunID) -> Void)?
    let onClose: () -> Void

    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(verbatim: comparison.a.task)
                .font(Theme.Fonts.sheetTitle)
                .foregroundStyle(Theme.fg1)
                .lineLimit(2)
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                column(comparison.a, label: keepLabels?.a ?? "A")
                column(comparison.b, label: keepLabels?.b ?? "B")
            }
            Text("ANSWERS")
                .font(Theme.Fonts.capsLabel)
                .tracking(Theme.Fonts.capsTracking)
                .foregroundStyle(Theme.fg3)
            Group {
                if staticRendering { diff } else { ScrollView { diff } }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            if comparison.answerDiffTruncated {
                Text("The answers are long; this shows where they first differ.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg3)
            }
            if comparison.filesKnown { files }
            HStack {
                Spacer()
                Button("Close", action: onClose)
                    .buttonStyle(WorkspaceButtonStyle(small: false, fill: false))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Spacing.l)
        .background(Theme.inputBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compare Runs")
    }

    private func column(_ run: ComparedRun, label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: label).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                WorkspaceChip(RunCardFacts.stateTitle(run.state), color: RunStateStyle.color(run.state))
                if let model = run.model { WorkspaceChip(model, color: Theme.fg2) }
                Spacer(minLength: 0)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                metric("Tokens", RunCardFacts.tokens(run.tokens))
                metric("Cost", String(format: "$%.2f", run.costUSD))
                metric("Time", run.durationMs.map { RunCardFacts.elapsed(ms: $0) } ?? "—")
                metric("Files", RunCardFacts.files(run.filesTouched))
                metric("Steps", "\(run.steps)")
                metric("Approvals", "\(run.approvals)")
            }
            if let onKeep {
                Button { onKeep(run.runID) } label: { Label("Keep \(label)", systemImage: "checkmark") }
                    .buttonStyle(WorkspaceButtonStyle(small: false))
                    .help("Keep this version; the others stop")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkspaceCardSurface())
    }

    private func metric(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: title).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
            Text(verbatim: value).font(Theme.Fonts.monoTimer).foregroundStyle(Theme.fg1)
        }
    }

    private var diff: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(comparison.answerDiff.prefix(400).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: line.op == .added ? "+" : (line.op == .removed ? "−" : " "))
                        .foregroundStyle(Theme.fg3)
                    Text(verbatim: ApprovalDisplayText.visible(line.text))
                        .foregroundStyle(line.op == .same ? Theme.fg2 : Theme.fg1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Theme.Fonts.mono)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(line.op == .added ? Theme.success.opacity(0.14)
                            : (line.op == .removed ? Theme.danger.opacity(0.12) : Theme.clear))
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 6)
    }

    private var files: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            fileList("Only \(keepLabels?.a ?? "A")", comparison.filesOnlyA)
            fileList("Only \(keepLabels?.b ?? "B")", comparison.filesOnlyB)
            fileList("Both", comparison.filesBoth)
        }
    }

    private func fileList(_ title: String, _ paths: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
            if paths.isEmpty {
                Text("None").font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
            }
            ForEach(paths.prefix(8), id: \.self) { path in
                Text(verbatim: ApprovalDisplayText.visible(path)).font(Theme.Fonts.mono).foregroundStyle(Theme.fg1).lineLimit(1)
            }
            if paths.count > 8 {
                Text(verbatim: "and \(paths.count - 8) more").font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A review sheet: one comparison, or a Best-of-N group's comparisons with Keep.
struct RunReviewSheet: View {
    let review: RunReview
    let onKeep: (String, RunID) -> Void
    let onClose: () -> Void

    var body: some View {
        if let first = review.comparisons.first {
            let letters = review.group.map { group in
                (a: group.variants.first { $0.runID == first.a.runID }.map { "\($0.letter) · \($0.label)" } ?? "A",
                 b: group.variants.first { $0.runID == first.b.runID }.map { "\($0.letter) · \($0.label)" } ?? "B")
            }
            RunComparisonView(comparison: first, keepLabels: letters,
                              onKeep: review.group.map { group in { run in onKeep(group.groupID, run) } },
                              onClose: onClose)
                .frame(minWidth: 760, minHeight: 520)
        } else {
            VStack(spacing: 12) {
                Text("Nothing to compare yet.").font(Theme.Fonts.body).foregroundStyle(Theme.fg2)
                Button("Close", action: onClose).buttonStyle(WorkspaceButtonStyle(small: false, fill: false))
            }
            .padding(Theme.Spacing.xl)
        }
    }
}
