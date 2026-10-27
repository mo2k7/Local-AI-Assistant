//
//  RunReportPDF.swift
//  AIAgentUI
//
//  Renders a `run.report` Markdown document to PDF with CoreText (no web views). The report
//  uses a small Markdown subset (docs/mission-protocol.md `run.report`): headings, a two-column
//  table, numbered and bulleted lists, a rule and paragraphs with inline emphasis and code.
//  A PDF is a printed document, so it is always black text on white in system fonts,
//  whatever the app's theme.
//

#if os(macOS)
import AppKit
import CoreText
import Foundation

enum RunReportPDF {
    static let pageSize = CGSize(width: 595, height: 842)   // A4 in points
    static let margin: CGFloat = 48

    enum RenderError: Error { case contextUnavailable }

    static func render(_ doc: RunReportDocument) throws -> Data {
        let text = attributed(markdown: doc.markdown)
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box,
                                      [kCGPDFContextTitle as String: doc.title] as CFDictionary)
        else { throw RenderError.contextUnavailable }
        let setter = CTFramesetterCreateWithAttributedString(text)
        let frameRect = CGRect(x: margin, y: margin, width: pageSize.width - 2 * margin,
                               height: pageSize.height - 2 * margin)
        var start = 0
        repeat {
            context.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0),
                                                 CGPath(rect: frameRect, transform: nil), nil)
            CTFrameDraw(frame, context)
            let shown = CTFrameGetVisibleStringRange(frame).length
            context.endPDFPage()
            if shown == 0 { break }   // nothing fits: never loop forever
            start += shown
        } while start < text.length
        context.closePDF()
        return data as Data
    }

    // MARK: - Markdown subset → attributed text

    private static var ink: NSColor { .black }

    static func attributed(markdown: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                out.append(block(String(trimmed.dropFirst(2)), size: 20, weight: .semibold, after: 10))
            } else if trimmed.hasPrefix("## ") {
                out.append(block(String(trimmed.dropFirst(3)), size: 14, weight: .semibold,
                                 before: 10, after: 4))
            } else if trimmed.hasPrefix("|") {
                if let row = tableRow(trimmed) { out.append(row) }
            } else if trimmed == "---" {
                out.append(block("", size: 6, weight: .regular, after: 6))
            } else if trimmed.isEmpty {
                continue
            } else {
                out.append(block(trimmed, size: 11, weight: .regular, after: 3,
                                 indent: isListItem(trimmed) ? 12 : 0))
            }
        }
        return out
    }

    private static func isListItem(_ line: String) -> Bool {
        line.hasPrefix("- ") || line.range(of: #"^\d+\. "#, options: .regularExpression) != nil
    }

    /// "| Name | Value |" → "Name<tab>Value"; header and separator rows are skipped.
    private static func tableRow(_ line: String) -> NSAttributedString? {
        let cells = splitCells(line)
        guard cells.count >= 2, !cells.allSatisfy({ $0.isEmpty }),
              !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) else { return nil }
        let row = NSMutableAttributedString(attributedString: inline(cells[0], size: 11,
                                                                     weight: .semibold))
        row.append(NSAttributedString(string: "\t"))
        row.append(inline(cells[1...].joined(separator: " "), size: 11, weight: .regular))
        row.append(NSAttributedString(string: "\n"))
        let style = paragraph(after: 2)
        style.tabStops = [NSTextTab(textAlignment: .left, location: 120)]
        row.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: row.length))
        return row
    }

    /// Splits on unescaped pipes; the cells keep their Markdown escapes for `inline`.
    private static func splitCells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in line {
            if escaped { current.append("\\"); current.append(character); escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "|" { cells.append(current); current = ""; continue }
            current.append(character)
        }
        cells.append(current)
        return cells.dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func block(_ markdown: String, size: CGFloat, weight: NSFont.Weight,
                              before: CGFloat = 0, after: CGFloat, indent: CGFloat = 0)
        -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: inline(markdown, size: size, weight: weight))
        text.append(NSAttributedString(string: "\n"))
        let style = paragraph(after: after)
        style.paragraphSpacingBefore = before
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    private static func paragraph(after: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = after
        style.lineBreakMode = .byWordWrapping
        return style
    }

    /// Inline Markdown (escapes, entities, **bold**, *italic*, `code`) with explicit fonts.
    private static func inline(_ markdown: String, size: CGFloat, weight: NSFont.Weight)
        -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: markdown, options: options))
            ?? AttributedString(markdown)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                : NSFont.systemFont(ofSize: size, weight: intent.contains(.stronglyEmphasized)
                                    ? .bold : weight)
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters),
                                          attributes: [.font: font, .foregroundColor: ink]))
        }
        return out
    }
}
#endif
