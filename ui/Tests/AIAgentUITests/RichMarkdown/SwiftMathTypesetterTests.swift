#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// SwiftMath behind the `MathTypesetting` seam: typeset when it can, Unicode (nil) when it can't.
@MainActor
@Suite struct SwiftMathTypesetterTests {
    @Test func aFractionTypesetsAsATemplateImageBelowTheBaseline() throws {
        let math = try #require(SwiftMathTypesetter().render(#"\frac{a}{b}"#, fontSize: 13, color: .black, display: false))
        #expect(math.image.size.width > 0 && math.image.size.height > 0)
        #expect(math.image.isTemplate)  // the text's own color tints it, in light and dark
        #expect(math.descent > 0 && math.descent < math.image.size.height)
    }

    @Test func theImageHasGlyphsDrawnWithSwiftMathsFonts() throws {
        let math = try #require(SwiftMathTypesetter().render(#"\int_0^1 x\,dx"#, fontSize: 20, color: .black, display: true))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(math.image.size.width.rounded(.up)) * 2,
            pixelsHigh: Int(math.image.size.height.rounded(.up)) * 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = math.image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        math.image.draw(in: NSRect(origin: .zero, size: math.image.size))
        NSGraphicsContext.restoreGraphicsState()
        var inked = 0
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { inked += 1 } }
        #expect(inked > 50, "the integral, limits and x dx must be drawn, not an empty image")
    }

    @Test func displayMathIsLargerThanInlineMath() throws {
        let typesetter = SwiftMathTypesetter()
        let inline = try #require(typesetter.render(#"\sum_{i=1}^{n} i"#, fontSize: 13, color: .black, display: false))
        let display = try #require(typesetter.render(#"\sum_{i=1}^{n} i"#, fontSize: 13, color: .black, display: true))
        #expect(display.image.size.height > inline.image.size.height)
    }

    @Test func texItCannotParseStaysUnicode() {
        let typesetter = SwiftMathTypesetter()
        #expect(typesetter.render(#"\frac{a"#, fontSize: 13, color: .black, display: false) == nil)
        #expect(typesetter.render(#"\notacommand{x}"#, fontSize: 13, color: .black, display: true) == nil)
        #expect(typesetter.render("   ", fontSize: 13, color: .black, display: false) == nil)
    }

    @Test func modelTeXIsCappedBeforeItReachesTheParser() {
        let typesetter = SwiftMathTypesetter()
        let long = String(repeating: "x+", count: SwiftMathTypesetter.maxCharacters / 2 + 1)
        #expect(typesetter.render(long, fontSize: 13, color: .black, display: false) == nil)
        let deep = String(repeating: "{", count: SwiftMathTypesetter.maxNesting + 1) + "x"
            + String(repeating: "}", count: SwiftMathTypesetter.maxNesting + 1)
        #expect(!SwiftMathTypesetter.accepts(deep))
        #expect(!SwiftMathTypesetter.accepts(String(repeating: #"\left("#, count: SwiftMathTypesetter.maxNesting + 1)))
        #expect(SwiftMathTypesetter.accepts(#"\sqrt{x^{2}+y^{2}}"#))
    }

    /// SwiftMath 1.7.3 traps on these (index out of range, force-unwrap): model text must
    /// never reach them. Color is meaningless for a template image anyway.
    @Test func colorCommandsStayUnicodeBecauseSwiftMathCrashesOnThem() {
        let typesetter = SwiftMathTypesetter()
        for tex in [#"x\textcolor{red}{}"#, #"x\textcolor{red}{\frac{a}{b}}"#, #"\textcolor{red}{x}"#,
                    #"\color{red}x"#, #"\colorbox{red}{x}"#, #"a\pagecolor{red}"#] {
            #expect(!SwiftMathTypesetter.accepts(tex), "\(tex) must stay Unicode")
            #expect(typesetter.render(tex, fontSize: 13, color: .black, display: false) == nil)
        }
        #expect(SwiftMathTypesetter.accepts(#"\mathrm{colour}"#))  // the word itself is fine
    }

    /// Each of these hit a SwiftMath `assert` in a debug build (fuzzing, 2026-10-27): a stray `}`
    /// inside `\sqrt[`, a fraction with an empty range. The vendored copy compiles asserts out,
    /// as upstream release builds do; the remote package in a debug app would trap here.
    @Test func inputsThatTrappedSwiftMathsAssertsNowTypesetOrFallBack() {
        let typesetter = SwiftMathTypesetter()
        let trapped = [
            #"[\atop\sqrt[\lim\binom\ldots}\sum|\end{pmatrix}\end{matrix}_\tilde\bar"#,
            #"\infty\infty\sqrt[}}\lim\text{\nolimits-}-["#,
            #"\sqrt[\,}}(\overset\cancel\right.['\dot("#,
            #"\sqrt[}x\nolimits%\,\boxed{\not\cancel \lim"#,
            #"\overline^\binom"#,
            #"\binom\sqrt[|%}\widehatx\over\begin{matrix}x2\end{aligned}\widehat "#,
        ]
        for tex in trapped {
            #expect(SwiftMathTypesetter.accepts(tex), "\(tex) must reach SwiftMath for this test to mean anything")
            for display in [false, true] {
                guard let math = typesetter.render(tex, fontSize: 13, color: .black, display: display) else { continue }
                var rect = NSRect(origin: .zero, size: math.image.size)
                #expect(math.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) != nil)
            }
        }
    }

    /// Hostile TeX a model might write (empty groups, stray operators, unknown environments):
    /// each is typeset and drawn without crashing the app (a probe found only the color forms).
    @Test func hostileTeXNeverCrashesTheApp() {
        let typesetter = SwiftMathTypesetter()
        for tex in Self.hostile {
            for display in [false, true] {
                guard let math = typesetter.render(tex, fontSize: 13, color: .black, display: display) else { continue }
                var rect = NSRect(origin: .zero, size: math.image.size)
                #expect(math.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) != nil, "\(tex)")
            }
        }
    }

    private static let hostile: [String] = [
        #"x"#,
        #"\textcolor{red}{x}"#,
        #"\color{red}x"#,
        #"\colorbox{red}{x}"#,
        #"x\colorbox{red}{}"#,
        #"\textcolor{zz}{x}"#,
        #"\hat{}"#,
        #"\vec{}"#,
        #"\widehat{}"#,
        #"\overline{}"#,
        #"\underline{}"#,
        #"\sqrt{}"#,
        #"\sqrt[]{x}"#,
        #"\frac{}{}"#,
        #"^"#,
        #"_"#,
        #"x^"#,
        #"{}^{}"#,
        #"\left(\right."#,
        #"\left("#,
        #"\right)"#,
        #"\left(x\middle|y\right)"#,
        #"\begin{matrix}\end{matrix}"#,
        #"\begin{pmatrix}&\\&\end{pmatrix}"#,
        #"\begin{cases}\end{cases}"#,
        #"\begin{aligned}a&=b\\\end{aligned}"#,
        #"\begin{foo}x\end{foo}"#,
        #"\begin{matrix}a&b\\c\end{matrix}"#,
        #"\end{matrix}"#,
        #"\sum\limits_0^1"#,
        #"\limits"#,
        #"\nolimits x"#,
        #"x\limits"#,
        #"\operatorname{}"#,
        #"\mathrm{}"#,
        #"\text{}"#,
        #"\displaystyle"#,
        #"&"#,
        #"\\"#,
        #"a\\b"#,
        #"\boxed{}"#,
        #"\not"#,
        #"\not="#,
        #"\overbrace{}"#,
        #"\underbrace{x}_{}"#,
        #"\binom{}{}"#,
        #"\atop"#,
        #"a\atop b"#,
        #"\over"#,
        #"a\over b\over c"#,
        #"\choose"#,
        #"\brack"#,
        #"\mathbb{}"#,
        #"\mathcal{x}"#,
        #"\bf"#,
        #"\rm x"#,
        #"\,\;\!\quad"#,
        #"\hspace{1cm}"#,
        #"x''''''''"#,
        #"\dot{\ddot{x}}"#,
        #"\frac{1}{\frac{1}{\frac{1}{x}}}"#,
        #"\left\{\begin{array}{cc}a&b\end{array}\right."#,
        #"\begin{array}{}\end{array}"#,
        #"\begin{eqnarray}a&=&b\end{eqnarray}"#,
        #"\begin{split}a\end{split}"#,
        #"\begin{gather}a\\b\end{gather}"#,
        #"\begin{vmatrix}\end{vmatrix}"#,
        #"\begin{Bmatrix}1\end{Bmatrix}"#,
        #"\tiny x"#,
        #"\big("#,
        #"\Bigg)"#,
        #"\bigl(\bigr)"#,
        #"\cancel{x}"#,
        #"\mathrel{x}"#,
        #"\stackrel{a}{b}"#,
        #"\overset{a}{b}"#,
        #"\underset{}{b}"#,
        #"\xrightarrow{a}"#,
        #"\tag{1}"#,
        #"\label{x}"#,
        #"\ref{x}"#,
        #"%comment"#,
        #"\%"#,
        ##"\#"##,
        #"x_{}^{}"#,
        #"_{}^{}x"#,
        #"\left.\right."#,
        #"\frac{a}{}"#,
        #"\sqrt[3]{}"#,
        #"\sqrt[]{}"#,
        #"\int_{}^{}"#,
        #"\prod"#,
        #"\lim_{x\to}"#,
    ]

    @Test func aFormulaIsTypesetOnceThenCached() throws {
        let typesetter = SwiftMathTypesetter()
        let first = try #require(typesetter.render("E=mc^2", fontSize: 13, color: .black, display: false))
        let again = try #require(typesetter.render("E=mc^2", fontSize: 13, color: .red, display: false))
        #expect(first.image === again.image)  // color doesn't matter: the image is a template
    }

    /// Typeset math is an image inside the paragraph's Text: VoiceOver gets the same words with the
    /// math read as Unicode, and text without math reads itself.
    @Test func textWithMathGetsAnAccessibilityLabelThatReadsTheFormula() {
        let inlines = RichMarkdownParser.inlines(#"Area is $\pi r^2$, **exactly**."#, streaming: false)
        #expect(RichMarkdownText.accessibilityLabel(for: inlines)
                == "Area is " + TeXUnicode.convert(#"\pi r^2"#) + ", exactly.")
        #expect(RichMarkdownText.accessibilityLabel(for: inlines)?.contains("\u{03C0}") == true)  // π
        #expect(RichMarkdownText.accessibilityLabel(for: RichMarkdownParser.inlines("No math here.", streaming: false)) == nil)
    }

    @Test func theAppTypesetsMathByDefault() {
        #expect(MathTypesetters.current is SwiftMathTypesetter)
    }
}
#endif
