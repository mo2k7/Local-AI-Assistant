import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

private let calculus = """
## Area under $y = x^2$

The integral is $\\int_0^1 x^2\\,dx = \\frac{1}{3}$, so:

$$
\\int_0^1 x^2\\,dx = \\left[\\frac{x^3}{3}\\right]_0^1 = \\frac{1}{3}
$$

| $x$ | $x^2$ |
|---|---|
| 1 | 1 |
| 2 | 4 |

```python
print(sum(x * x for x in range(3)))
```
"""

@Suite struct TeXUnicodeTests {
    @Test func calculusReadsAsMath() {
        #expect(TeXUnicode.convert("\\int_0^1 x^2\\,dx = \\frac{1}{3}") == "∫₀¹ x² dx = ¹⁄₃")
    }

    @Test func greekOperatorsAndRoots() {
        #expect(TeXUnicode.convert("\\alpha + \\beta \\le \\pi \\cdot r^{2}") == "α + β ≤ π · r²")
        #expect(TeXUnicode.convert("\\sqrt{x+1}") == "√(x+1)")
        #expect(TeXUnicode.convert("\\sqrt{2}") == "√2")
        #expect(TeXUnicode.convert("\\sum_{i=1}^{n} i") == "∑ᵢ₌₁ⁿ i")
    }

    @Test func fractionsWithoutDigitFormsUseASlash() {
        #expect(TeXUnicode.convert("\\frac{a+b}{2}") == "(a+b)/2")
        #expect(TeXUnicode.convert("\\left[\\frac{x^3}{3}\\right]_0^1") == "[x³/3]₀¹")
    }

    @Test func unknownCommandsStayReadable() {
        #expect(TeXUnicode.convert("\\text{if } x \\mathbb{R}") == "if  x ℝ")
        #expect(TeXUnicode.convert("e^{i\\pi}") == "e^(iπ)")  // no superscript π: kept explicit
    }
}

@MainActor
@Suite struct RichMarkdownViewTests {
    @Test func rendersTablesListsCode() {
        let text = "- one\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet x = 1\n```"
        let renderer = ImageRenderer(content: RichMarkdownView(text: text, isStreaming: false).frame(width: 480))
        #expect((renderer.nsImage?.size.height ?? 0) > 40)
    }

    @Test func inlineAndDisplayMath() {
        for scheme in [ColorScheme.light, .dark] {
            let view = RichMarkdownView(text: calculus, isStreaming: false)
                .frame(width: 520).environment(\.colorScheme, scheme)
            #expect(ImageRenderer(content: view).nsImage != nil)
        }
        let blocks = RichMarkdownParser.parse(calculus, streaming: false)
        let plain = RichMarkdownText.plain(blocks)
        #expect(plain.contains("∫₀¹ x² dx = ¹⁄₃"))
        #expect(!plain.contains("\\frac"))
    }

    @Test func unclosedMathDuringStreamingShowsPlaceholder() {
        let blocks = RichMarkdownParser.parse("So the answer is $\\frac{1", streaming: true)
        #expect(RichMarkdownText.plain(blocks) == "So the answer is \(RichMarkdownText.pendingMathPlaceholder)")
        #expect(!RichMarkdownText.plain(blocks).contains("frac"))
        let view = RichMarkdownView(text: "So the answer is $\\frac{1", isStreaming: true).frame(width: 400)
        #expect(ImageRenderer(content: view).nsImage != nil)
    }

    @Test func selectableText() {
        #expect(RichMarkdownView.textIsSelectable)
    }

    @Test func streamingTwoThousandTokensStaysUnderTheFrameBudget() {
        // 2,000 tokens at 20 tokens/s: 100 updates of ~20 tokens, each re-parsed and rebuilt.
        let words = calculus.split(separator: " ").map(String.init)
        var text = ""
        // Main-thread CPU time (what the frame budget is about), not wall time, so a busy
        // machine running other suites doesn't fail the budget.
        func threadCPUNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
        var samples: [UInt64] = []
        for update in 0..<100 {
            for word in words.prefix(20) { text += word + " " }
            if update % 7 == 0 { text += "\n\n" }
            let start = threadCPUNanoseconds()  // the per-frame path: parse + each block's Text
            let blocks = RichMarkdownParser.parse(text, streaming: true)
            _ = blocks.map { RichMarkdownText.inlineText(for: $0) }
            samples.append(threadCPUNanoseconds() - start)
        }
        let p95 = samples.sorted()[94]
        #expect(p95 < 8_000_000, "p95 main-thread time per update: \(p95 / 1_000) µs")
    }
}
