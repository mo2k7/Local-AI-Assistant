//
//  RunPanels.swift
//  AIAgentUI
//
//  Session 4 (Adaptive workspace). The panels a run's layout can list (Session 3's
//  `PanelKind` wire values), each with a title, an SF Symbol and an honest empty state for
//  when the run has nothing to show there yet. Panel data from Session 3's `panel.show`
//  fills these later; the timeline and terminal panels already read the run's events.
//

import SwiftUI

struct PanelCopy: Equatable {
    let title: String
    let symbol: String
    let empty: String

    static func of(_ kind: String) -> PanelCopy {
        switch kind {
        case "timeline": return PanelCopy(title: "Timeline", symbol: "list.bullet.below.rectangle",
                                          empty: "Steps appear as the agent works.")
        case "terminal": return PanelCopy(title: "Terminal", symbol: "terminal",
                                          empty: "Commands appear when the agent runs one.")
        case "diff": return PanelCopy(title: "Changes", symbol: "arrow.left.arrow.right",
                                      empty: "Changes appear when the agent edits files.")
        case "sources": return PanelCopy(title: "Sources", symbol: "globe",
                                         empty: "Sources appear when the agent reads pages.")
        case "document": return PanelCopy(title: "Document", symbol: "doc.text",
                                          empty: "The document appears when the agent opens one.")
        case "notes": return PanelCopy(title: "Notes", symbol: "note.text",
                                       empty: "Notes the agent writes appear here.")
        case "table": return PanelCopy(title: "Table", symbol: "tablecells",
                                       empty: "Tables appear when the agent loads data.")
        case "chart": return PanelCopy(title: "Chart", symbol: "chart.bar",
                                       empty: "Charts appear when the agent draws one.")
        case "checklist": return PanelCopy(title: "Checklist", symbol: "list.bullet.clipboard",
                                           empty: "The agent's checklist appears here.")
        case "screen": return PanelCopy(title: "Live Screen", symbol: "display",
                                        empty: "The live screen appears during computer use.")
        default: return PanelCopy(title: "Panel", symbol: "rectangle", empty: "Nothing here yet.")
        }
    }
}

/// A titled panel surface.
struct RunPanelCard<Content: View>: View {
    let kind: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        let copy = PanelCopy.of(kind)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: copy.symbol).font(.system(size: 11, weight: .semibold))
                Text(verbatim: copy.title).font(Theme.Fonts.buttonSmall)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.fg2)
            .padding(.horizontal, 10)
            .frame(height: 30)
            Divider()
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.group))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.group)
                .strokeBorder(Theme.depthSurfaceStroke, lineWidth: Theme.Size.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: copy.title))
    }
}

struct RunEmptyPanel: View {
    let kind: String
    var body: some View {
        Text(verbatim: PanelCopy.of(kind).empty)
            .font(Theme.Fonts.secondaryBody)
            .foregroundStyle(Theme.fg3)
            .padding(10)
    }
}

/// The run's shell commands, newest last.
struct RunTerminalPanel: View, Equatable {
    let lines: [RunCommandUpdate]

    init(lines: [RunCommandUpdate]) { self.lines = lines }
    init(items: [RunTimelineItem]) { self.lines = Self.lines(items) }

    static func lines(_ items: [RunTimelineItem]) -> [RunCommandUpdate] {
        items.compactMap(RunCommandUpdate.init)
    }

    var body: some View {
        if lines.isEmpty {
            RunEmptyPanel(kind: "terminal")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(lines) { update in RunCommandUpdateRow(update: update) }
                }
                .padding(10)
            }
            .defaultScrollAnchor(.bottom)
        }
    }
}

/// Each row shows the complete summary supplied by the host. A completion-only event
/// from a resumed run is shown as a result without inventing a command to go with it.
struct RunCommandUpdateRow: View {
    let update: RunCommandUpdate

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: update.label)
                .font(Theme.Fonts.caption)
                .foregroundStyle(update.status == "failed" ? Theme.danger : Theme.fg2)
            if !update.summary.isEmpty {
                Text(verbatim: ApprovalDisplayText.visible(update.summary))
                    .font(update.status == "executing" ? Theme.Fonts.mono : Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
