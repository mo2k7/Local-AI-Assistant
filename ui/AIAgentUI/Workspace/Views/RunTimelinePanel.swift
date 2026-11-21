//
//  RunTimelinePanel.swift
//  AIAgentUI
//
//  Session 4. The selected run's timeline: tool steps, the owner's steers as blue "You"
//  nodes, checkpoints with Rewind, the streaming answer, the run's questions (one equal
//  button per answer), approvals waiting, pins, problems and the finish. Clicking a row
//  makes the run the steer target.
//

import SwiftUI

struct RunTimelinePanel: View {
    let items: [RunTimelineItem]
    let runIsLive: Bool
    let actions: RunInspectorActions
    /// Session 6: the run's usage meter, shown under its latest answer (live while it streams).
    var usage: UsageMeterEntry? = nil

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @ReducedMotion private var reduceMotion

    var body: some View {
        if items.isEmpty {
            RunEmptyPanel(kind: "timeline")
        } else if staticRendering {
            rows(Array(items.suffix(12)))
        } else {
            // Pinned to the newest step as it grows, with no per-token scroll animation.
            ScrollView {
                rows(items)
            }
            .defaultScrollAnchor(.bottom)
        }
    }

    private func rows(_ list: [RunTimelineItem]) -> some View {
        let lastAnswer = usage == nil ? nil : list.last { if case .answer = $0 { true } else { false } }?.id
        return LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(RunTimelineSection.group(list)) { section in
                Group {
                    switch section {
                    case .event(let item):
                        RunTimelineRow(item: item, runIsLive: runIsLive, actions: actions,
                                       usage: item.id == lastAnswer ? usage : nil)
                            .equatable()
                    case .commands(_, let updates):
                        let failures = updates.lazy.filter { $0.status == "failed" }.count
                        TimelineCommandDisclosure(
                            title: updates.count == 1 ? "1 command update" : "\(updates.count) command updates",
                            status: failures > 0 ? "\(failures) failed" : updates.last?.label,
                            onToggle: actions.onSteerTarget
                        ) {
                            ForEach(updates) { update in
                                RunCommandUpdateRow(update: update)
                                    .contentShape(Rectangle())
                                    .onTapGesture(perform: actions.onSteerTarget)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                    }
                }
                .transition(reduceMotion ? .opacity : .offset(y: Motion.riseOffset).combined(with: .opacity))
            }
        }
        .padding(8)
    }
}

struct RunTimelineRow: View, Equatable {
    let item: RunTimelineItem
    let runIsLive: Bool
    let actions: RunInspectorActions
    /// Session 6: the meter under the latest answer; it observes its own entry, so rows still
    /// re-render only when their item changes.
    var usage: UsageMeterEntry? = nil

    /// Rows re-render only when their item changes (the actions are the same run's).
    nonisolated static func == (lhs: RunTimelineRow, rhs: RunTimelineRow) -> Bool {
        lhs.item == rhs.item && lhs.runIsLive == rhs.runIsLive && lhs.usage === rhs.usage
    }

    /// Every checkpoint offers Rewind: a live run goes back and on from there, an ended one
    /// starts again from it (runs protocol §2.7, Session 1).
    static func canRewind(_ item: RunTimelineItem, runIsLive: Bool) -> Bool {
        if case .checkpoint = item { return true }
        return false
    }

    static func howCopy(_ how: String) -> String {
        switch how {
        case "queue": return "Queued for after this turn"
        case "interrupt": return "Interrupted the step, then applied"
        default: return "Steered at the next step"
        }
    }

    var body: some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: actions.onSteerTarget)
    }

    @ViewBuilder private var content: some View {
        switch item {
        case .tool(_, let name, let status, let summary):
            HStack(alignment: .top, spacing: 8) {
                toolIcon(status)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(Theme.Fonts.buttonSmall).foregroundStyle(Theme.fg1)
                    if !summary.isEmpty {
                        Text(verbatim: summary).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2).lineLimit(2)
                    }
                }
            }
        case .you(_, let text, let how):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.onFill)
                    .frame(width: 16, height: 16)
                    .background(Theme.accent, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("YOU").font(Theme.Fonts.capsLabel).tracking(Theme.Fonts.capsTracking).foregroundStyle(Theme.accent)
                        Text(verbatim: Self.howCopy(how)).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2)
                    }
                    Text(verbatim: text).font(Theme.Fonts.body).foregroundStyle(Theme.fg1).textSelection(.enabled)
                }
            }
            .padding(6)
            .background(Theme.hoverBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        case .checkpoint(let id, let label, _):
            HStack(spacing: 8) {
                Rectangle().fill(Theme.depthSurfaceStroke).frame(width: 12, height: 1)
                Text(verbatim: label).font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
                Spacer(minLength: 4)
                if Self.canRewind(item, runIsLive: runIsLive) {
                    Button { actions.onRewind(id) } label: { Label("Rewind", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                        .help("Undo the file changes after this point and continue from here")
                }
            }
        case .answer(_, let text, let streaming):
            VStack(alignment: .leading, spacing: 4) {
                RunAnswerText(text: text, isStreaming: streaming)
                if let usage { UsageMeterLine(entry: usage) }
            }
        case .question(let id, let text, let choices):
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(verbatim: text).font(Theme.Fonts.body) } icon: {
                    Image(systemName: "questionmark.bubble").foregroundStyle(Theme.accent)
                }
                if runIsLive, !choices.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(choices, id: \.self) { choice in
                            Button(choice) { actions.onAnswer(id, choice) }
                                .buttonStyle(WorkspaceButtonStyle(small: false))
                        }
                    }
                }
            }
        case .approval(_, let title, _):
            HStack(spacing: 6) {
                WorkspaceChip("Approval waiting", color: Theme.warning, symbol: "exclamationmark.triangle")
                Text(verbatim: title).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg1).lineLimit(2)
            }
        case .pin(_, let text, let pinned):
            Label { Text(verbatim: (pinned ? "Pinned: " : "Unpinned: ") + text) } icon: { Image(systemName: "pin") }
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg2)
        case .problem(_, let message):
            Label { Text(verbatim: message) } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(Theme.Fonts.secondaryBody)
                .foregroundStyle(Theme.danger)
        case .finished(_, let outcome, let sentence):
            VStack(alignment: .leading, spacing: 4) {
                WorkspaceChip(Self.outcomeTitle(outcome), color: outcome == "done" ? Theme.success
                              : (outcome == "failed" ? Theme.danger : Theme.statusIdle),
                              symbol: outcome == "done" ? "checkmark.circle" : "xmark.octagon")
                if let sentence, !sentence.isEmpty {
                    Text(verbatim: sentence).font(Theme.Fonts.body).foregroundStyle(Theme.fg1)
                }
            }
        }
    }

    static func outcomeTitle(_ outcome: String) -> String {
        switch outcome {
        case "done": return "Succeeded"
        case "failed": return "Failed"
        case "stopped": return "Stopped by You"
        default: return outcome.capitalized
        }
    }

    @ViewBuilder private func toolIcon(_ status: String) -> some View {
        switch status {
        case "executing":
            WorkspaceSpinner(size: 16)
        case "failed":
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.danger)
                .frame(width: 16, height: 16).background(Theme.danger.opacity(0.14), in: Circle())
        default:
            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.success)
                .frame(width: 16, height: 16).background(Theme.success.opacity(0.16), in: Circle())
        }
    }
}

/// The answer: Session 1's `RichMarkdownView` (Markdown, math, code; finished blocks are
/// Equatable and selectable, the block being written isn't). Model text is untrusted, so the
/// answer is fail-closed: no link opens anything, not even a web page (`ModelTextLinks` hands
/// allowed links to the surrounding handler, and this one discards them; they read as plain
/// words). Before it's drawn it's capped in characters, paragraphs and lines, and its
/// invisible and bidi characters are escaped.
struct RunAnswerText: View {
    let text: String
    let isStreaming: Bool

    static let maxCharacters = 100_000
    static let maxParagraphs = 2_000
    /// Each line makes at most one block or list item, so this bounds what's drawn.
    static let maxLines = 4_000

    /// What the view draws: capped in characters, then paragraphs, then lines (what the
    /// parser turns into blocks and list items), with every invisible or bidi character shown
    /// as its `⟨U+XXXX⟩` escape (the approval card's rule).
    static func prepared(_ text: String) -> String {
        let unixLines = text.replacingOccurrences(of: "\r\n", with: "\n")
        let capped = unixLines.count > maxCharacters ? String(unixLines.prefix(maxCharacters)) + "…" : unixLines
        let paragraphs = capped.components(separatedBy: "\n\n")
        let kept = paragraphs.count > maxParagraphs ? paragraphs.prefix(maxParagraphs).joined(separator: "\n\n") : capped
        let lines = kept.split(separator: "\n", omittingEmptySubsequences: false)
        let bounded = lines.count > maxLines ? lines.prefix(maxLines).joined(separator: "\n") + "\n…" : kept
        return ApprovalDisplayText.visible(bounded)
    }

    var body: some View {
        RichMarkdownView(text: Self.prepared(text), isStreaming: isStreaming)
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .tint(Theme.fg1)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isStreaming ? Text("Writing") : Text(""))
    }
}
