#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// The rich-chat golden gate (owner, 2026-10-27: "the rendering of the chat text should be
/// markdown and LaTeX combined, of very high quality and clear"). Gemini-style answers
/// (`GeminiGoldenAnswers`) must: typeset every formula natively; never show raw TeX, `$$` or
/// `**` at any point while they stream in; and render readably in light and dark, read from the
/// drawn pixels (SMOKE_DUMP_DIR=<folder> keeps each capture to look at).
@MainActor
@Suite(.serialized) struct RichChatGoldenTests {
    /// Every formula in the blocks, with whether it's display math.
    static func formulas(_ blocks: [RichBlock]) -> [(tex: String, display: Bool)] {
        func inline(_ inlines: [RichInline]) -> [(String, Bool)] {
            inlines.compactMap { if case .math(let tex) = $0 { (tex, false) } else { nil } }
        }
        return blocks.flatMap { block -> [(String, Bool)] in
            switch block {
            case .math(let tex, _): return [(tex, true)]
            case .heading(_, let i), .paragraph(let i), .quote(let i): return inline(i)
            case .bullet(let items, _), .numbered(_, let items, _): return items.flatMap(inline)
            case .table(let headers, let rows): return (headers + rows.flatMap { $0 }).flatMap(inline)
            case .code, .mermaid, .rule: return []
            }
        }.map { (tex: $0.0, display: $0.1) }
    }

    /// The words as the renderer shows them: Markdown parsed, formulas left out (code blocks
    /// too: `$` there is code).
    static func shownWords(_ blocks: [RichBlock]) -> String {
        func words(_ inlines: [RichInline]) -> String {
            RichMarkdownText.segments(for: inlines).map {
                if case .text(let text) = $0 { String(text.characters) } else { " " }
            }.joined()
        }
        return blocks.map { block -> String in
            switch block {
            case .heading(_, let i), .paragraph(let i), .quote(let i): return words(i)
            case .bullet(let items, _), .numbered(_, let items, _): return items.map(words).joined(separator: "\n")
            case .table(let headers, let rows): return (headers + rows.flatMap { $0 }).map(words).joined(separator: "|")
            case .math, .code, .mermaid, .rule: return ""
            }
        }.joined(separator: "\n")
    }

    static let rawTeX = #"\\(frac|dfrac|tfrac|sqrt|begin|end|int|sum|lim|text|math[a-z]+|vec|left|right|cdot|pm|le|ge|Delta|bar|boxed|operatorname|implies|iff|quad|varphi|psi|lambda|det|tag|infty|cos|sin|pi)(?![A-Za-z])|\$\$|\\\[|\\\(|\\\]|\\\)"#

    @Test(arguments: GeminiGoldenAnswers.names)
    func everyFormulaTypesetsNatively(_ name: String) throws {
        let text = try #require(GeminiGoldenAnswers.byName[name])
        let found = Self.formulas(RichMarkdownParser.parse(text, streaming: false))
        #expect(found.count >= 3, "\(name): the answer's formulas were read as text")
        let typesetter = SwiftMathTypesetter()
        for formula in found {
            #expect(typesetter.render(formula.tex, fontSize: 14, color: .black, display: formula.display) != nil,
                    "\(name): `\(formula.tex)` fell back to Unicode")
        }
    }

    @Test(arguments: GeminiGoldenAnswers.names)
    func noMomentOfStreamingShowsRawTeX(_ name: String) throws {
        let text = try #require(GeminiGoldenAnswers.byName[name])
        var prefixes = stride(from: 1, to: text.count, by: 3).map { String(text.prefix($0)) }
        prefixes.append(text)
        let cache = RichMarkdownBlockCache()
        for (index, prefix) in prefixes.enumerated() {
            let streaming = index < prefixes.count - 1
            let blocks = cache.blocks(for: prefix, streaming: streaming)
            #expect(blocks == RichMarkdownParser.parse(prefix, streaming: streaming))  // the cache never drifts
            let words = Self.shownWords(blocks)
            if let raw = words.range(of: Self.rawTeX, options: .regularExpression) {
                Issue.record("\(name) at \(prefix.count) chars shows raw TeX: \(words[raw])")
                return
            }
            if words.contains("**") {
                Issue.record("\(name) at \(prefix.count) chars shows literal ** ")
                return
            }
        }
    }

    @Test(arguments: GeminiGoldenAnswers.names, [false, true])
    func rendersReadablyInLightAndDark(_ name: String, _ dark: Bool) async throws {
        let scheme: ColorScheme = dark ? .dark : .light
        let text = try #require(GeminiGoldenAnswers.byName[name])
        let view = RichMarkdownView(text: text, isStreaming: false)
            .frame(width: 620, alignment: .topLeading)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.panelBackground)
        let host = SmokeHost(view, size: CGSize(width: 700, height: 900), scheme: scheme)
        defer { host.close() }
        await host.settle()
        let ink = try #require(host.inkRatio())
        #expect(ink > 0.002, "\(name) (\(scheme)) drew almost nothing: ink \(ink)")
        let read = host.readText()
        #expect(read.count >= 3, "\(name) (\(scheme)): no readable text")
        for line in read {
            #expect(line.string.range(of: Self.rawTeX, options: .regularExpression) == nil,
                    "\(name) (\(scheme)) shows raw TeX: \(line.string)")
            #expect(!line.string.contains("**"), "\(name) (\(scheme)) shows literal **: \(line.string)")
        }
        let contrasts = read.map { $0.contrast }.sorted()
        #expect((contrasts[contrasts.count / 2]) >= 4.5, "\(name) (\(scheme)): text contrast \(contrasts)")
        let idle = await host.idle(1)
        #expect(idle.layouts <= 2, "\(name) (\(scheme)) keeps laying out when idle: \(idle.layouts)")
    }
}
#endif
