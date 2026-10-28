import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

private func blocks(_ text: String, streaming: Bool = false) -> [RichBlock] {
    RichMarkdownParser.parse(text, streaming: streaming)
}

/// How models actually mix Markdown and math (Gemini answers): emphasis around formulas,
/// `\[…\]` mid-sentence, currency next to math, absolute values in tables.
@MainActor
@Suite struct ModelMathParsingTests {
    private func texts(_ markdown: String) -> [AttributedString] {
        RichMarkdownText.segments(for: RichMarkdownParser.inlines(markdown, streaming: false)).compactMap {
            if case .text(let text) = $0 { text } else { nil }
        }
    }

    @Test func boldAroundMathIsOneBoldRunWithoutLiteralAsterisks() {
        let line = "**The root $x = 2$ is real.**"
        let segments = RichMarkdownText.segments(for: RichMarkdownParser.inlines(line, streaming: false))
        #expect(segments.contains(.math("x = 2")))
        let words = texts(line)
        #expect(!words.map { String($0.characters) }.joined().contains("*"))
        #expect(words.allSatisfy { text in
            text.runs.allSatisfy { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        })
    }

    @Test func italicSpanningMathAndBoldMathAlone() {
        #expect(!texts("*where $n$ is the count*").map { String($0.characters) }.joined().contains("*"))
        let alone = RichMarkdownText.segments(for: RichMarkdownParser.inlines("**$x$**", streaming: false))
        #expect(alone.filter { if case .math = $0 { true } else { false } } == [.math("x")])
        #expect(!texts("**$x$**").map { String($0.characters) }.joined().contains("*"))
    }

    @Test func aPrivateUseCharacterInModelTextNeverBecomesAFormula() {
        let segments = RichMarkdownText.segments(for: [.markdown("odd \u{E000} text"), .math("y")])
        #expect(segments.filter { if case .math = $0 { true } else { false } } == [.math("y")])
    }

    @Test func aDisplayOpenerWithTextAfterItsCloseIsAParagraph() {
        #expect(blocks("$$a$$ is the first.\nSome text.\n\n$$\nb\n$$") == [
            .paragraph([.math("a"), .markdown(" is the first.\nSome text.")]),
            .math("b", closed: true)])
        #expect(blocks("\\[a\\] is the first.\n\n\\[\nb\n\\]") == [
            .paragraph([.math("a"), .markdown(" is the first.")]), .math("b", closed: true)])
    }

    @Test func bracketMathMidSentenceIsMath() {
        #expect(blocks(#"So \[x^2\] grows."#) == [
            .paragraph([.markdown("So "), .math("x^2"), .markdown(" grows.")])])
    }

    @Test func currencyBeforeMathOnOneLine() {
        #expect(blocks("It costs $5, and x is $x$.") == [
            .paragraph([.markdown("It costs $5, and x is "), .math("x"), .markdown(".")])])
        #expect(blocks("$5 and $x^2$") == [.paragraph([.markdown("$5 and "), .math("x^2")])])
        #expect(blocks("Between $5 and $10, or $20.") == [.paragraph([.markdown("Between $5 and $10, or $20.")])])
    }

    @Test func codeSpansWithDollarsAreNeverMath() {
        #expect(blocks("Run `echo $HOME $PATH` then $x$") == [
            .paragraph([.markdown("Run `echo $HOME $PATH` then "), .math("x")])])
    }

    @Test func anAbsoluteValueInATableCellStaysOneCell() {
        #expect(blocks("| f | value |\n|---|---|\n| abs | $|x|$ |\n| price | $5 |") == [
            .table(headers: [[.markdown("f")], [.markdown("value")]],
                   rows: [[[.markdown("abs")], [.math("|x|")]], [[.markdown("price")], [.markdown("$5")]]])])
        #expect(blocks("| a \\| b | c |\n|---|---|\n| 1 | 2 |") == [
            .table(headers: [[.markdown("a \\| b")], [.markdown("c")]], rows: [[[.markdown("1")], [.markdown("2")]]])])
    }

    @Test func displayMathInsideANumberedListKeepsTheNumbering() {
        #expect(blocks("1. First\n   $$\n   x = 1\n   $$\n2. Second") == [
            .numbered(start: 1, [[.markdown("First")]]), .math("x = 1", closed: true),
            .numbered(start: 2, [[.markdown("Second")]])])
    }

    @Test func boldStillArrivingReadsBoldNotAsterisks() {
        #expect(RichMarkdownParser.inlines("**Newton's se", streaming: true) == [.markdown("**Newton's se**")])
        #expect(RichMarkdownParser.inlines("**Newton's se", streaming: false) == [.markdown("**Newton's se")])
        #expect(RichMarkdownParser.inlines("Done **", streaming: true) == [.markdown("Done ")])
        #expect(RichMarkdownParser.inlines("**", streaming: true) == [.markdown("")])
        #expect(RichMarkdownParser.inlines("`a ** b` c", streaming: true) == [.markdown("`a ** b` c")])
    }

    @Test func aFormulaStillArrivingInATableRowIsOnePendingCell() {
        #expect(blocks("| f | value |\n|---|---|\n| dev | $|x - \\bar{y", streaming: true) == [
            .table(headers: [[.markdown("f")], [.markdown("value")]], rows: [[[.markdown("dev")], [.pendingMath]]])])
    }

    @Test func listMarkersCountPerLevel() {
        #expect(RichListMarkers.markers(count: 4, levels: [0, 1, 1, 0], start: 3) == ["3.", "1.", "2.", "4."])
        #expect(RichListMarkers.markers(count: 3, levels: [0, 1, 2], start: nil) == ["\u{2022}", "\u{25E6}", "\u{25AA}"])
        #expect(blocks("- top\n  - inner\n- next") == [
            .bullet([[.markdown("top")], [.markdown("inner")], [.markdown("next")]], levels: [0, 1, 0])])
    }

    @Test func aBareMathEnvironmentIsADisplayBlock() {
        #expect(blocks("So\n\n\\begin{align}\na &= b \\\\\nc &= d\n\\end{align}\n\nDone") == [
            .paragraph([.markdown("So")]), .math("\\begin{align}\na &= b \\\\\nc &= d\n\\end{align}", closed: true),
            .paragraph([.markdown("Done")])])
        #expect(blocks("So\n\n\\begin{al", streaming: true).last == .math("", closed: false))
    }

    @Test func mathArrivingHalfwayThroughAChunkNeverShowsRawTeX() {
        let cache = RichMarkdownBlockCache()
        #expect(cache.blocks(for: "Area $\\pi r", streaming: true) == [.paragraph([.markdown("Area "), .pendingMath])])
        #expect(cache.blocks(for: "Area $\\pi r^2$ done", streaming: true) == [
            .paragraph([.markdown("Area "), .math("\\pi r^2"), .markdown(" done")])])
        #expect(cache.blocks(for: "Area $\\pi r^2$ done\n\n\\[\\int", streaming: true).last == .math("\\int", closed: false))
        #expect(cache.blocks(for: "Area $\\pi r^2$ done\n\n\\[\\int_0^1\\]", streaming: false).last
                == .math("\\int_0^1", closed: true))
    }
}
