//
//  RichMarkdownParser.swift
//  AIAgentUI
//
//  Streaming-aware Markdown + LaTeX blocks for `RichMarkdownView` (chat, notes, documents).
//  Block structure is parsed here; inline emphasis, code spans and links stay Markdown text
//  for Foundation's inline parser. Math: `$…$` and `\(…\)` inline, `$$…$$` and `\[…\]` as
//  blocks. While streaming, math that hasn't closed yet becomes a placeholder instead of
//  flashing raw TeX; once the text is complete, unclosed delimiters are literal text.
//

import Foundation

enum RichInline: Equatable, Sendable {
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
    case bullet([[RichInline]])
    case numbered(start: Int, [[RichInline]])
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
                if chars[i + 1] == "(" , let close = find(chars, "\\)", from: i + 2) {
                    flush(); out.append(.math(String(chars[(i + 2)..<close]))); i = close + 2
                    continue
                }
                if chars[i + 1] == "(", streaming, chars.count - i <= maxPendingMathCharacters {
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
                        flush(); out.append(.math(String(chars[(i + 1)..<close]))); i = close + 1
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
        return out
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

// MARK: - Blocks

private struct BlockParser {
    let lines: [String]
    let streaming: Bool
    private var i = 0
    private var blocks: [RichBlock] = []
    private var paragraph: [String] = []

    init(lines: [String], streaming: Bool) {
        self.lines = lines
        self.streaming = streaming
    }

    mutating func run() -> [RichBlock] {
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flushParagraph(); i += 1; continue }
            if fence(trimmed) { continue }
            if displayMath(trimmed) { continue }
            if let (level, title) = heading(trimmed) {
                flushParagraph(); blocks.append(.heading(level: level, inline(title))); i += 1; continue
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

    private mutating func displayMath(_ trimmed: String) -> Bool {
        let pairs = [("$$", "$$"), ("\\[", "\\]")]
        guard let (open, close) = pairs.first(where: { trimmed.hasPrefix($0.0) }) else { return false }
        let rest = String(trimmed.dropFirst(open.count))
        if rest.count >= close.count, rest.hasSuffix(close) {  // one line: $$x^2$$
            let inner = String(rest.dropLast(close.count)).trimmingCharacters(in: .whitespaces)
            guard !inner.isEmpty else { return false }
            flushParagraph(); blocks.append(.math(inner, closed: true)); i += 1
            return true
        }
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

    private static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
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
            rows.append(Self.cells(lines[j]).map { RichMarkdownParser.inlines($0, streaming: false) })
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
            while i < lines.count, let item = Self.bulletItem(lines[i]) { items.append(item); i += 1 }
            blocks.append(.bullet(items.map(inline)))
            return true
        }
        if let (start, _) = Self.numberedItem(lines[i]) {
            flushParagraph()
            var items: [String] = []
            while i < lines.count, let (_, item) = Self.numberedItem(lines[i]) { items.append(item); i += 1 }
            blocks.append(.numbered(start: start, items.map(inline)))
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
