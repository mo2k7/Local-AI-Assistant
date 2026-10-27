import Foundation
import Testing
@testable import AIAgentApp

@MainActor
@Suite struct RichMarkdownExportTests {
    private func latex(_ markdown: String) -> String {
        RichMarkdownExport.latex(RichMarkdownParser.parse(markdown, streaming: false))
    }

    @Test func latexEscapesSpecialsButNotMath() {
        #expect(latex("50% of $x_1$ & co_op #1") == "50\\% of $x_1$ \\& co\\_op \\#1")
    }

    @Test func latexKeepsDisplayMathAndEmphasis() {
        #expect(latex("$$\n\\frac{1}{3}\n$$") == "\\[\n\\frac{1}{3}\n\\]")
        #expect(latex("A **bold** and *soft* `code` [link](https://example.com)") ==
                "A \\textbf{bold} and \\emph{soft} \\texttt{code} \\href{https://example.com}{link}")
    }

    @Test func latexStructures() {
        #expect(latex("# Title\n- a\n- b") == "\\section{Title}\n\n\\begin{itemize}\n\\item a\n\\item b\n\\end{itemize}")
        #expect(latex("```sh\nls -la\n```") == "\\begin{verbatim}\nls -la\n\\end{verbatim}")
        #expect(latex("| a | b |\n|---|---|\n| 1 | 2 |") ==
                "\\begin{tabular}{ll}\n\\hline\na & b \\\\\n\\hline\n1 & 2 \\\\\n\\hline\n\\end{tabular}")
    }

    @Test func plainTextStripsMarkupAndConvertsMath() {
        let blocks = RichMarkdownParser.parse("# Title\nSome **bold** text with $x^2$.", streaming: false)
        #expect(RichMarkdownExport.plainText(blocks) == "Title\nSome bold text with x².")
    }

    @Test func markdownIsTheSourceVerbatim() {
        #expect(RichMarkdownExport.markdown("**a** $x$") == "**a** $x$")
    }
}

@Suite struct RichMarkdownSelectionTests {
    /// SwiftUI drops a selection whenever its text changes, and a selectable Text re-lays out
    /// at a cost: only the block still being written is unselectable while it streams.
    @Test func onlyTheBlockBeingWrittenIsUnselectableWhileStreaming() {
        #expect(RichMarkdownView.isSelectable(blockIndex: 0, blockCount: 3, isStreaming: true))
        #expect(RichMarkdownView.isSelectable(blockIndex: 1, blockCount: 3, isStreaming: true))
        #expect(RichMarkdownView.isSelectable(blockIndex: 2, blockCount: 3, isStreaming: true) == false)
        #expect(RichMarkdownView.isSelectable(blockIndex: 2, blockCount: 3, isStreaming: false))
    }
}
