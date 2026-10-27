import Testing
@testable import AIAgentApp

@Suite struct RichMarkdownRoutingTests {
    @Test func responseWithMathOrCodeUsesRichMarkdown() {
        #expect(RichMarkdownRouting.wantsRich("The area is $\\pi r^2$."))
        #expect(RichMarkdownRouting.wantsRich("Use \\(x\\) here"))
        #expect(RichMarkdownRouting.wantsRich("Steps:\n```bash\nls\n```"))
        #expect(RichMarkdownRouting.wantsRich("```mermaid\ngraph TD\nA-->B\n```"))
        #expect(RichMarkdownRouting.wantsRich("Streaming $\\frac{1", streaming: true))
    }

    @Test func plainProseKeepsTheExistingRenderer() {
        #expect(RichMarkdownRouting.wantsRich("Hello! Here is a **summary** with a list:\n- a\n- b") == false)
        #expect(RichMarkdownRouting.wantsRich("It costs $5 and $10.") == false)
        #expect(RichMarkdownRouting.wantsRich("") == false)
    }
}

@MainActor
@Suite struct UnicodeMathTests {
    @Test func inlineMathBecomesUnicodeAndCodeStaysCode() {
        #expect(RichMarkdownText.unicodeMath("Area $\\pi r^2$ and `$HOME$` **ok**") ==
                "Area π r² and `$HOME$` **ok**")
        #expect(RichMarkdownText.unicodeMath("It costs $5 and $10.") == "It costs $5 and $10.")
        #expect(noteInlineMarkdown("So $\\frac{1}{3}$ of it").characters.map(String.init).joined() == "So ¹⁄₃ of it")
    }
}
