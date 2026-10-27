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

    @Test func aFormulaIsTypesetOnceThenCached() throws {
        let typesetter = SwiftMathTypesetter()
        let first = try #require(typesetter.render("E=mc^2", fontSize: 13, color: .black, display: false))
        let again = try #require(typesetter.render("E=mc^2", fontSize: 13, color: .red, display: false))
        #expect(first.image === again.image)  // color doesn't matter: the image is a template
    }

    @Test func theAppTypesetsMathByDefault() {
        #expect(MathTypesetters.current is SwiftMathTypesetter)
    }
}
#endif
