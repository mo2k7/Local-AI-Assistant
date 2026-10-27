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
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(list) { item in
                RunTimelineRow(item: item, runIsLive: runIsLive, actions: actions)
                    .equatable()
                    .id(item.id)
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

    /// Rows re-render only when their item changes (the actions are the same run's).
    nonisolated static func == (lhs: RunTimelineRow, rhs: RunTimelineRow) -> Bool {
        lhs.item == rhs.item && lhs.runIsLive == rhs.runIsLive
    }

    /// `run.rewind` refuses ended runs, so only a live run's checkpoints offer Rewind.
    static func canRewind(_ item: RunTimelineItem, runIsLive: Bool) -> Bool {
        if case .checkpoint = item { return runIsLive }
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
            RunAnswerText(text: text, isStreaming: streaming)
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

/// The answer text. Session 1's `RichMarkdownView(text:isStreaming:)` (Markdown + LaTeX)
/// replaces this body once it is on main; until then: native inline Markdown, selectable.
struct RunAnswerText: View {
    let text: String
    let isStreaming: Bool

    static let maxCharacters = 100_000

    /// Model text is untrusted: capped, invisible and bidi characters escaped line by line
    /// (the approval card's rule), and every link removed so nothing in an answer can open a
    /// file, an app or a page.
    static func attributed(_ text: String) -> AttributedString {
        let capped = text.count > maxCharacters ? String(text.prefix(maxCharacters)) + "…" : text
        let visible = capped.split(separator: "\n", omittingEmptySubsequences: false)
            .map { ApprovalDisplayText.visible(String($0)) }
            .joined(separator: "\n")
        var attributed = (try? AttributedString(
            markdown: visible,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(visible)
        let linked = attributed.runs.filter { $0.link != nil }.map(\.range)
        for range in linked { attributed[range].link = nil }
        return attributed
    }

    static let maxParagraphs = 2_000

    /// What the view draws: the whole answer capped first, then split, at most
    /// `maxParagraphs` paragraphs (model text can't make the view unbounded).
    static func displayParagraphs(_ text: String) -> [String] {
        let capped = text.count > maxCharacters ? String(text.prefix(maxCharacters)) + "…" : text
        return Array(paragraphs(capped).prefix(maxParagraphs))
    }

    /// Paragraphs (split on blank lines); while streaming only the last one changes.
    static func paragraphs(_ text: String) -> [String] {
        let parts = text.components(separatedBy: "\n\n")
        return parts.count > 1 ? parts.filter { !$0.isEmpty } + (text.hasSuffix("\n\n") ? [] : []) : [text]
    }

    /// Each paragraph is its own selectable, Equatable text: a streaming answer re-lays out
    /// only the paragraph being written, never the finished ones.
    var body: some View {
        let paragraphs = Self.displayParagraphs(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, paragraph in
                // The paragraph being written changes every token, and SwiftUI drops a text
                // selection whenever its text changes, so it becomes selectable once finished.
                AnswerParagraph(text: paragraph, selectable: !(isStreaming && index == paragraphs.count - 1))
                    .equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isStreaming ? Text("Writing") : Text(""))
    }
}

private struct AnswerParagraph: View, Equatable {
    let text: String
    let selectable: Bool

    var body: some View {
        if selectable {
            paragraph.textSelection(.enabled)
        } else {
            paragraph
        }
    }

    private var paragraph: some View {
        Text(RunAnswerText.attributed(text))
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.fg1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
