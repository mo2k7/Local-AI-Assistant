import Foundation
import Testing
@testable import AIAgentApp

private func blocks(_ text: String, streaming: Bool = false) -> [RichBlock] {
    RichMarkdownParser.parse(text, streaming: streaming)
}

@Suite struct RichMarkdownParserTests {
    @Test func inlineDollarMath() {
        #expect(blocks("Area is $\\pi r^2$ here.") == [
            .paragraph([.markdown("Area is "), .math("\\pi r^2"), .markdown(" here.")])])
    }

    @Test func currencyIsNotMath() {
        #expect(blocks("It costs $5 and $10 today.") == [.paragraph([.markdown("It costs $5 and $10 today.")])])
        #expect(blocks("Pay \\$3 now") == [.paragraph([.markdown("Pay \\$3 now")])])
    }

    @Test func parenAndBracketDelimiters() {
        #expect(blocks("Use \\(a+b\\) then") == [.paragraph([.markdown("Use "), .math("a+b"), .markdown(" then")])])
        #expect(blocks("\\[\n\\int_0^1 x\\,dx\n\\]") == [.math("\\int_0^1 x\\,dx", closed: true)])
    }

    @Test func displayMathSpansLines() {
        #expect(blocks("Before\n\n$$\n\\frac{1}{3}\n= x\n$$\n\nAfter") == [
            .paragraph([.markdown("Before")]), .math("\\frac{1}{3}\n= x", closed: true),
            .paragraph([.markdown("After")])])
        #expect(blocks("$$x^2$$") == [.math("x^2", closed: true)])
    }

    @Test func unclosedInlineMathWhileStreamingIsPending() {
        #expect(blocks("The answer is $\\frac{1", streaming: true) == [
            .paragraph([.markdown("The answer is "), .pendingMath])])
    }

    @Test func unclosedDisplayMathWhileStreamingIsAnOpenBlock() {
        #expect(blocks("$$\n\\int_0^1", streaming: true) == [.math("\\int_0^1", closed: false)])
    }

    @Test func unclosedMathWhenDoneIsLiteral() {
        #expect(blocks("The answer is $\\frac{1") == [.paragraph([.markdown("The answer is $\\frac{1")])])
        #expect(blocks("$$\n\\int") == [.paragraph([.markdown("$$\n\\int")])])
    }

    @Test func mathNeverInsideCode() {
        #expect(blocks("Run `echo $HOME$` now") == [.paragraph([.markdown("Run `echo $HOME$` now")])])
        #expect(blocks("```sh\necho $a$\n```") == [.code(language: "sh", text: "echo $a$", closed: true)])
    }

    @Test func tablesListsCodeHeadingsQuotesRules() {
        let text = """
        # Title
        - one
        - two $x$
        1. first
        2. second
        > quoted
        ---
        | Model | Price |
        |:---|---:|
        | Air | $999 |
        ```swift
        let x = 1
        ```
        """
        #expect(blocks(text) == [
            .heading(level: 1, [.markdown("Title")]),
            .bullet([[.markdown("one")], [.markdown("two "), .math("x")]]),
            .numbered(start: 1, [[.markdown("first")], [.markdown("second")]]),
            .quote([.markdown("quoted")]),
            .rule,
            .table(headers: [[.markdown("Model")], [.markdown("Price")]], rows: [[[.markdown("Air")], [.markdown("$999")]]]),
            .code(language: "swift", text: "let x = 1", closed: true),
        ])
    }

    @Test func unclosedCodeFenceWhileStreamingStaysCode() {
        #expect(blocks("```python\nprint(1)", streaming: true) == [.code(language: "python", text: "print(1)", closed: false)])
    }

    @Test func mermaidFenceBecomesADiagram() {
        #expect(blocks("```mermaid\ngraph TD\nA-->B\n```") == [.mermaid("graph TD\nA-->B")])
    }

    @Test func parsesTwoThousandTokensUnderBudget() {
        let chunk = "The integral $\\int_0^1 x^2\\,dx = \\frac{1}{3}$ and a list:\n- item **bold**\n\n"
        let text = String(repeating: chunk, count: 110)  // ~8 KB, ~2,000 tokens
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = RichMarkdownParser.parse(text, streaming: true) }
        #expect(elapsed < .milliseconds(50))
    }
}
