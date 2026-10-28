//
//  RichMarkdownExport.swift
//  AIAgentUI
//
//  Copy as… Markdown (the source), LaTeX, or Plain Text (markup removed, math as Unicode).
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

@MainActor
enum RichMarkdownExport {
    enum Format: String, CaseIterable, Identifiable {
        case markdown = "Markdown", latex = "LaTeX", plainText = "Plain Text"
        var id: String { rawValue }
    }

    static func markdown(_ source: String) -> String { source }

    static func plainText(_ blocks: [RichBlock]) -> String { RichMarkdownText.plain(blocks) }

    static func text(_ source: String, as format: Format) -> String {
        switch format {
        case .markdown: markdown(source)
        case .latex: latex(RichMarkdownParser.parse(source, streaming: false))
        case .plainText: plainText(RichMarkdownParser.parse(source, streaming: false))
        }
    }

    static func copy(_ source: String, as format: Format) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(source, as: format), forType: .string)
        #endif
    }

    // MARK: LaTeX

    static func latex(_ blocks: [RichBlock]) -> String {
        blocks.map(latex).joined(separator: "\n\n")
    }

    private static func latex(_ block: RichBlock) -> String {
        switch block {
        case .heading(let level, let inlines):
            let command = level == 1 ? "section" : level == 2 ? "subsection" : "subsubsection"
            return "\\\(command){\(latex(inlines))}"
        case .paragraph(let inlines):
            return latex(inlines)
        case .bullet(let items, _):
            return environment("itemize", items.map { "\\item " + latex($0) })
        case .numbered(_, let items, _):
            return environment("enumerate", items.map { "\\item " + latex($0) })
        case .quote(let inlines):
            return environment("quote", [latex(inlines)])
        case .code(_, let text, _), .mermaid(let text):
            return environment("verbatim", [text])
        case .math(let tex, let closed):
            return closed ? "\\[\n\(tex)\n\\]" : ""
        case .table(let headers, let rows):
            let spec = String(repeating: "l", count: max(1, headers.count))
            var lines = ["\\begin{tabular}{\(spec)}", "\\hline", row(headers), "\\hline"]
            lines += rows.map(row)
            lines += ["\\hline", "\\end{tabular}"]
            return lines.joined(separator: "\n")
        case .rule:
            return "\\noindent\\rule{\\linewidth}{0.4pt}"
        }
    }

    private static func row(_ cells: [[RichInline]]) -> String {
        cells.map(latex).joined(separator: " & ") + " \\\\"
    }

    private static func environment(_ name: String, _ lines: [String]) -> String {
        (["\\begin{\(name)}"] + lines + ["\\end{\(name)}"]).joined(separator: "\n")
    }

    static func latex(_ inlines: [RichInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .math(let tex): "$\(tex)$"
            case .pendingMath: ""
            case .markdown(let markdown): latex(markdown: markdown)
            }
        }.joined()
    }

    private static func latex(markdown: String) -> String {
        let attributed = RichMarkdownText.attributed(markdown)
        return attributed.runs.map { run in
            var text = escape(String(attributed[run.range].characters))
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) { text = "\\texttt{\(text)}" }
            if intent.contains(.emphasized) { text = "\\emph{\(text)}" }
            if intent.contains(.stronglyEmphasized) { text = "\\textbf{\(text)}" }
            if let link = run.link { text = "\\href{\(escapeURL(link.absoluteString))}{\(text)}" }
            return text
        }.joined()
    }

    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "\\": out += "\\textbackslash{}"
            case "{", "}", "$", "&", "#", "_", "%": out += "\\\(character)"
            case "^": out += "\\textasciicircum{}"
            case "~": out += "\\textasciitilde{}"
            default: out.append(character)
            }
        }
        return out
    }

    private static func escapeURL(_ url: String) -> String {
        url.replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "#", with: "\\#")
    }
}

/// The "Copy as…" menu for a rendered answer or note.
struct RichMarkdownCopyMenu: View {
    let source: String

    var body: some View {
        Menu {
            ForEach(RichMarkdownExport.Format.allCases) { format in
                Button(format.rawValue) { RichMarkdownExport.copy(source, as: format) }
            }
        } label: {
            Label("Copy as", systemImage: IconKey.copy.systemName)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(Theme.Fonts.buttonSmall)
        .accessibilityLabel("Copy as Markdown, LaTeX or plain text")
    }
}
