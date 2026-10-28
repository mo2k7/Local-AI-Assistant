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

/// One piece of a line: Markdown-styled text, a formula, or a formula still arriving.
enum RichTextSegment: Equatable {
    case text(AttributedString)
    case math(String)
    case pendingMath
}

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
        var value = ModelTextLinks.sanitized(parsed)  // model text: only web links stay clickable
        for run in value.runs where run.inlinePresentationIntent?.contains(.code) == true {
            value[run.range].backgroundColor = Theme.neutralFill  // inline code reads as a chip
        }
        attributedCache[markdown] = value
        attributedOrder.append(markdown)
        if attributedOrder.count > attributedCacheLimit {
            attributedCache.removeValue(forKey: attributedOrder.removeFirst())
        }
        return value
    }

    /// Where a formula sits while the line's Markdown is parsed (private use: never model text).
    private static let mathMark: Unicode.Scalar = "\u{E000}"
    private static let pendingMark: Unicode.Scalar = "\u{E001}"

    /// A line's inlines as styled text and formulas. The Markdown is parsed once for the whole
    /// line with each formula as a placeholder, so emphasis around math (`**the root $x$**`)
    /// is one bold run, never literal asterisks.
    static func segments(for inlines: [RichInline]) -> [RichTextSegment] {
        guard inlines.contains(where: { if case .markdown = $0 { false } else { true } }) else {
            return inlines.compactMap { if case .markdown(let m) = $0 { .text(attributed(m)) } else { nil } }
        }
        // While an answer streams, every line but the last is the same as last time.
        if let cached = segmentCache[inlines] { return cached }
        let found = buildSegments(for: inlines)
        segmentCache[inlines] = found
        segmentOrder.append(inlines)
        if segmentOrder.count > attributedCacheLimit {
            segmentCache.removeValue(forKey: segmentOrder.removeFirst())
        }
        return found
    }

    private static var segmentCache: [[RichInline]: [RichTextSegment]] = [:]
    private static var segmentOrder: [[RichInline]] = []

    private static func buildSegments(for inlines: [RichInline]) -> [RichTextSegment] {
        var source = ""
        var formulas: [String] = []
        for inline in inlines {
            switch inline {
            case .markdown(let markdown):
                // Model text never carries a placeholder of its own.
                if markdown.unicodeScalars.contains(where: { (0xE000...0xF8FF).contains($0.value) }) {
                    source += String(String.UnicodeScalarView(markdown.unicodeScalars.map {
                        (0xE000...0xF8FF).contains($0.value) ? "\u{FFFD}" : $0
                    }))
                } else {
                    source += markdown
                }
            case .math(let tex):
                source.unicodeScalars.append(mathMark); formulas.append(tex)
            case .pendingMath:
                source.unicodeScalars.append(pendingMark)
            }
        }
        let parsed = attributed(source)
        var out: [RichTextSegment] = []
        var next = formulas.makeIterator()
        var start = parsed.startIndex
        var index = parsed.startIndex
        while index < parsed.endIndex {
            let first = parsed.characters[index].unicodeScalars.first
            let after = parsed.characters.index(after: index)
            if first == mathMark || first == pendingMark {
                if start < index { out.append(.text(AttributedString(parsed[start..<index]))) }
                if first == pendingMark {
                    out.append(.pendingMath)
                } else if let tex = next.next() {
                    out.append(.math(tex))
                }
                start = after
            }
            index = after
        }
        if start < parsed.endIndex { out.append(.text(AttributedString(parsed[start..<parsed.endIndex]))) }
        return out
    }

    /// One `Text` for a run of inlines: Markdown, math (typeset or Unicode) and placeholders.
    /// Formulas are set at `size`, the words' own size.
    static func text(for inlines: [RichInline], color: Color = Theme.fg1, size: CGFloat = mathFontSize) -> Text {
        segments(for: inlines).reduce(Text(verbatim: "")) { result, segment in
            switch segment {
            case .text(let text):
                return result + Text(text)
            case .math(let tex):
                return result + mathText(tex, color: color, size: size)
            case .pendingMath:
                return result + Text(Image(systemName: IconKey.more.systemName)).foregroundColor(Theme.fg3)
            }
        }
    }

    static func mathText(_ tex: String, color: Color, size: CGFloat = mathFontSize) -> Text {
        #if os(macOS)
        if let math = MathTypesetters.current?.render(tex, fontSize: size, color: color, display: false) {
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
        segments(for: inlines).map { segment in
            switch segment {
            case .text(let text): String(text.characters)
            case .math(let tex): TeXUnicode.convert(tex)
            case .pendingMath: pendingMathPlaceholder
            }
        }.joined()
    }

    static func plain(_ block: RichBlock) -> String {
        switch block {
        case .heading(_, let inlines), .paragraph(let inlines), .quote(let inlines): plain(inlines)
        case .bullet(let items, _): items.map { "• " + plain($0) }.joined(separator: "\n")
        case .numbered(let start, let items, _):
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
    @Environment(\.richMarkdownTypography) private var type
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
        VStack(alignment: .leading, spacing: type.blockSpacing ?? style.blockSpacing) {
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
    @Environment(\.richMarkdownTypography) private var type

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.style == rhs.style
    }

    var body: some View {
        switch block {
        case .heading(let level, let inlines):
            HStack(alignment: .center, spacing: Theme.Spacing.s) {
                if type.accented {
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.accent.opacity(0.65))
                        .frame(width: 3, height: type.headingSize(level) + 4)
                }
                line(inlines, font: type.heading(level), size: type.headingSize(level))
            }
            .padding(.top, level <= 2 ? type.lineSpacing + 2 : 0)
            .accessibilityAddTraits(.isHeader)
        case .paragraph(let inlines):
            line(inlines, font: type.body, size: type.bodySize)
        case .bullet(let items, let levels):
            list(items, levels: levels, markers: RichListMarkers.markers(count: items.count, levels: levels, start: nil))
        case .numbered(let start, let items, let levels):
            list(items, levels: levels, markers: RichListMarkers.markers(count: items.count, levels: levels, start: start))
        case .quote(let inlines):
            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                RoundedRectangle(cornerRadius: 1.5).fill(type.accented ? Theme.accent.opacity(0.55) : Theme.fg3)
                    .frame(width: 3)
                line(inlines, font: type.body, size: type.bodySize, color: Theme.fg2)
            }
            .fixedSize(horizontal: false, vertical: true)  // the bar is as tall as the quote
            .padding(.vertical, 2)
        case .code(let language, let text, let closed):
            RichCodeBlockView(language: language, code: text, closed: closed)
        case .mermaid(let source):
            RichDiagramView(source: source)
        case .math(let tex, let closed):
            RichDisplayMathView(tex: tex, closed: closed)
        case .table(let headers, let rows):
            table(headers: headers, rows: rows)
        case .rule:
            Divider().padding(.vertical, Theme.Spacing.xs)
        }
    }

    /// One wrapped line of words and formulas at the host's type.
    private func line(_ inlines: [RichInline], font: Font, size: CGFloat, color: Color = Theme.fg1) -> some View {
        RichMarkdownText.text(for: inlines, color: color, size: size)
            .font(font).foregroundStyle(color)
            .lineSpacing(type.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(MathAccessibility(inlines: inlines))
    }

    private func list(_ items: [[RichInline]], levels: [Int], markers: [String]) -> some View {
        VStack(alignment: .leading, spacing: type.itemSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, inlines in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                    Text(verbatim: markers[index]).font(type.body.monospacedDigit())
                        .foregroundStyle(type.accented ? Theme.accent : Theme.fg2)
                        .frame(minWidth: type.markerWidth, alignment: .trailing)
                    line(inlines, font: type.body, size: type.bodySize)
                }
                .padding(.leading, CGFloat(levels.indices.contains(index) ? levels[index] : 0) * type.indent)
            }
        }
    }

    /// Wide tables scroll sideways (nothing is clipped); a long cell wraps at `maxCellWidth`.
    private func table(headers: [[RichInline]], rows: [[[RichInline]]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, cell in cellView(cell, header: true) }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider()
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in cellView(cell, header: false) }
                    }
                }
            }
            .background(Theme.insetFill)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.group, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cellView(_ cell: [RichInline], header: Bool) -> some View {
        RichMarkdownText.text(for: cell, color: Theme.fg1, size: type.bodySize)
            .font(header ? type.body.weight(.semibold) : type.body).foregroundStyle(Theme.fg1)
            .lineSpacing(type.lineSpacing / 2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: type.maxCellWidth, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.s + 2).padding(.vertical, Theme.Spacing.xs + 2)
            .frame(maxWidth: .infinity, alignment: .leading)  // the header band spans its column
            .background(header ? Theme.neutralFill : .clear)
            .modifier(MathAccessibility(inlines: cell))
    }
}

/// List markers: bullets change shape per level; numbers count per level (a nested run starts
/// at 1 under its item, the top level at the list's own start).
enum RichListMarkers {
    nonisolated static func markers(count: Int, levels: [Int], start: Int?) -> [String] {
        var counters: [Int: Int] = [:]
        return (0..<count).map { index in
            let level = levels.indices.contains(index) ? levels[index] : 0
            guard let start else { return ["\u{2022}", "\u{25E6}", "\u{25AA}"][min(level, 2)] }
            counters = counters.filter { $0.key <= level }
            let number = counters[level].map { $0 + 1 } ?? (level == 0 ? start : 1)
            counters[level] = number
            return "\(number)."
        }
    }
}

/// Display math: centred on its own row with room above and below; a formula wider than the
/// row scrolls sideways instead of being clipped. A placeholder while it streams in.
private struct RichDisplayMathView: View {
    let tex: String
    let closed: Bool
    @Environment(\.richMarkdownTypography) private var type

    var body: some View {
        if !closed {
            Icon(.more, size: 16).foregroundStyle(Theme.fg3)
                .frame(maxWidth: .infinity, minHeight: 32)
                .accessibilityLabel("Formula still arriving")
        } else {
            ViewThatFits(in: .horizontal) {
                formula.frame(maxWidth: .infinity)
                ScrollView(.horizontal, showsIndicators: false) { formula }
            }
            .padding(.vertical, max(Theme.Spacing.xs, type.lineSpacing + 2))
        }
    }

    @ViewBuilder private var formula: some View {
        #if os(macOS)
        if let math = MathTypesetters.current?.render(tex, fontSize: type.bodySize, color: Theme.fg1, display: true) {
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
        Text(verbatim: TeXUnicode.convert(tex)).font(type.body).italic().foregroundStyle(Theme.fg1)
            .textSelection(.enabled)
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
            case .bullet(let items, _), .numbered(_, let items, _): return items.contains(where: hasMath)
            case .table(let headers, let rows): return headers.contains(where: hasMath) || rows.contains { $0.contains(where: hasMath) }
            case .rule: return false
            }
        }
    }

    private static func hasMath(_ inlines: [RichInline]) -> Bool {
        inlines.contains { if case .markdown = $0 { return false } else { return true } }
    }
}
