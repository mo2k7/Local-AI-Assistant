//
//  RichMarkdownParser.swift
//  AIAgentUI
//
//  Streaming-aware Markdown + LaTeX blocks for `RichMarkdownView` (chat, notes, documents).
//  Block structure is parsed here; inline emphasis, code spans and links stay Markdown text
//  for Foundation's inline parser. Math: `$…$`, `\(…\)` and mid-sentence `$$…$$` / `\[…\]`
//  inline; `$$…$$` and `\[…\]` opening a line as blocks. A `$` whose formula would hold
//  another `$` is currency, not math ("$5, and x is $x$"). While streaming, math that hasn't
//  closed yet becomes a placeholder instead of flashing raw TeX; once the text is complete,
//  unclosed delimiters are literal text.
//

import Foundation

enum RichInline: Hashable, Sendable {
    /// Markdown inline text (emphasis, code spans, links), rendered by Foundation.
    case markdown(String)
    /// TeX source of an inline formula.
    case math(String)
    /// A formula still streaming in: drawn as a placeholder until it closes.
    case pendingMath
}

enum RichBlock: Equatable, Sendable {
    case heading(level: Int, [RichInline])
    case paragraph([RichInline])
    /// `levels`: each item's nesting depth (0 = top); empty when every item is at the top.
    case bullet([[RichInline]], levels: [Int] = [])
    case numbered(start: Int, [[RichInline]], levels: [Int] = [])
    case quote([RichInline])
    case code(language: String, text: String, closed: Bool)
    case mermaid(String)
    case math(String, closed: Bool)
    case table(headers: [[RichInline]], rows: [[[RichInline]]])
    case rule
}

enum RichMarkdownParser {
    /// Longest tail an unclosed inline `$` may hide behind a placeholder while streaming.
    static let maxPendingMathCharacters = 300

    static func parse(_ text: String, streaming: Bool) -> [RichBlock] {
        var parser = BlockParser(lines: text.components(separatedBy: "\n"), streaming: streaming)
        return parser.run()
    }

    /// Where the text's finished blocks end: `utf8Offset` is the start of the last top-level
    /// blank line that has text after it, `blockCount` the blocks before it. Lists, tables,
    /// quotes and paragraphs stop at a blank line, and fences and display math are closed by
    /// the time the top level reaches one, so those blocks never change as more text arrives.
    struct Boundary: Equatable, Sendable {
        let utf8Offset: Int
        let blockCount: Int
    }

    static func parseWithBoundary(_ text: String, streaming: Bool) -> (blocks: [RichBlock], boundary: Boundary?) {
        let lines = text.components(separatedBy: "\n")
        var parser = BlockParser(lines: lines, streaming: streaming)
        let blocks = parser.run()
        guard let (line, count) = parser.lastBoundary else { return (blocks, nil) }
        let offset = lines[..<line].reduce(0) { $0 + $1.utf8.count + 1 }
        return (blocks, Boundary(utf8Offset: offset, blockCount: count))
    }

    // MARK: Inline

    static func inlines(_ text: String, streaming: Bool) -> [RichInline] {
        let chars = Array(text)
        var out: [RichInline] = []
        var buffer = ""
        func flush() {
            if !buffer.isEmpty { out.append(.markdown(buffer)); buffer = "" }
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "`" {  // a code span: copied verbatim, never math
                var run = 0
                while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                if let close = findRun(chars, of: "`", length: run, from: i + run) {
                    buffer += String(chars[i..<(close + run)])
                    i = close + run
                } else {
                    buffer += String(chars[i..<(i + run)])
                    i += run
                }
                continue
            }
            if c == "\\", i + 1 < chars.count {
                if let close = bracketClose(chars, at: i) {
                    flush(); out.append(.math(String(chars[(i + 2)..<close]))); i = close + 2
                    continue
                }
                if "([".contains(chars[i + 1]), streaming, chars.count - i <= maxPendingMathCharacters {
                    flush(); out.append(.pendingMath); return out
                }
                buffer += String(chars[i...(i + 1)])  // `\$` and other escapes stay literal
                i += 2
                continue
            }
            if c == "$" {
                if i + 1 < chars.count, chars[i + 1] == "$" {  // inline $$…$$
                    if let close = find(chars, "$$", from: i + 2), close > i + 2 {
                        flush(); out.append(.math(String(chars[(i + 2)..<close]))); i = close + 2
                        continue
                    }
                    if streaming, chars.count - i <= maxPendingMathCharacters {
                        flush(); out.append(.pendingMath); return out
                    }
                    buffer += "$$"; i += 2
                    continue
                }
                if i + 1 < chars.count, !chars[i + 1].isWhitespace {
                    if let close = closingDollar(chars, from: i + 1) {
                        if !holdsDollar(chars, from: i + 1, to: close) {
                            flush(); out.append(.math(String(chars[(i + 1)..<close]))); i = close + 1
                            continue
                        }
                        buffer.append(c); i += 1  // currency: "$5, and x is $x$"
                        continue
                    }
                    if streaming, !chars[i + 1].isNumber, chars.count - i <= maxPendingMathCharacters {
                        flush(); out.append(.pendingMath); return out
                    }
                }
                buffer.append(c); i += 1
                continue
            }
            buffer.append(c)
            i += 1
        }
        flush()
        if streaming, case .markdown(let tail)? = out.last {
            out[out.count - 1] = .markdown(closingStreamedEmphasis(tail))
        }
        return out
    }

    /// The streaming tail's bold that hasn't closed yet (`**Newton's se`) reads bold as it
    /// arrives, and an opener with nothing after it yet (`- **`) waits unseen: never literal
    /// asterisks (code spans don't count). The finished text is parsed as written.
    private static func closingStreamedEmphasis(_ text: String) -> String {
        let outside = text.replacingOccurrences(of: #"`[^`]*`"#, with: "", options: .regularExpression)
        let bold = outside.components(separatedBy: "**").count - 1
        guard bold % 2 == 1, let last = text.range(of: "**", options: .backwards) else { return text }
        if text[last.upperBound...].contains(where: { !$0.isWhitespace }) { return text + "**" }
        return String(text[..<last.lowerBound]) + String(text[last.upperBound...])
    }

    /// `\(…\)` or `\[…\]` starting at `i`: the index of its closing backslash.
    private static func bracketClose(_ chars: [Character], at i: Int) -> Int? {
        guard i + 1 < chars.count else { return nil }
        switch chars[i + 1] {
        case "(": return find(chars, "\\)", from: i + 2)
        case "[": return find(chars, "\\]", from: i + 2)
        default: return nil
        }
    }

    /// An unescaped `$` inside a would-be formula: the opening `$` was currency.
    private static func holdsDollar(_ chars: [Character], from start: Int, to end: Int) -> Bool {
        (start..<end).contains { chars[$0] == "$" && ($0 == 0 || chars[$0 - 1] != "\\") }
    }

    /// Where an inline formula starting at `i` ends (one past its closing delimiter), by the
    /// same rules as `inlines`; nil when `i` doesn't start one. Table rows use it so a `|`
    /// inside math (`$|x|$`) never splits a cell.
    static func inlineMathEnd(_ chars: [Character], at i: Int) -> Int? {
        guard i < chars.count else { return nil }
        if chars[i] == "\\" { return bracketClose(chars, at: i).map { $0 + 2 } }
        guard chars[i] == "$", i + 1 < chars.count else { return nil }
        if chars[i + 1] == "$" {
            guard let close = find(chars, "$$", from: i + 2), close > i + 2 else { return nil }
            return close + 2
        }
        guard !chars[i + 1].isWhitespace, let close = closingDollar(chars, from: i + 1),
              !holdsDollar(chars, from: i + 1, to: close) else { return nil }
        return close + 1
    }

    /// A table row's cells: split on `|` outside code spans, math and `\|` escapes. While a
    /// formula is still arriving at the end of the streaming row, the rest of the row is its cell.
    static func tableCells(_ line: String, streaming: Bool = false) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row.removeLast() }
        let chars = Array(row)
        var cells: [String] = []
        var current = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let end = inlineMathEnd(chars, at: i) {
                current += String(chars[i..<end]); i = end
                continue
            }
            if streaming, c == "$", i + 1 < chars.count, !chars[i + 1].isWhitespace, !chars[i + 1].isNumber {
                current += String(chars[i...]); i = chars.count
                continue
            }
            if c == "\\", i + 1 < chars.count {
                current += String(chars[i...(i + 1)]); i += 2
                continue
            }
            if c == "`" {
                var run = 0
                while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                let end = findRun(chars, of: "`", length: run, from: i + run).map { $0 + run } ?? (i + run)
                current += String(chars[i..<end]); i = end
                continue
            }
            if c == "|" {
                cells.append(current); current = ""; i += 1
                continue
            }
            current.append(c); i += 1
        }
        cells.append(current)
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// A closing `$`: non-space before it, not escaped, not followed by a digit (`$5 and $10`).
    private static func closingDollar(_ chars: [Character], from start: Int) -> Int? {
        var j = start + 1
        while j < chars.count {
            if chars[j] == "`" { return nil }
            if chars[j] == "$", !chars[j - 1].isWhitespace, chars[j - 1] != "\\",
               j + 1 >= chars.count || !chars[j + 1].isNumber {
                return j
            }
            j += 1
        }
        return nil
    }

    private static func find(_ chars: [Character], _ needle: String, from start: Int) -> Int? {
        let pattern = Array(needle)
        guard start <= chars.count - pattern.count else { return nil }
        var j = start
        while j <= chars.count - pattern.count {
            if Array(chars[j..<(j + pattern.count)]) == pattern { return j }
            j += 1
        }
        return nil
    }

    private static func findRun(_ chars: [Character], of mark: Character, length: Int, from start: Int) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == mark {
                var run = 0
                while j + run < chars.count, chars[j + run] == mark { run += 1 }
                if run == length { return j }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }
}

// MARK: - Streaming cache

/// One view's parse while an answer streams: blocks before the last finished one are kept, so
/// an update parses only the text after them. The result always equals a full parse.
final class RichMarkdownBlockCache {
    private var stable = ""
    private var stableBlocks: [RichBlock] = []
    /// Characters the last call parsed (for tests).
    private(set) var lastParsedCharacters = 0
    var stableCharacters: Int { stable.count }

    init() {}

    func blocks(for text: String, streaming: Bool) -> [RichBlock] {
        guard streaming else {  // the finished answer: parsed once, as a whole
            stable = ""
            stableBlocks = []
            lastParsedCharacters = text.count
            return RichMarkdownParser.parse(text, streaming: false)
        }
        if !text.utf8.starts(with: stable.utf8) {
            stable = ""
            stableBlocks = []
        }
        let start = text.utf8.index(text.utf8.startIndex, offsetBy: stable.utf8.count)
        let tail = String(text[start...])
        lastParsedCharacters = tail.count
        let (blocks, boundary) = RichMarkdownParser.parseWithBoundary(tail, streaming: true)
        let result = stableBlocks + blocks
        if let boundary {
            let end = tail.utf8.index(tail.utf8.startIndex, offsetBy: boundary.utf8Offset)
            stable += tail[..<end]
            stableBlocks += blocks.prefix(boundary.blockCount)
        }
        return result
    }
}

// MARK: - Blocks

private struct BlockParser {
    let lines: [String]
    let streaming: Bool
    private var i = 0
    private var blocks: [RichBlock] = []
    private var paragraph: [String] = []
    /// The last top-level blank line with text after it, and the block count there.
    private(set) var lastBoundary: (line: Int, blockCount: Int)?

    init(lines: [String], streaming: Bool) {
        self.lines = lines
        self.streaming = streaming
    }

    mutating func run() -> [RichBlock] {
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
                if i < lines.count - 1 { lastBoundary = (i, blocks.count) }
                i += 1
                continue
            }
            if fence(trimmed) { continue }
            if displayMath(trimmed) { continue }
            if let (level, title) = heading(trimmed) {
                flushParagraph(); blocks.append(.heading(level: level, inline(title, line: i))); i += 1; continue
            }
            if isRule(trimmed) { flushParagraph(); blocks.append(.rule); i += 1; continue }
            if table() { continue }
            if list() { continue }
            if trimmed.hasPrefix(">") { quote(); continue }
            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    private var atEnd: Bool { i >= lines.count }

    private func inline(_ text: String) -> [RichInline] {
        // Only the text's tail can still be streaming in.
        RichMarkdownParser.inlines(text, streaming: streaming && atEnd)
    }

    /// Inlines of the line at `index`: still streaming only when it's the text's last line.
    private func inline(_ text: String, line index: Int) -> [RichInline] {
        RichMarkdownParser.inlines(text, streaming: streaming && index >= lines.count - 1)
    }

    private mutating func flushParagraph() {
        guard !paragraph.isEmpty else { return }
        let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
        paragraph = []
        blocks.append(.paragraph(inline(text)))
    }

    private mutating func fence(_ trimmed: String) -> Bool {
        guard let mark = ["```", "~~~"].first(where: trimmed.hasPrefix) else { return false }
        flushParagraph()
        let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
        var body: [String] = []
        var j = i + 1
        while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix(mark) {
            body.append(lines[j]); j += 1
        }
        let closed = j < lines.count
        i = closed ? j + 1 : j
        let text = body.joined(separator: "\n")
        if language == "mermaid" && closed {
            blocks.append(.mermaid(text))
        } else {
            blocks.append(.code(language: language, text: text, closed: closed))
        }
        return true
    }

    /// Math environments a model writes without `$$` around them (`\begin{align} … \end{align}`).
    static let bareEnvironments: Set<String> = [
        "align", "align*", "aligned", "equation", "equation*", "gather", "gather*", "gathered",
        "multline", "multline*", "alignat", "alignat*", "eqnarray", "eqnarray*", "cases", "split",
        "pmatrix", "bmatrix", "vmatrix", "Bmatrix", "Vmatrix", "matrix",
    ]

    private mutating func bareEnvironment(_ trimmed: String) -> Bool {
        // The text's last line, still arriving as `\beg` or `\begin{ali`: a formula on its way.
        if streaming, i == lines.count - 1, trimmed.hasPrefix("\\"),
           "\\begin{".hasPrefix(trimmed) || (trimmed.hasPrefix("\\begin{") && !trimmed.contains("}")) {
            flushParagraph(); blocks.append(.math("", closed: false)); i = lines.count
            return true
        }
        guard trimmed.hasPrefix("\\begin{"), let end = trimmed.firstIndex(of: "}") else { return false }
        let name = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 7)..<end])
        guard Self.bareEnvironments.contains(name) else { return false }
        let close = "\\end{" + name + "}"
        var body: [String] = []
        var j = i
        while j < lines.count {
            body.append(lines[j])
            if lines[j].contains(close) {
                flushParagraph()
                blocks.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                                    closed: true))
                i = j + 1
                return true
            }
            j += 1
        }
        guard streaming else { return false }  // complete text: an unclosed \begin is literal
        flushParagraph()
        blocks.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), closed: false))
        i = lines.count
        return true
    }

    private mutating func displayMath(_ trimmed: String) -> Bool {
        if bareEnvironment(trimmed) { return true }
        let pairs = [("$$", "$$"), ("\\[", "\\]")]
        guard let (open, close) = pairs.first(where: { trimmed.hasPrefix($0.0) }) else { return false }
        let rest = String(trimmed.dropFirst(open.count))
        if rest.count >= close.count, rest.hasSuffix(close) {  // one line: $$x^2$$
            let inner = String(rest.dropLast(close.count)).trimmingCharacters(in: .whitespaces)
            guard !inner.isEmpty else { return false }
            flushParagraph(); blocks.append(.math(inner, closed: true)); i += 1
            return true
        }
        // `$$a$$ is the first.`: the formula closes on its own line with text after it, so the
        // line is a paragraph with inline math (never a block swallowing the lines below).
        if rest.contains(close) { return false }
        var body: [String] = rest.isEmpty ? [] : [rest]
        var j = i + 1
        while j < lines.count {
            let candidate = lines[j].trimmingCharacters(in: .whitespaces)
            if candidate.hasSuffix(close) {
                let last = String(candidate.dropLast(close.count))
                if !last.isEmpty { body.append(last) }
                flushParagraph()
                blocks.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                                    closed: true))
                i = j + 1
                return true
            }
            body.append(lines[j]); j += 1
        }
        guard streaming else { return false }  // complete text: an unclosed opener is literal
        flushParagraph()
        blocks.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                            closed: false))
        i = lines.count
        return true
    }

    private func heading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " else { return nil }
        return (hashes, trimmed.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces))
    }

    private func isRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first) else { return false }
        return trimmed.allSatisfy { $0 == first || $0 == " " } && trimmed.filter({ $0 == first }).count >= 3
    }

    private static func cells(_ line: String, streaming: Bool = false) -> [String] {
        RichMarkdownParser.tableCells(line, streaming: streaming)
    }

    private static func isSeparator(_ line: String) -> Bool {
        let cells = cells(line)
        return !cells.isEmpty && cells.allSatisfy { cell in
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
    }

    private mutating func table() -> Bool {
        guard lines[i].contains("|"), i + 1 < lines.count, Self.isSeparator(lines[i + 1]) else { return false }
        flushParagraph()
        let headers = Self.cells(lines[i]).map { RichMarkdownParser.inlines($0, streaming: false) }
        var rows: [[[RichInline]]] = []
        var j = i + 2
        while j < lines.count, lines[j].contains("|"), !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
            let row = j
            rows.append(Self.cells(lines[j], streaming: streaming && j == lines.count - 1).map { inline($0, line: row) })
            j += 1
        }
        blocks.append(.table(headers: headers, rows: rows))
        i = j
        return true
    }

    private static func bulletItem(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, "-*+".contains(first), trimmed.dropFirst().first == " " else { return nil }
        return String(trimmed.dropFirst(2))
    }

    /// An item's nesting depth from its indent: 2–5 spaces is one level in (a tab is four).
    static func level(_ line: String) -> Int {
        let spaces = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        return min(3, spaces < 2 ? 0 : (spaces + 2) / 4)
    }

    private static func levels(_ lines: ArraySlice<String>) -> [Int] {
        let found = lines.map(level)
        return found.allSatisfy { $0 == 0 } ? [] : found
    }

    private static func numberedItem(_ line: String) -> (Int, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9, let number = Int(digits) else { return nil }
        let rest = trimmed.dropFirst(digits.count)
        guard let mark = rest.first, ".)".contains(mark), rest.dropFirst().first == " " else { return nil }
        return (number, String(rest.dropFirst(2)))
    }

    private mutating func list() -> Bool {
        if Self.bulletItem(lines[i]) != nil {
            flushParagraph()
            var items: [String] = []
            let first = i
            while i < lines.count, let item = Self.bulletItem(lines[i]) { items.append(item); i += 1 }
            blocks.append(.bullet(items.enumerated().map { inline($0.element, line: first + $0.offset) },
                                  levels: Self.levels(lines[first..<i])))
            return true
        }
        if let (start, _) = Self.numberedItem(lines[i]) {
            flushParagraph()
            var items: [String] = []
            let first = i
            while i < lines.count, let (_, item) = Self.numberedItem(lines[i]) { items.append(item); i += 1 }
            blocks.append(.numbered(start: start, items.enumerated().map { inline($0.element, line: first + $0.offset) },
                                    levels: Self.levels(lines[first..<i])))
            return true
        }
        return false
    }

    private mutating func quote() {
        flushParagraph()
        var body: [String] = []
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
            var line = lines[i].trimmingCharacters(in: .whitespaces).dropFirst()
            if line.first == " " { line = line.dropFirst() }
            body.append(String(line))
            i += 1
        }
        blocks.append(.quote(inline(body.joined(separator: "\n"))))
    }
}
