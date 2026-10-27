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
    let lines: [Line]

    init(lines: [Line]) { self.lines = lines }
    init(items: [RunTimelineItem]) { self.lines = Self.lines(items) }

    struct Line: Equatable { let id: String; let status: String; let summary: String }

    static func lines(_ items: [RunTimelineItem]) -> [Line] {
        items.compactMap { item in
            guard case .tool(let id, let name, let status, let summary) = item,
                  name.contains("shell") || name.contains("terminal") else { return nil }
            return Line(id: id, status: status, summary: summary)
        }
    }

    var body: some View {
        if lines.isEmpty {
            RunEmptyPanel(kind: "terminal")
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines.suffix(40), id: \.id) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "$").foregroundStyle(Theme.fg3)
                        Text(verbatim: line.summary).foregroundStyle(Theme.fg1).lineLimit(2)
                        Spacer(minLength: 0)
                        Image(systemName: line.status == "failed" ? "xmark" : (line.status == "success" ? "checkmark" : "ellipsis"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(line.status == "failed" ? Theme.danger : (line.status == "success" ? Theme.success : Theme.fg3))
                    }
                    .font(Theme.Fonts.mono)
                    .textSelection(.enabled)
                }
            }
            .padding(10)
        }
    }
}
