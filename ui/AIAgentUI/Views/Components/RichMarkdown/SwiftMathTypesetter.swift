//
//  SwiftMathTypesetter.swift
//  AIAgentUI
//
//  Native LaTeX typesetting through SwiftMath (MIT, offline; owner approved 2026-10-27) behind
//  the `MathTypesetting` seam. Model TeX goes through `ModelTeX` first (the commands models
//  write that SwiftMath lacks). It is untrusted input: anything too long, too deeply nested or
//  that SwiftMath still can't parse returns nil, so it stays Unicode math text. Images are
//  templates drawn on demand at the screen's scale: the text's own color (light or dark) tints
//  them, so one cached image serves every appearance.
//

#if os(macOS)
import AppKit
import SwiftMath
import SwiftUI

@MainActor
final class SwiftMathTypesetter: MathTypesetting {
    nonisolated static let maxCharacters = 1_000
    /// Brace depth plus `\left` groups: SwiftMath's parser recurses on both.
    nonisolated static let maxNesting = 24
    /// Points, either side: a formula larger than this isn't worth an image.
    nonisolated static let maxSide: CGFloat = 4_000
    private static let cacheLimit = 256

    private enum Entry { case typeset(RenderedMath), unicode }
    private var cache: [String: Entry] = [:]
    private var order: [String] = []

    nonisolated static func accepts(_ latex: String) -> Bool {
        guard latex.count <= maxCharacters, !latex.allSatisfy(\.isWhitespace) else { return false }
        // SwiftMath 1.7.3 traps on `\textcolor` after another atom (index out of range, a
        // force-unwrap); a template image ignores color anyway, so every color macro stays Unicode.
        guard latex.range(of: #"\\[A-Za-z]*color"#, options: .regularExpression) == nil else { return false }
        var depth = 0
        var deepest = 0
        for character in latex {
            if character == "{" { depth += 1; deepest = max(deepest, depth) }
            if character == "}" { depth = max(0, depth - 1) }
        }
        return deepest + latex.components(separatedBy: #"\left"#).count - 1 <= maxNesting
    }

    func render(_ latex: String, fontSize: CGFloat, color: Color, display: Bool) -> RenderedMath? {
        let key = "\(display ? "D" : "T")\(fontSize)|\(latex)"
        if let entry = cache[key] {
            if case .typeset(let math) = entry { return math }
            return nil
        }
        let math = Self.accepts(latex) ? typeset(latex, fontSize: fontSize, display: display) : nil
        cache[key] = math.map(Entry.typeset) ?? .unicode
        order.append(key)
        if order.count > Self.cacheLimit { cache.removeValue(forKey: order.removeFirst()) }
        return math
    }

    private func typeset(_ source: String, fontSize: CGFloat, display: Bool) -> RenderedMath? {
        let prepared = ModelTeX.prepare(source, display: display)
        let latex = prepared.tex
        guard Self.accepts(latex) else { return nil }  // the rewrite is checked like the source
        let label = MTMathUILabel()
        label.displayErrorInline = false
        label.labelMode = display ? .display : .text
        label.textAlignment = .left
        label.fontSize = fontSize
        label.textColor = .black  // a template: SwiftUI tints it
        label.latex = latex
        guard label.error == nil else { return nil }
        let size = label.fittingSize
        guard size.width > 0, size.height > 0, size.width <= Self.maxSide, size.height <= Self.maxSide else {
            return nil
        }
        label.frame = CGRect(origin: .zero, size: size)
        label.layout()
        guard let list = label.displayList else { return nil }
        // A boxed answer (`\boxed{x = 5}`) gets a hairline box with room inside it.
        let pad: CGFloat = prepared.boxed ? (fontSize * 0.3).rounded(.up) : 0
        let canvas = CGSize(width: size.width + 2 * pad, height: size.height + 2 * pad)
        let image = NSImage(size: canvas, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.translateBy(x: pad, y: pad)
            list.draw(context)
            context.restoreGState()
            if pad > 0 {
                context.setStrokeColor(NSColor.black.cgColor)
                context.setLineWidth(1)
                context.stroke(CGRect(origin: .zero, size: canvas).insetBy(dx: 0.5, dy: 0.5))
            }
            return true
        }
        image.isTemplate = true
        // Where MTMathUILabel's layout puts the baseline: centred, at least half the font tall.
        let baseline = (size.height - max(list.ascent + list.descent, fontSize / 2)) / 2 + list.descent
        return RenderedMath(image: image, descent: baseline + pad)
    }
}
#endif
