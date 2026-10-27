//
//  RichMarkdownView.swift
//  AIAgentUI
//
//  Native Markdown + LaTeX for chat, notes and documents (power features Session 1, no web
//  views). Paragraphs are one `Text` each (Markdown runs + math), so text stays selectable;
//  math renders through `MathTypesetting` (SwiftMath on macOS) when it can, else as Unicode
//  math text (`TeXUnicode`). While streaming, unfinished math shows a placeholder, never raw TeX.
//  Fonts and colors come from `Theme` only; math uses the body font size.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Renders TeX as an image (a native typesetter such as SwiftMath plugs in here).
@MainActor
protocol MathTypesetting: AnyObject {
    func render(_ latex: String, fontSize: CGFloat, color: Color, display: Bool) -> RenderedMath?
}

struct RenderedMath {
    #if os(macOS)
    let image: NSImage
    #endif
    /// Points below the baseline (the inline image sits on the text baseline).
    let descent: CGFloat
}

@MainActor
enum MathTypesetters {
    /// The installed typesetter; nil draws math as Unicode text.
    static var current: MathTypesetting? = {
        #if os(macOS)
        SwiftMathTypesetter()
        #else
        nil
        #endif
    }()
}

enum RichMarkdownStyle: Sendable {
    case chat, note, document

    var blockSpacing: CGFloat { self == .note ? Theme.Spacing.s : Theme.Spacing.m }
}

// MARK: - Text building (pure, also used by Copy as… and accessibility)

@MainActor
enum RichMarkdownText {
    nonisolated static let pendingMathPlaceholder = "\u{22EF}"
    static let mathFontSize: CGFloat = 13  // = Theme.Fonts.body

    private static var attributedCache: [String: AttributedString] = [:]
    private static var attributedOrder: [String] = []
    private static let attributedCacheLimit = 512

    /// Inline Markdown → attributed text, cached: while an answer streams, every paragraph
    /// but the last is unchanged between updates.
    static func attributed(_ markdown: String) -> AttributedString {
        if let cached = attributedCache[markdown] { return cached }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
        let value = ModelTextLinks.sanitized(parsed)  // model text: only web links stay clickable
        attributedCache[markdown] = value
        attributedOrder.append(markdown)
        if attributedOrder.count > attributedCacheLimit {
            attributedCache.removeValue(forKey: attributedOrder.removeFirst())
        }
        return value
    }

    /// One `Text` for a run of inlines: Markdown, math (typeset or Unicode) and placeholders.
    static func text(for inlines: [RichInline], color: Color = Theme.fg1) -> Text {
        inlines.reduce(Text(verbatim: "")) { result, inline in
            switch inline {
            case .markdown(let markdown):
                return result + Text(attributed(markdown))
            case .math(let tex):
                return result + mathText(tex, color: color)
            case .pendingMath:
                return result + Text(Image(systemName: IconKey.more.systemName)).foregroundColor(Theme.fg3)
            }
        }
    }

    static func mathText(_ tex: String, color: Color) -> Text {
        #if os(macOS)
        if let math = MathTypesetters.current?.render(tex, fontSize: mathFontSize, color: color, display: false) {
            return Text(Image(nsImage: math.image).renderingMode(.template)).foregroundColor(color)
                .baselineOffset(-math.descent)
        }
        #endif
        return Text(verbatim: TeXUnicode.convert(tex)).italic()
    }

    /// The `Text` a block's own inlines make (nil for blocks without one, like code).
    static func inlineText(for block: RichBlock) -> Text? {
        switch block {
        case .heading(_, let inlines), .paragraph(let inlines), .quote(let inlines):
            return text(for: inlines)
        default:
            return nil
        }
    }

    /// The same Markdown with its inline math as Unicode (code spans untouched): for text
    /// that renders through `AttributedString` (notes, document answers).
    nonisolated static func unicodeMath(_ markdown: String) -> String {
        guard markdown.contains("$") || markdown.contains("\\(") else { return markdown }
        return RichMarkdownParser.inlines(markdown, streaming: false).map { inline in
            switch inline {
            case .markdown(let text): text
            case .math(let tex): TeXUnicode.convert(tex)
            case .pendingMath: pendingMathPlaceholder
            }
        }.joined()
    }

    /// What VoiceOver reads for inlines with math (typeset math is an image inside the Text): the
    /// same words with the math as Unicode. nil when there's no math: the Text reads itself.
    static func accessibilityLabel(for inlines: [RichInline]) -> String? {
        guard inlines.contains(where: { if case .markdown = $0 { false } else { true } }) else { return nil }
        return plain(inlines)
    }

    /// Plain text of the blocks: Markdown markup removed, math as Unicode.
    static func plain(_ blocks: [RichBlock]) -> String {
        blocks.map(plain).joined(separator: "\n")
    }

    static func plain(_ inlines: [RichInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .markdown(let markdown): String(attributed(markdown).characters)
            case .math(let tex): TeXUnicode.convert(tex)
            case .pendingMath: pendingMathPlaceholder
            }
        }.joined()
    }

    static func plain(_ block: RichBlock) -> String {
        switch block {
        case .heading(_, let inlines), .paragraph(let inlines), .quote(let inlines): plain(inlines)
        case .bullet(let items): items.map { "• " + plain($0) }.joined(separator: "\n")
        case .numbered(let start, let items):
            items.enumerated().map { "\(start + $0.offset). " + plain($0.element) }.joined(separator: "\n")
        case .code(_, let text, _), .mermaid(let text): text
        case .math(let tex, let closed): closed ? TeXUnicode.convert(tex) : pendingMathPlaceholder
        case .table(let headers, let rows):
            ([headers] + rows).map { $0.map(plain).joined(separator: "\t") }.joined(separator: "\n")
        case .rule: "—"
        }
    }
}

// MARK: - View

struct RichMarkdownView: View {
    static let textIsSelectable = true

    let text: String
    let isStreaming: Bool
    var style: RichMarkdownStyle = .chat
    @Environment(\.openURL) private var openURL
    /// While streaming, only the text after the last finished block is parsed again.
    @State private var blockCache = RichMarkdownBlockCache()

    init(text: String, isStreaming: Bool, style: RichMarkdownStyle = .chat) {
        self.text = text
        self.isStreaming = isStreaming
        self.style = style
    }

    /// Finished blocks are selectable; the block still being written isn't while it streams
    /// (SwiftUI drops a selection whenever its text changes, and a selectable Text costs a
    /// full re-layout). Finished blocks are Equatable views: they never re-lay out per token.
    nonisolated static func isSelectable(blockIndex: Int, blockCount: Int, isStreaming: Bool) -> Bool {
        !(isStreaming && blockIndex == blockCount - 1)
    }

    var body: some View {
        let blocks = blockCache.blocks(for: text, streaming: isStreaming)
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if Self.isSelectable(blockIndex: index, blockCount: blocks.count, isStreaming: isStreaming) {
                    RichBlockView(block: block, style: style).equatable().textSelection(.enabled)
                } else {
                    RichBlockView(block: block, style: style).equatable()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, ModelTextLinks.guardAction(openURL))
    }
}

/// Reads typeset inline math aloud as Unicode (`RichMarkdownText.accessibilityLabel`).
private struct MathAccessibility: ViewModifier {
    let inlines: [RichInline]

    func body(content: Content) -> some View {
        if let label = RichMarkdownText.accessibilityLabel(for: inlines) {
            content.accessibilityLabel(Text(verbatim: label))
        } else {
            content
        }
    }
}

private struct RichBlockView: View, Equatable {
    let block: RichBlock
    let style: RichMarkdownStyle

    var body: some View {
        switch block {
        case .heading(let level, let inlines):
            RichMarkdownText.text(for: inlines)
                .font(level == 1 ? Theme.Fonts.paneTitle : level == 2 ? Theme.Fonts.rowTitle : Theme.Fonts.body)
                .foregroundStyle(Theme.fg1)
                .modifier(MathAccessibility(inlines: inlines))
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let inlines):
            RichMarkdownText.text(for: inlines).font(Theme.Fonts.body).foregroundStyle(Theme.fg1)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(MathAccessibility(inlines: inlines))
        case .bullet(let items):
            list(items.map { (marker: "\u{2022}", inlines: $0) })
        case .numbered(let start, let items):
            list(items.enumerated().map { (marker: "\(start + $0.offset).", inlines: $0.element) })
        case .quote(let inlines):
            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                RoundedRectangle(cornerRadius: 1).fill(Theme.fg3).frame(width: 2)
                RichMarkdownText.text(for: inlines, color: Theme.fg2).font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg2).fixedSize(horizontal: false, vertical: true)
                    .modifier(MathAccessibility(inlines: inlines))
            }
        case .code(let language, let text, let closed):
            RichCodeBlockView(language: language, code: text, closed: closed)
        case .mermaid(let source):
            RichDiagramView(source: source)
        case .math(let tex, let closed):
            RichDisplayMathView(tex: tex, closed: closed)
        case .table(let headers, let rows):
            table(headers: headers, rows: rows)
        case .rule:
            Divider()
        }
    }

    private func list(_ items: [(marker: String, inlines: [RichInline])]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Text(verbatim: item.marker).font(Theme.Fonts.body).foregroundStyle(Theme.fg2)
                    RichMarkdownText.text(for: item.inlines).font(Theme.Fonts.body).foregroundStyle(Theme.fg1)
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(MathAccessibility(inlines: item.inlines))
                }
            }
        }
    }

    private func table(headers: [[RichInline]], rows: [[[RichInline]]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: Theme.Spacing.m, verticalSpacing: Theme.Spacing.xs) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, cell in
                        RichMarkdownText.text(for: cell).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                            .modifier(MathAccessibility(inlines: cell))
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            RichMarkdownText.text(for: cell).font(Theme.Fonts.body).foregroundStyle(Theme.fg1)
                                .modifier(MathAccessibility(inlines: cell))
                        }
                    }
                }
            }
            .padding(Theme.Spacing.s)
        }
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous))
    }
}

/// Display math: its own row, scrolls sideways when wide; a placeholder while it streams in.
private struct RichDisplayMathView: View {
    let tex: String
    let closed: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if !closed {
                Icon(.more, size: 16).foregroundStyle(Theme.fg3)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .accessibilityLabel("Formula still arriving")
            } else {
                ScrollView(.horizontal, showsIndicators: false) { formula.padding(.vertical, Theme.Spacing.xs) }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var formula: some View {
        #if os(macOS)
        if let math = MathTypesetters.current?.render(tex, fontSize: RichMarkdownText.mathFontSize,
                                                       color: Theme.fg1, display: true) {
            Image(nsImage: math.image).renderingMode(.template).foregroundStyle(Theme.fg1)
                .accessibilityLabel(Text(verbatim: TeXUnicode.convert(tex)))
        } else {
            unicode
        }
        #else
        unicode
        #endif
    }

    private var unicode: some View {
        Text(verbatim: TeXUnicode.convert(tex)).font(Theme.Fonts.body).italic().foregroundStyle(Theme.fg1)
    }
}


/// Which messages render through `RichMarkdownView` (math, code or diagrams); plain prose
/// keeps the chat bubble's own renderer and its look.
enum RichMarkdownRouting {
    static func wantsRich(_ text: String, streaming: Bool = false) -> Bool {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") || text.contains("```")
        else { return false }
        return RichMarkdownParser.parse(text, streaming: streaming).contains { block in
            switch block {
            case .code, .mermaid, .math: return true
            case .heading(_, let inlines), .paragraph(let inlines), .quote(let inlines): return hasMath(inlines)
            case .bullet(let items), .numbered(_, let items): return items.contains(where: hasMath)
            case .table(let headers, let rows): return headers.contains(where: hasMath) || rows.contains { $0.contains(where: hasMath) }
            case .rule: return false
            }
        }
    }

    private static func hasMath(_ inlines: [RichInline]) -> Bool {
        inlines.contains { if case .markdown = $0 { return false } else { return true } }
    }
}
