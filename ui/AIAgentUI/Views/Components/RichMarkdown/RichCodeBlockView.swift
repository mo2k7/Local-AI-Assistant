//
//  RichCodeBlockView.swift
//  AIAgentUI
//
//  A fenced code block in rich Markdown: monospaced, selectable, scrolls sideways.
//

import SwiftUI

struct RichCodeBlockView: View {
    let language: String
    let code: String
    let closed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            if !language.isEmpty {
                Text(verbatim: language).font(Theme.Fonts.capsLabel).foregroundStyle(Theme.fg3)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: code).font(Theme.Fonts.mono).foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .padding(Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous))
    }
}

/// A Mermaid diagram (drawn natively from Task 16 on); its source until then.
struct RichDiagramView: View {
    let source: String

    var body: some View {
        RichCodeBlockView(language: "mermaid", code: source, closed: true)
    }
}
